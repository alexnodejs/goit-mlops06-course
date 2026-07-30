"""Крок 1: ValidateBatch — перевіряє завантажений архів ДО того, як щось запускати.

Вхід — подія EventBridge про новий обʼєкт у S3.
Вихід — run_id і метадані батча для наступних кроків.

Це найдешевший крок пайплайну, і саме тому він має відсіювати сміття: краще
впасти тут за секунду, ніж підняти Fargate-таску, яка виявить проблему через
дві хвилини.

Вхідні дані тут — це файли, які завантажив хтось інший. Тому дві перевірки
безпеки, які в MLOps забувають найчастіше:
  * zip-slip — шлях усередині архіву на кшталт ../../etc/passwd;
  * zip-bomb — 10 КБ архів, що розпаковується в 10 ГБ.
Тема 12 курсу говорить про це прямо: «poisoning тренувальних даних».
"""

from __future__ import annotations

import hashlib
import io
import json
import os
import zipfile
from datetime import datetime, timezone

import boto3
from botocore.config import Config

MAX_ZIP_BYTES = int(os.environ.get("MAX_ZIP_BYTES", 200 * 1024 * 1024))
MAX_UNCOMPRESSED_BYTES = int(os.environ.get("MAX_UNCOMPRESSED_BYTES", 600 * 1024 * 1024))
MAX_FILES = int(os.environ.get("MAX_FILES", 5000))
ALLOWED_SUFFIXES = (".jpg", ".jpeg", ".png")

s3 = boto3.client("s3", config=Config(connect_timeout=5, read_timeout=30,
                                      retries={"max_attempts": 3, "mode": "standard"}))


class BatchRejected(Exception):
    """Батч не пройшов перевірку. Step Functions зловить це як помилку кроку."""


def safe_members(archive: zipfile.ZipFile) -> list[zipfile.ZipInfo]:
    """Відбирає лише безпечні файли зображень, рахуючи розпакований розмір."""
    members, uncompressed = [], 0

    for info in archive.infolist():
        name = info.filename

        if info.is_dir() or name.startswith("__MACOSX/") or "/." in f"/{name}":
            continue

        # zip-slip: абсолютні шляхи й вихід угору по дереву.
        if name.startswith("/") or ".." in name.replace("\\", "/").split("/"):
            raise BatchRejected(f"Небезпечний шлях в архіві: {name}")

        if not name.lower().endswith(ALLOWED_SUFFIXES):
            continue

        # Мітка класу — це імʼя теки, у якій лежить файл: ants/xxx.jpg
        parts = name.strip("/").split("/")
        if len(parts) < 2:
            raise BatchRejected(f"Файл без теки-класу: {name}. Очікую <клас>/<файл>.jpg")

        uncompressed += info.file_size
        if uncompressed > MAX_UNCOMPRESSED_BYTES:
            raise BatchRejected(
                f"Розпакований архів більший за {MAX_UNCOMPRESSED_BYTES // 1024 // 1024} МБ — схоже на zip-bomb"
            )

        members.append(info)
        if len(members) > MAX_FILES:
            raise BatchRejected(f"Понад {MAX_FILES} файлів в архіві")

    if not members:
        raise BatchRejected("В архіві немає зображень у теках-класах")

    return members


def handler(event, _context):
    # EventBridge віддає подію S3 у detail. Multipart-завантаження приходить
    # як CompleteMultipartUpload, а не PutObject — тому за reason НЕ фільтруємо
    # ні тут, ні в правилі EventBridge.
    detail = event["detail"]
    bucket = detail["bucket"]["name"]
    key = detail["object"]["key"]
    size = int(detail["object"].get("size", 0))

    if size > MAX_ZIP_BYTES:
        raise BatchRejected(f"Архів {size} байт більший за ліміт {MAX_ZIP_BYTES}")

    body = s3.get_object(Bucket=bucket, Key=key)["Body"].read()

    # sha256 рахуємо самі. ETag з події для multipart — це НЕ md5 вмісту,
    # а «md5 від md5 частин-N», тож як хеш вмісту він не годиться.
    digest = hashlib.sha256(body).hexdigest()

    try:
        with zipfile.ZipFile(io.BytesIO(body)) as archive:
            members = safe_members(archive)
            classes = sorted({m.filename.strip("/").split("/")[-2] for m in members})
    except zipfile.BadZipFile as exc:
        raise BatchRejected(f"Не читається як zip: {exc}") from exc

    batch_id = key.rsplit("/", 1)[-1].rsplit(".", 1)[0]
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")

    result = {
        # Читабельний run_id замість UUID від EventBridge — щоб префікси в S3
        # можна було розбирати очима на проєкторі.
        "run_id": f"{batch_id}-{stamp}",
        "batch_id": batch_id,
        "bucket": bucket,
        "key": key,
        "sha256": digest,
        "zip_bytes": len(body),
        "image_count": len(members),
        "classes": classes,
    }
    print(json.dumps(result))
    return result

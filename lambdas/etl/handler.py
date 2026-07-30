"""Крок 2: ETL — власне «E-T-L» цього пайплайну.

  Extract    розпакувати архів батча
  Transform  відсіяти биті файли, прибрати дублікати за вмістом
  Load       розкласти в raw/<batch>/<клас>/<sha>.jpg і зібрати маніфест прогону

Два принципи, які варто проговорити зі студентами:

1. НІЧОГО НЕ ПЕРЕЗАПИСУЄМО. Кожен батч лягає у власний незмінний префікс
   raw/<batch-id>/. Датасет «поточного прогону» — це не тека, яку ми мутуємо,
   а СПИСОК префіксів у маніфесті. Тому два паралельні прогони фізично не
   можуть зіпсувати дані один одному.

2. Змінних обʼєктів у всій системі рівно два: datasets/current.json і
   models/current.json. Обидва пишуться умовним записом If-Match — якщо хтось
   випередив, ми це помітимо, а не затремо чужий результат.

Чому дедуплікація за sha256, а не за іменем файла: студент цілком може
завантажити те саме зображення двічі під різними іменами. Дублікати в
тренувальній вибірці — це тихе перезважування прикладів.
"""

from __future__ import annotations

import hashlib
import io
import json
import os
import zipfile

import boto3
from botocore.config import Config
from botocore.exceptions import ClientError

s3 = boto3.client("s3", config=Config(connect_timeout=5, read_timeout=60,
                                      retries={"max_attempts": 3, "mode": "standard"}))

HOLDOUT_PREFIX = os.environ.get("HOLDOUT_PREFIX", "holdout/")
DATASET_POINTER = os.environ.get("DATASET_POINTER", "datasets/current.json")

# Сигнатури форматів. Повного декодування тут немає навмисно: Pillow у Lambda
# потребував би окремого шару, а справжня перевірка все одно відбувається в
# тренері, який просто пропускає зображення, що не відкрились.
MAGIC = {b"\xff\xd8\xff": ".jpg", b"\x89PNG\r\n\x1a\n": ".png"}


def looks_like_image(blob: bytes) -> bool:
    return any(blob.startswith(prefix) for prefix in MAGIC)


def read_pointer(bucket: str, key: str) -> tuple[dict, str | None]:
    """Читає вказівник разом з його ETag — він потрібен для умовного запису."""
    try:
        response = s3.get_object(Bucket=bucket, Key=key)
        return json.loads(response["Body"].read()), response["ETag"]
    except ClientError as exc:
        if exc.response["Error"]["Code"] in ("NoSuchKey", "404"):
            return {"batches": [], "image_count": 0}, None
        raise


def write_pointer(bucket: str, key: str, data: dict, etag: str | None) -> None:
    """Умовний запис: If-Match, якщо обʼєкт був; If-None-Match, якщо не було.

    Це оптимістичне блокування замість DynamoDB-локу. Якщо паралельний прогон
    устиг записати першим, S3 поверне PreconditionFailed, і ми впадемо голосно
    замість того, щоб мовчки затерти чужий результат.
    """
    body = json.dumps(data, indent=2).encode()
    extra = {"IfMatch": etag} if etag else {"IfNoneMatch": "*"}
    try:
        s3.put_object(Bucket=bucket, Key=key, Body=body,
                      ContentType="application/json", **extra)
    except ClientError as exc:
        if exc.response["Error"]["Code"] in ("PreconditionFailed", "ConditionalRequestConflict"):
            raise RuntimeError(
                "Інший прогін оновив датасет одночасно з нами. "
                "Завантажуйте батчі по одному: make batch N=<номер>"
            ) from exc
        raise


def list_keys(bucket: str, prefix: str) -> list[str]:
    keys, token = [], None
    while True:
        kwargs = {"Bucket": bucket, "Prefix": prefix}
        if token:
            kwargs["ContinuationToken"] = token
        page = s3.list_objects_v2(**kwargs)
        keys += [o["Key"] for o in page.get("Contents", []) if o["Key"].lower().endswith((".jpg", ".jpeg", ".png"))]
        if not page.get("IsTruncated"):
            return sorted(keys)
        token = page["NextContinuationToken"]


def handler(event, _context):
    bucket = event["bucket"]
    batch_id = event["batch_id"]
    run_id = event["run_id"]

    body = s3.get_object(Bucket=bucket, Key=event["key"])["Body"].read()

    stored, skipped_bad, skipped_dup = 0, 0, 0
    seen: set[str] = set()

    with zipfile.ZipFile(io.BytesIO(body)) as archive:
        for info in archive.infolist():
            name = info.filename
            if info.is_dir() or name.startswith("__MACOSX/") or "/." in f"/{name}":
                continue
            if not name.lower().endswith((".jpg", ".jpeg", ".png")):
                continue

            blob = archive.read(info)
            if not looks_like_image(blob):
                skipped_bad += 1
                continue

            digest = hashlib.sha256(blob).hexdigest()
            if digest in seen:
                skipped_dup += 1
                continue
            seen.add(digest)

            label = name.strip("/").split("/")[-2]
            suffix = ".png" if blob.startswith(b"\x89PNG") else ".jpg"
            # Імʼя файла = хеш вмісту. Ідемпотентно: повторна обробка того
            # самого батча просто перезапише ті самі байти тими самими.
            s3.put_object(Bucket=bucket, Key=f"raw/{batch_id}/{label}/{digest}{suffix}", Body=blob)
            stored += 1

    # Накопичуємо батчі. Порядок фіксований — від нього залежить відтворюваність.
    pointer, etag = read_pointer(bucket, DATASET_POINTER)
    batches = sorted(set(pointer["batches"]) | {batch_id})

    train_keys: list[str] = []
    for batch in batches:
        train_keys += list_keys(bucket, f"raw/{batch}/")

    holdout_keys = list_keys(bucket, HOLDOUT_PREFIX)
    if not holdout_keys:
        raise RuntimeError(
            f"Порожній holdout у s3://{bucket}/{HOLDOUT_PREFIX} — спочатку виконайте `make seed`"
        )

    classes = sorted({k.rstrip("/").split("/")[-2] for k in holdout_keys})

    manifest = {
        "run_id": run_id,
        "batches": batches,
        "classes": classes,
        "train_keys": train_keys,
        "holdout_keys": holdout_keys,
    }
    s3.put_object(Bucket=bucket, Key=f"runs/{run_id}/manifest.json",
                  Body=json.dumps(manifest, indent=2).encode(), ContentType="application/json")

    write_pointer(bucket, DATASET_POINTER,
                  {"batches": batches, "image_count": len(train_keys)}, etag)

    result = {
        "run_id": run_id,
        # bucket тягнемо далі по стану явно — наступні кроки не мають
        # здогадуватись про нього з конфігурації.
        "bucket": bucket,
        "manifest_key": f"runs/{run_id}/manifest.json",
        "stored": stored,
        "skipped_not_image": skipped_bad,
        "skipped_duplicate": skipped_dup,
        "train_images": len(train_keys),
        "holdout_images": len(holdout_keys),
        "batches": batches,
        "classes": classes,
    }
    print(json.dumps(result))
    return result

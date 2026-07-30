"""Крок 5: Promote — переносить кандидата в реєстр моделей.

Реєстр тут — це просто S3, і цього достатньо. Ті самі поняття, які Тема 11
потім формалізує через MLflow Model Registry:

    models/<версія>/model.pt        артефакт, НІКОЛИ не перезаписується
    models/<версія>/classes.txt     мітки саме цієї версії
    models/<версія>/metrics.json    з чим і на чому її приймали
    models/current.json             єдиний змінний обʼєкт — вказівник на «Production»

Тема 12 вимагає «Immutable Artifacts — жодних latest.pt», і тут це виконано
буквально: версія містить timestamp і хеш моделі, тож перезаписати артефакт
неможливо навіть випадково. Змінюється лише вказівник — і той умовним записом.

Класи копіюємо ПОРУЧ із моделлю навмисно. Якби список класів жив окремо,
можна було б отримати нову модель зі старими мітками — інференс віддавав би
впевнені й неправильні відповіді, і жоден health check цього б не помітив.
"""

from __future__ import annotations

import json
import os

import boto3
from botocore.config import Config
from botocore.exceptions import ClientError

s3 = boto3.client("s3", config=Config(connect_timeout=5, read_timeout=30,
                                      retries={"max_attempts": 3, "mode": "standard"}))

MODEL_POINTER = os.environ.get("MODEL_POINTER", "models/current.json")


def handler(event, _context):
    bucket = event["bucket"]
    run_id = event["run_id"]
    source = event["candidate_prefix"].rstrip("/")

    metrics = json.loads(s3.get_object(Bucket=bucket, Key=f"{source}/metrics.json")["Body"].read())
    version = f"{run_id}-{metrics['sha256'][:12]}"
    target = f"models/{version}"

    for name in ("model.pt", "classes.txt", "metrics.json"):
        s3.copy_object(Bucket=bucket, Key=f"{target}/{name}",
                       CopySource={"Bucket": bucket, "Key": f"{source}/{name}"})

    pointer = {
        "version": version,
        "model_key": f"{target}/model.pt",
        "classes_key": f"{target}/classes.txt",
        "sha256": metrics["sha256"],
        "holdout_accuracy": metrics["holdout_accuracy"],
        "min_class_recall": metrics["min_class_recall"],
        "classes": metrics["classes"],
        "run_id": run_id,
        "promoted_from": source,
    }

    # Читаємо ETag і пишемо умовно. Якщо паралельний прогін устиг промоутити
    # свою модель між нашим читанням і записом — ми про це дізнаємось, а не
    # затремо його результат.
    try:
        head = s3.head_object(Bucket=bucket, Key=MODEL_POINTER)
        condition = {"IfMatch": head["ETag"]}
    except ClientError as exc:
        if exc.response["Error"]["Code"] not in ("NoSuchKey", "404"):
            raise
        condition = {"IfNoneMatch": "*"}

    try:
        s3.put_object(Bucket=bucket, Key=MODEL_POINTER,
                      Body=json.dumps(pointer, indent=2).encode(),
                      ContentType="application/json", **condition)
    except ClientError as exc:
        if exc.response["Error"]["Code"] in ("PreconditionFailed", "ConditionalRequestConflict"):
            raise RuntimeError(
                "Інший прогін промоутив модель одночасно з нами — цей результат не застосовано. "
                "Завантажуйте батчі по одному."
            ) from exc
        raise

    result = {
        "run_id": run_id,
        "version": version,
        "model_key": pointer["model_key"],
        "holdout_accuracy": pointer["holdout_accuracy"],
        "classes": pointer["classes"],
    }
    print(json.dumps(result, ensure_ascii=False))
    return result

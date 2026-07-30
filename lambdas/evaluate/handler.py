"""Крок 4: Evaluate — вирішує, чи пускати нову модель у прод.

Сама оцінка НЕ тут: точність на holdout рахує тренер, бо torch фізично не
влазить у Lambda (ліміт розпакованого пакета — 250 МБ). Ця функція читає
готові metrics.json кандидатів, обирає найкращого і застосовує правила.

ЧОМУ ТРИ КРИТЕРІЇ, А НЕ ПРОСТО «СТАЛО БІЛЬШЕ»

Порівнювати точність «нова проти поточної» на одному числі — самообман.
При n=153 і точності ~0.9 половина 95% довірчого інтервалу — близько ±4.7 п.п.
Тобто «покращення на 2 пункти» цілком може бути шумом, і правило `new > current`
навчить студентів промоутити шум.

  1. margin   нова має бути кращою НЕ ПРОСТО ТАК, а із запасом (+0.02)
  2. floor    абсолютна межа 0.80 — ловить «покращення» з жахливого до поганого
  3. recall   мінімальний recall по класах >= 0.50 — ловить вироджену модель
              «завжди відповідай ants», яка на збалансованому holdout дає
              цілком пристойні на вигляд 60% загальної точності

На нашому демо-датасеті кожен критерій спрацьовує окремо:
  batch-1 (дисбаланс 50/6) → падає на floor І на recall
  batch-3 (переставлені мітки) → падає на margin І на floor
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
MIN_MARGIN = float(os.environ.get("MIN_MARGIN", "0.02"))
MIN_ACCURACY = float(os.environ.get("MIN_ACCURACY", "0.80"))
MIN_CLASS_RECALL = float(os.environ.get("MIN_CLASS_RECALL", "0.50"))


def read_json(bucket: str, key: str, default=None):
    try:
        return json.loads(s3.get_object(Bucket=bucket, Key=key)["Body"].read())
    except ClientError as exc:
        if exc.response["Error"]["Code"] in ("NoSuchKey", "404") and default is not None:
            return default
        raise


def handler(event, _context):
    bucket = event["bucket"]
    run_id = event["run_id"]
    prefix = f"runs/{run_id}/candidates/"

    # Кандидати зʼявились паралельно — по одному на кожен learning rate
    # із Map-стану. Беремо найкращого за точністю на holdout.
    listing = s3.list_objects_v2(Bucket=bucket, Prefix=prefix)
    metric_keys = [o["Key"] for o in listing.get("Contents", []) if o["Key"].endswith("metrics.json")]
    if not metric_keys:
        raise RuntimeError(f"Немає кандидатів у s3://{bucket}/{prefix}")

    candidates = []
    for key in sorted(metric_keys):
        metrics = read_json(bucket, key)
        metrics["prefix"] = key.rsplit("/", 1)[0]
        candidates.append(metrics)

    best = max(candidates, key=lambda m: m["holdout_accuracy"])

    # Порожній вказівник (перший запуск) → базова точність 0.0, тож перша
    # адекватна модель проходить, а вироджена все одно впаде на floor.
    current = read_json(bucket, MODEL_POINTER, default={}) or {}
    baseline = float(current.get("holdout_accuracy") or 0.0)

    accuracy = best["holdout_accuracy"]
    min_recall = best["min_class_recall"]

    checks = {
        "margin": accuracy >= baseline + MIN_MARGIN,
        "floor": accuracy >= MIN_ACCURACY,
        "recall": min_recall >= MIN_CLASS_RECALL,
    }
    promote = all(checks.values())

    failed = [name for name, ok in checks.items() if not ok]
    if promote:
        reason = (f"Промоут: {accuracy:.4f} проти поточної {baseline:.4f} "
                  f"(потрібно було >= {baseline + MIN_MARGIN:.4f})")
    else:
        parts = []
        if "margin" in failed:
            parts.append(f"не краще за поточну з запасом ({accuracy:.4f} < {baseline + MIN_MARGIN:.4f})")
        if "floor" in failed:
            parts.append(f"нижче абсолютного порога ({accuracy:.4f} < {MIN_ACCURACY})")
        if "recall" in failed:
            worst = min(best["per_class_recall"], key=best["per_class_recall"].get)
            parts.append(f"вироджена модель: recall «{worst}» = {min_recall:.4f} < {MIN_CLASS_RECALL}")
        reason = "Відхилено — " + "; ".join(parts)

    result = {
        "run_id": run_id,
        "bucket": bucket,
        "promote": promote,
        "reason": reason,
        "candidate_prefix": best["prefix"],
        # Явно float, а не Decimal чи рядок: Choice-стан із NumericGreaterThan
        # мовчки не спрацює на рядку і провалиться в Default.
        "holdout_accuracy": float(accuracy),
        "baseline_accuracy": float(baseline),
        "ci95": [best["ci95_low"], best["ci95_high"]],
        "holdout_n": best["holdout_n"],
        "min_class_recall": float(min_recall),
        "per_class_recall": best["per_class_recall"],
        "learning_rate": best["learning_rate"],
        "candidates_evaluated": len(candidates),
        "checks": checks,
    }
    print(json.dumps(result, ensure_ascii=False))
    return result

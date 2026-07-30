#!/usr/bin/env bash
# Заливає заморожений holdout у S3. Виконується один раз після up-pipeline.
#
# holdout НІКОЛИ не змінюється: якби набір для оцінки їздив разом із даними,
# порівнювати точність різних версій моделі не мало б сенсу.

set -euo pipefail

: "${AWS_PROFILE:=goit-aws-mds}"
: "${AWS_REGION:=eu-central-1}"
: "${PIPE_DIR:=terraform-sfn-pipeline}"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; cd "$ROOT"

BUCKET=$(terraform -chdir="$PIPE_DIR" output -raw bucket 2>/dev/null) \
  || { echo "✗ Пайплайн не розгорнуто — спочатку make up-pipeline" >&2; exit 1; }

echo "→ Заливаю holdout у s3://$BUCKET/holdout/"
aws s3 sync data/holdout "s3://$BUCKET/holdout/" \
  --profile "$AWS_PROFILE" --region "$AWS_REGION" --only-show-errors

COUNT=$(aws s3 ls "s3://$BUCKET/holdout/" --recursive --profile "$AWS_PROFILE" --region "$AWS_REGION" | wc -l | tr -d ' ')
echo "✓ holdout: $COUNT зображень"
echo ""
echo "Тепер: make batch N=1"

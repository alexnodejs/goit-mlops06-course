#!/usr/bin/env bash
# Пакує батч у zip і кладе в S3 — це і є тригер пайплайну.
#
# Чому саме ОДИН zip, а не окремі зображення: кожен обʼєкт у S3 породжує
# власну подію. Сотня зображень = сотня запусків пайплайну. Архів — це
# природний спосіб сказати «ось один батч, обробіть його один раз».

set -euo pipefail

: "${AWS_PROFILE:=goit-aws-mds}"
: "${AWS_REGION:=eu-central-1}"
: "${PIPE_DIR:=terraform-sfn-pipeline}"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; cd "$ROOT"

N="${1:-1}"
SRC="data/batches/batch-$N"
[ -d "$SRC" ] || { echo "✗ Немає $SRC" >&2; exit 1; }

BUCKET=$(terraform -chdir="$PIPE_DIR" output -raw bucket 2>/dev/null) \
  || { echo "✗ Пайплайн не розгорнуто — спочатку make up-pipeline" >&2; exit 1; }

ZIP="$(mktemp -d)/batch-$N.zip"
( cd "$SRC" && zip -qr "$ZIP" . -x '.*' -x '__MACOSX/*' )
echo "→ batch-$N: $(unzip -l "$ZIP" | tail -1 | awk '{print $2}') файлів, $(du -h "$ZIP" | cut -f1)"

aws s3 cp "$ZIP" "s3://$BUCKET/incoming/batch-$N.zip" \
  --profile "$AWS_PROFILE" --region "$AWS_REGION" --only-show-errors
rm -rf "$(dirname "$ZIP")"

echo "✓ Завантажено. Пайплайн запуститься автоматично за кілька секунд."
echo ""
echo "  Стежити:  make watch-pipeline"
echo "  Логи:     make logs-trainer"

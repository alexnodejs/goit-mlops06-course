#!/usr/bin/env bash
# Передпольотні перевірки для пайплайну — ті самі принципи, що й у guard.sh:
# усе, що можна перевірити за секунду, перевіряємо ДО terraform apply.

set -euo pipefail

: "${AWS_PROFILE:=goit-aws-mds}"
: "${AWS_REGION:=eu-central-1}"
: "${AWS_ACCOUNT:=}"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fail() { echo "✗ $1" >&2; exit 1; }

echo "── Передпольотна перевірка пайплайну ────────────────────────"

command -v docker >/dev/null || fail "Docker не встановлено."
docker info >/dev/null 2>&1 || fail "Docker-демон не запущено — образ тренера нічим збирати."
echo "✓ Docker: $(docker version --format '{{.Server.Version}}')"

command -v terraform >/dev/null || fail "Terraform не встановлено."

if ! IDENTITY=$(aws sts get-caller-identity --profile "$AWS_PROFILE" --output json 2>&1); then
  echo "$IDENTITY" >&2
  fail "Профіль '$AWS_PROFILE' не працює."
fi
ACTUAL=$(echo "$IDENTITY" | python3 -c 'import sys,json;print(json.load(sys.stdin)["Account"])')
if [ -n "$AWS_ACCOUNT" ] && [ "$ACTUAL" != "$AWS_ACCOUNT" ]; then
  fail "Профіль вказує на акаунт $ACTUAL, а очікували $AWS_ACCOUNT."
fi
echo "✓ AWS: акаунт $ACTUAL, регіон $AWS_REGION"

[ -d "$ROOT/data/holdout" ] || fail "Немає data/holdout — виконайте data/prepare.py"
[ -d "$ROOT/data/batches/batch-1" ] || fail "Немає data/batches — виконайте data/prepare.py"
echo "✓ Датасет на місці"

cat <<'BANNER'

ℹ️  Пайплайн у спокої майже безкоштовний (~$0.05/місяць): Step Functions,
    EventBridge, Lambda, порожній ECS-кластер і VPC не тарифікуються.
    Платимо лише за тренувальні таски (~$0.01 за прогін).
    А от стек Теми 3 (make up) коштує ~$0.10/год — його гасіть обовʼязково.

BANNER

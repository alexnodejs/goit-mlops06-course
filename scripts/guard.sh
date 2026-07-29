#!/usr/bin/env bash
# Передпольотні перевірки. Виконуються ДО terraform apply — і це принципово.
#
# Найгірше місце для падіння — всередині apply, коли ECR-репозиторій уже
# створено, а образ у нього не запушився: стан частковий, студент у паніці.
# Тому все, що можна перевірити за секунду, перевіряємо тут.

set -euo pipefail

: "${AWS_PROFILE:=goit-aws-mds}"
: "${AWS_REGION:=eu-central-1}"
: "${AWS_ACCOUNT:=}"
: "${APP_DIR:=app}"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fail() { echo "✗ $1" >&2; exit 1; }

echo "── Передпольотна перевірка ──────────────────────────────────"

# 1. Docker
command -v docker >/dev/null || fail "Docker не встановлено."
docker info >/dev/null 2>&1 || fail "Docker-демон не запущено. Відкрийте Docker Desktop і повторіть."
echo "✓ Docker: $(docker version --format '{{.Server.Version}}')"

# 2. Terraform
command -v terraform >/dev/null || fail "Terraform не встановлено."
echo "✓ Terraform: $(terraform version -json | python3 -c 'import sys,json;print(json.load(sys.stdin)["terraform_version"])')"

# 3. AWS CLI та профіль.
#    Окрема перевірка саме на профіль: у ~/.aws/config є оманливо схожі
#    `aws-goit` та `s3reader`, які оголошені, але без креденшелів.
command -v aws >/dev/null || fail "AWS CLI не встановлено."
if ! IDENTITY=$(aws sts get-caller-identity --profile "$AWS_PROFILE" --output json 2>&1); then
  echo "$IDENTITY" >&2
  fail "Профіль '$AWS_PROFILE' не працює. Перевірте ~/.aws/credentials."
fi

ACTUAL_ACCOUNT=$(echo "$IDENTITY" | python3 -c 'import sys,json;print(json.load(sys.stdin)["Account"])')

# Перевірка акаунта — опційна. Задайте AWS_ACCOUNT, якщо хочете застрахуватись
# від розгортання демо не в тому акаунті (актуально, коли профілів кілька).
if [ -n "${AWS_ACCOUNT:-}" ] && [ "$ACTUAL_ACCOUNT" != "$AWS_ACCOUNT" ]; then
  fail "Профіль '$AWS_PROFILE' вказує на акаунт $ACTUAL_ACCOUNT, а очікували $AWS_ACCOUNT."
fi
echo "✓ AWS: акаунт $ACTUAL_ACCOUNT, регіон $AWS_REGION, профіль $AWS_PROFILE"

# 4. Артефакт моделі. Він у .gitignore, тож після свіжого clone його немає.
[ -f "$ROOT/$APP_DIR/model/resnet18.pt" ] || fail "Немає $APP_DIR/model/resnet18.pt — спочатку виконайте: make model"
[ -f "$ROOT/$APP_DIR/model/imagenet_classes.txt" ] || fail "Немає $APP_DIR/model/imagenet_classes.txt — виконайте: make model"
echo "✓ Модель: $(du -h "$ROOT/$APP_DIR/model/resnet18.pt" | cut -f1) на місці"

cat <<'BANNER'

⚠️  ЦЕ КОШТУЄ ГРОШЕЙ
    ALB + Fargate + публічні IP ≈ $0.10/год ≈ $2.4/добу ≈ $72/місяць.
    Free Tier на Fargate НЕ поширюється.
    Одразу після демонстрації виконайте:  make down

BANNER

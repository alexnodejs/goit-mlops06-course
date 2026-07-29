#!/usr/bin/env bash
# Знесення інфраструктури.
#
# Чому тут повтор, а не просто `terraform destroy`: після видалення ALB його
# мережеві інтерфейси (ENI) відчіплюються з затримкою 30-90 секунд. Якщо
# Terraform у цей момент спробує видалити сабнет або security group, AWS
# відповість DependencyViolation. Це не помилка конфігурації, а eventual
# consistency — з другого разу все проходить.

set -euo pipefail

: "${AWS_PROFILE:=goit-aws-mds}"
: "${AWS_REGION:=eu-central-1}"
: "${TF_DIR:=terraform-ecs-alb}"
: "${TF_CPU_ARCH:=X86_64}"
: "${DOCKER_PLATFORM:=linux/amd64}"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

TF_VARS=(-var="aws_profile=$AWS_PROFILE" -var="aws_region=$AWS_REGION"
         -var="cpu_architecture=$TF_CPU_ARCH" -var="docker_platform=$DOCKER_PLATFORM")

if [ ! -f "$TF_DIR/terraform.tfstate" ]; then
  echo "• Стану немає — схоже, нічого не розгорнуто."
  exit 0
fi

echo "── Знесення інфраструктури ──────────────────────────────────"

if terraform -chdir="$TF_DIR" destroy -auto-approve "${TF_VARS[@]}"; then
  echo "✓ Усе знесено."
  exit 0
fi

echo ""
echo "! Перша спроба не пройшла (найімовірніше DependencyViolation через ENI"
echo "  балансувальника). Чекаю 60 секунд і пробую ще раз — це нормально."
sleep 60

terraform -chdir="$TF_DIR" destroy -auto-approve "${TF_VARS[@]}"
echo "✓ Усе знесено з другої спроби."

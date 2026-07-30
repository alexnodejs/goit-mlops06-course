#!/usr/bin/env bash
# Знесення пайплайну.
#
# Три речі, які роблять destroy незручним, якщо їх не передбачити:
#
#   1. Виконання state machine, що ЩЕ ЙДЕ. Видалення асинхронне, і повторний
#      up-pipeline упреться в StateMachineDeleting.
#   2. Тренувальна таска — це не сервіс: вона переживе destroy і триматиме
#      свій ENI, через що security group не видалиться (DependencyViolation).
#   3. ENI взагалі відчіплюються із затримкою — звідси повтор.
#
# ГОЛОВНЕ: цей скрипт працює навіть якщо стек Теми 3 уже знесено. Саме заради
# цього модуль пайплайну не має data sources на чужі ресурси.

set -euo pipefail

: "${AWS_PROFILE:=goit-aws-mds}"
: "${AWS_REGION:=eu-central-1}"
: "${PIPE_DIR:=terraform-sfn-pipeline}"
: "${PIPE_PROJECT:=goit-mlops06-pipeline}"
: "${TF_CPU_ARCH:=ARM64}"
: "${DOCKER_PLATFORM:=linux/arm64}"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; cd "$ROOT"
AWS=(aws --profile "$AWS_PROFILE" --region "$AWS_REGION")

TF_VARS=(-var="aws_profile=$AWS_PROFILE" -var="aws_region=$AWS_REGION"
         -var="cpu_architecture=$TF_CPU_ARCH" -var="docker_platform=$DOCKER_PLATFORM")

if [ ! -f "$PIPE_DIR/terraform.tfstate" ]; then
  echo "• Стану немає — схоже, пайплайн не розгорнуто."
  exit 0
fi

echo "── Знесення пайплайну ───────────────────────────────────────"

ARN=$(terraform -chdir="$PIPE_DIR" output -raw state_machine_arn 2>/dev/null || true)
if [ -n "$ARN" ]; then
  for e in $("${AWS[@]}" stepfunctions list-executions --state-machine-arn "$ARN" \
              --status-filter RUNNING --query 'executions[].executionArn' --output text 2>/dev/null || true); do
    echo "  зупиняю виконання ${e##*:}"
    "${AWS[@]}" stepfunctions stop-execution --execution-arn "$e" >/dev/null || true
  done
fi

for t in $("${AWS[@]}" ecs list-tasks --cluster "$PIPE_PROJECT-cluster" \
            --desired-status RUNNING --query 'taskArns[]' --output text 2>/dev/null || true); do
  [ "$t" = "None" ] && continue
  echo "  зупиняю таску ${t##*/}"
  "${AWS[@]}" ecs stop-task --cluster "$PIPE_PROJECT-cluster" --task "$t" >/dev/null || true
done

if terraform -chdir="$PIPE_DIR" destroy -auto-approve "${TF_VARS[@]}"; then
  echo "✓ Пайплайн знесено."
  exit 0
fi

echo ""
echo "! Перша спроба не пройшла (найімовірніше ENI ще не відчепився)."
echo "  Чекаю 60 секунд і пробую ще раз — це нормально."
sleep 60
terraform -chdir="$PIPE_DIR" destroy -auto-approve "${TF_VARS[@]}"
echo "✓ Пайплайн знесено з другої спроби."

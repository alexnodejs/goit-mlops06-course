#!/usr/bin/env bash
# `docker exec` для контейнера, який працює на Fargate.
#
# Без ECS Exec потрапити всередину таски неможливо — там немає ні SSH, ні
# хоста, куди можна зайти. Працює це через SSM-агент, вбудований у Fargate:
# саме тому task role потребує дозволів ssmmessages:*.

set -euo pipefail

: "${AWS_PROFILE:=goit-aws-mds}"
: "${AWS_REGION:=eu-central-1}"
: "${PROJECT:=goit-mlops06}"

AWS=(aws --profile "$AWS_PROFILE" --region "$AWS_REGION")

command -v session-manager-plugin >/dev/null || {
  echo "✗ Потрібен session-manager-plugin:" >&2
  echo "    brew install --cask session-manager-plugin" >&2
  exit 1
}

TASK=$("${AWS[@]}" ecs list-tasks --cluster "$PROJECT-cluster" --service-name "$PROJECT-service" \
        --query 'taskArns[0]' --output text)

[ "$TASK" != "None" ] && [ -n "$TASK" ] || { echo "✗ Запущених задач немає." >&2; exit 1; }

echo "Заходжу в ${TASK##*/} …"
exec "${AWS[@]}" ecs execute-command \
  --cluster "$PROJECT-cluster" --task "$TASK" \
  --container model-api --interactive --command /bin/bash

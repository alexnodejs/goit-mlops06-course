#!/usr/bin/env bash
# Стежить за останнім виконанням Step Functions.
#
# Від завантаження батча до «сервіс віддає нову модель» минає 5-7 хвилин.
# Найбільший ризик демонстрації — не помилка, а мовчання. Тримайте цей
# скрипт в одній панелі, а граф у консолі — на екрані.

set -euo pipefail

: "${AWS_PROFILE:=goit-aws-mds}"
: "${AWS_REGION:=eu-central-1}"
: "${PIPE_DIR:=terraform-sfn-pipeline}"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; cd "$ROOT"
AWS=(aws --profile "$AWS_PROFILE" --region "$AWS_REGION")

ARN=$(terraform -chdir="$PIPE_DIR" output -raw state_machine_arn 2>/dev/null) \
  || { echo "✗ Пайплайн не розгорнуто" >&2; exit 1; }

EXEC=$("${AWS[@]}" stepfunctions list-executions --state-machine-arn "$ARN" \
        --max-results 1 --query 'executions[0].executionArn' --output text)
[ "$EXEC" != "None" ] && [ -n "$EXEC" ] || { echo "Виконань ще не було. Спробуйте: make batch N=1"; exit 0; }

echo "Стежу за ${EXEC##*:}"
echo ""
SEEN=""
while true; do
  STATUS=$("${AWS[@]}" stepfunctions describe-execution --execution-arn "$EXEC" --query status --output text)

  CURRENT=$("${AWS[@]}" stepfunctions get-execution-history --execution-arn "$EXEC" \
    --query "events[?type=='TaskStateEntered' || type=='ChoiceStateEntered' || type=='SucceedStateEntered'].stateEnteredEventDetails.name" \
    --output text 2>/dev/null | tr '\t' '\n' | grep -v '^$' | paste -sd' → ' - || true)

  if [ "$CURRENT" != "$SEEN" ] && [ -n "$CURRENT" ]; then
    echo "  $CURRENT"
    SEEN="$CURRENT"
  fi

  case "$STATUS" in
    RUNNING) sleep 5 ;;
    SUCCEEDED)
      echo ""
      echo "✓ ЗАВЕРШЕНО: $STATUS"
      "${AWS[@]}" stepfunctions describe-execution --execution-arn "$EXEC" --query output --output text \
        | python3 -c 'import json,sys
d = json.loads(sys.stdin.read())
for k in ("reason", "holdout_accuracy", "baseline_accuracy", "min_class_recall", "ci95", "holdout_n"):
    if k in d: print(f"  {k}: {d[k]}")
if "promoted" in d: print(f"  версія: {d[\"promoted\"][\"version\"]}")' 2>/dev/null || true
      break ;;
    *)
      echo ""
      echo "✗ $STATUS"
      "${AWS[@]}" stepfunctions describe-execution --execution-arn "$EXEC" --query 'cause' --output text 2>/dev/null || true
      break ;;
  esac
done

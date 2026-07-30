#!/usr/bin/env bash
# «Чи я досі плачу за це?» — головне питання студента в суботу.
# Читає ЛИШЕ стан AWS, нічого не змінює.

set -euo pipefail

: "${AWS_PROFILE:=goit-aws-mds}"
: "${AWS_REGION:=eu-central-1}"
: "${PROJECT:=goit-mlops06}"

AWS=(aws --profile "$AWS_PROFILE" --region "$AWS_REGION")

echo "── Ресурси $PROJECT в акаунті ($AWS_REGION) ──────────────────"

echo ""
echo "ALB (≈ \$0.035/год кожен):"
# aws повертає код 0 і порожній вивід, коли нічого не знайдено, тож `||` тут
# не спрацював би — перевіряємо саме порожнечу рядка.
ALBS=$("${AWS[@]}" elbv2 describe-load-balancers \
  --query "LoadBalancers[?starts_with(LoadBalancerName, '$PROJECT')].[LoadBalancerName,State.Code,DNSName]" \
  --output text 2>/dev/null || true)
if [ -n "$ALBS" ]; then echo "$ALBS" | sed 's/^/  /'; else echo "  —"; fi

echo ""
echo "ECS-сервіси (≈ \$0.056/год за таску 1vCPU/2GB):"
SERVICES=$("${AWS[@]}" ecs describe-services --cluster "$PROJECT-cluster" --services "$PROJECT-service" \
  --query 'services[?status==`ACTIVE`].[serviceName,status,desiredCount,runningCount]' \
  --output text 2>/dev/null || true)
if [ -n "$SERVICES" ]; then echo "$SERVICES" | sed 's/^/  /'; else echo "  —"; fi

echo ""
echo "ECR (\$0.10 за ГБ на місяць):"
"${AWS[@]}" ecr describe-repositories \
  --query "repositories[?starts_with(repositoryName, '$PROJECT')].repositoryName" \
  --output text 2>/dev/null | tr '\t' '\n' | sed 's/^/  /' | grep -v '^  $' || echo "  —"

echo ""
echo "Розмір образів у ECR (це СТИСНУТИЙ розмір — не той, що в docker images):"
# Беремо лише образи з тегами: buildx додатково пушить манифести атестацій
# (provenance/SBOM) без тегів, і в списку вони виглядають як шум.
IMAGES=$("${AWS[@]}" ecr describe-images --repository-name "$PROJECT-resnet18" \
  --query 'sort_by(imageDetails[?imageTags],&imagePushedAt)[*].[imageTags[0],imageSizeInBytes]' \
  --output text 2>/dev/null || true)
if [ -n "$IMAGES" ]; then
  echo "$IMAGES" | awk '{printf "  %-16s %.0f МіБ\n", $1, $2/1024/1024}'
else
  echo "  —"
fi

echo ""
echo "── Пайплайн дотренування (у спокої майже безкоштовний) ───────"

echo ""
echo "S3-бакет даних і реєстру:"
BUCKETS=$("${AWS[@]}" s3api list-buckets \
  --query "Buckets[?starts_with(Name, '$PROJECT-pipeline')].Name" --output text 2>/dev/null || true)
if [ -n "$BUCKETS" ]; then
  for b in $BUCKETS; do
    objects=$("${AWS[@]}" s3 ls "s3://$b" --recursive --summarize 2>/dev/null | grep "Total Objects" | awk '{print $3}' || echo "?")
    echo "  $b ($objects обʼєктів)"
  done
else
  echo "  —"
fi

echo ""
echo "Step Functions:"
SM=$("${AWS[@]}" stepfunctions list-state-machines \
  --query "stateMachines[?starts_with(name, '$PROJECT-pipeline')].[name]" --output text 2>/dev/null || true)
if [ -n "$SM" ]; then
  for m in $SM; do
    arn=$("${AWS[@]}" stepfunctions list-state-machines --query "stateMachines[?name=='$m'].stateMachineArn" --output text)
    running=$("${AWS[@]}" stepfunctions list-executions --state-machine-arn "$arn" \
      --status-filter RUNNING --query 'length(executions)' --output text 2>/dev/null || echo 0)
    echo "  $m (виконань зараз: $running)"
  done
else
  echo "  —"
fi

echo ""
echo "Тренувальні таски (тарифікуються, лише поки працюють):"
TASKS=$("${AWS[@]}" ecs list-tasks --cluster "$PROJECT-pipeline-cluster" \
  --desired-status RUNNING --query 'length(taskArns)' --output text 2>/dev/null || echo 0)
echo "  $TASKS"

cat <<'NOTE'

Що обовʼязково гасити:
  make down            стек Теми 3 (ALB + Fargate) ≈ $0.10/год  ← ЦЕ
  make down-pipeline   пайплайн ≈ $0.05/місяць у спокої — необовʼязково

Керована правила StepFunctionsGetEventsForECSTaskRule лишається після destroy.
Її створює AWS для інтеграції .sync, вона безкоштовна — це нормально.
NOTE

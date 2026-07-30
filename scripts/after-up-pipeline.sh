#!/usr/bin/env bash
set -euo pipefail
: "${PIPE_DIR:=terraform-sfn-pipeline}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; cd "$ROOT"

BUCKET=$(terraform -chdir="$PIPE_DIR" output -raw bucket)
CONSOLE=$(terraform -chdir="$PIPE_DIR" output -raw console_url)

cat <<EOT

════════════════════════════════════════════════════════════════
  ПАЙПЛАЙН ГОТОВИЙ

  Бакет:  s3://$BUCKET
  Граф:   $CONSOLE

  Далі:
    make seed         # залити заморожений holdout (один раз)
    make batch N=1    # завантажити батч → пайплайн запуститься сам
    make watch-pipeline

  Сценарій уроку:
    N=1  дисбаланс 50/6  → ВІДХИЛЕНО (вироджена модель)
    N=2  збалансований   → ПРОМОУТ, сервіс підхопить нову модель
    N=3  зіпсовані мітки → ВІДХИЛЕНО

  Знести: make down-pipeline
════════════════════════════════════════════════════════════════

EOT

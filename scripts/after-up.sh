#!/usr/bin/env bash
# Друкується після успішного apply: що робити далі.

set -euo pipefail

: "${TF_DIR:=terraform-ecs-alb}"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

URL=$(terraform -chdir="$TF_DIR" output -raw app_url)

cat <<EOF

════════════════════════════════════════════════════════════════
  СЕРВІС ПРАЦЮЄ

  Браузер:
    $URL/          ← головна демо-сторінка (drag&drop)
    $URL/docs      ← Swagger UI (потребує доступу до CDN)

  Термінал:
    curl $URL/health
    curl -F "file=@app/static/sample.jpg" $URL/predict

  Логи:      make logs
  Що йде:    make status
  ЗНЕСТИ:    make down      ← ≈ \$2.4 на добу, поки працює

  Схема з http:// обовʼязкова — балансувальник слухає лише HTTP,
  і браузер може спробувати підставити https:// самостійно.
════════════════════════════════════════════════════════════════

EOF

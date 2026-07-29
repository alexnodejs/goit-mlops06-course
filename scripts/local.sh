#!/usr/bin/env bash
# Піднімає локальний стек Compose і чекає, поки сервіс реально почне відповідати.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if [ ! -f app/model/resnet18.pt ]; then
  echo "✗ Немає app/model/resnet18.pt. Спочатку: make model" >&2
  exit 1
fi

docker compose up -d --build

echo -n "Чекаю на health check"
for _ in $(seq 1 60); do
  if curl -fsS http://localhost:8000/health >/dev/null 2>&1; then
    echo ""
    curl -s http://localhost:8000/health | python3 -m json.tool
    cat <<'READY'

✓ Готово.
    Браузер:  http://localhost:8000/        (drag&drop)
              http://localhost:8000/docs    (Swagger)
    Термінал: curl -F "file=@app/static/sample.jpg" http://localhost:8000/predict

    Зупинити: make local-down
READY
    exit 0
  fi
  echo -n "."
  sleep 2
done

echo ""
echo "✗ Сервіс не піднявся за 2 хвилини. Логи:" >&2
docker compose logs --tail 40 model-api >&2
exit 1

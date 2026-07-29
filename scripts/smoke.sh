#!/usr/bin/env bash
# Димовий тест ФІНАЛЬНОГО образу — того самого, що поїде в ECR.
#
# Навіщо він, якщо є юніт-тести: юніт-тести виконуються на стадії `test`,
# яка успадковує НЕПОЧИЩЕНИЙ venv зі стадії builder. Одного разу ми
# видалили з рантайму torch/bin — юніт-тести лишились зеленими, а
# продакшн-образ падав на `import torch`. Тестувати треба той артефакт,
# який реально їде в прод.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

: "${IMAGE:=goit-mlops06-resnet18}"
TAG="${1:-$IMAGE:local}"
PORT=8099
NAME=goit-mlops06-smoke

cleanup() { docker rm -f "$NAME" >/dev/null 2>&1 || true; }
trap cleanup EXIT
cleanup

echo "── Димовий тест образу $TAG ─────────────────────────────────"

docker run -d --name "$NAME" -p "$PORT:8000" "$TAG" >/dev/null

echo -n "Чекаю на /health"
for _ in $(seq 1 45); do
  if curl -fsS "http://localhost:$PORT/health" >/dev/null 2>&1; then
    echo " ✓"
    break
  fi
  if ! docker ps -q -f name="$NAME" | grep -q .; then
    echo ""
    echo "✗ Контейнер помер під час старту. Логи:" >&2
    docker logs "$NAME" 2>&1 | tail -25 >&2
    exit 1
  fi
  echo -n "."
  sleep 2
done

HEALTH=$(curl -fsS "http://localhost:$PORT/health") || {
  echo "✗ /health не відповів за 90 секунд" >&2
  docker logs "$NAME" 2>&1 | tail -25 >&2
  exit 1
}
echo "$HEALTH" | python3 -m json.tool

PREDICT=$(curl -fsS -F "file=@app/static/sample.jpg" "http://localhost:$PORT/predict") || {
  echo "✗ /predict впав" >&2
  docker logs "$NAME" 2>&1 | tail -25 >&2
  exit 1
}

printf '%s' "$PREDICT" | python3 -c '
import json, sys
data = json.load(sys.stdin)
predictions = data["predictions"]
assert len(predictions) == 3, predictions
print("Top-3:")
for p in predictions:
    print("   %-32s %5.1f%%" % (p["label"], p["probability"] * 100))
'

# Головна сторінка має віддаватись без інтернету — вона self-contained.
curl -fsS "http://localhost:$PORT/" | grep -q "drag" \
  && echo "✓ головна сторінка віддається" \
  || { echo "✗ головна сторінка не віддається" >&2; exit 1; }

echo "✓ образ робочий"

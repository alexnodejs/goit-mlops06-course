#!/usr/bin/env bash
# Репетиція тренування БЕЗ AWS.
#
# Найважливіший скрипт у цьому наборі. Числа quality gate не можна вперше
# бачити наживо перед аудиторією: якщо поріг виявиться заслабким або
# зависоким, демонстрація розсиплеться. Тому спершу проганяємо тут.
#
#   ./train-local.sh batch-1
#   ./train-local.sh batch-1,batch-2
#   ./train-local.sh batch-1,batch-2,batch-3

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

: "${DOCKER_PLATFORM:=linux/arm64}"
: "${TRAINER:=goit-mlops06-trainer}"
BATCHES="${1:-batch-1}"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

docker info >/dev/null 2>&1 || { echo "✗ Docker-демон не запущено" >&2; exit 1; }
[ -d data/holdout ] || { echo "✗ Немає data/holdout — виконайте data/prepare.py" >&2; exit 1; }

docker build --platform "$DOCKER_PLATFORM" --target runtime \
  -f training/Dockerfile -t "$TRAINER:local" training >/dev/null

docker run --rm --user "$(id -u):$(id -g)" \
  -v "$ROOT/data:/data:ro" -v "$OUT:/out" \
  -e LOCAL_OUT=/out -e OMP_NUM_THREADS="$(getconf _NPROCESSORS_ONLN)" \
  "$TRAINER:local" train.py --local /data --batches "$BATCHES"

#!/usr/bin/env bash
# Демонстрація крос-збірки: скільки коштує зібрати образ під ЧУЖУ архітектуру.
#
# У звичайному робочому процесі (make up) ми цього не робимо — Fargate
# піднімається під ту саму архітектуру, що й хост, тож емуляції немає взагалі.
# Але зрозуміти ціну питання варто: більшість CI-раннерів — x86_64, і саме
# там ви зіткнетесь з цим по-справжньому.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

: "${DOCKER_PLATFORM:=linux/arm64}"
: "${IMAGE:=goit-mlops06-resnet18}"

NATIVE="$DOCKER_PLATFORM"
FOREIGN=linux/amd64
[ "$NATIVE" = "linux/amd64" ] && FOREIGN=linux/arm64

timed_build() {
  local platform="$1" tag="$2" started
  started=$(date +%s)
  docker build --platform "$platform" --target runtime -f app/Dockerfile -t "$tag" app >/dev/null 2>&1
  echo $(( $(date +%s) - started ))
}

echo "── Крос-збірка: $NATIVE (нативно) vs $FOREIGN (емуляція) ──"
echo "Кеш шарів навмисно НЕ скидаємо — міряємо реалістичний повтор."
echo ""

echo -n "Нативно ($NATIVE)… "
NATIVE_TIME=$(timed_build "$NATIVE" "$IMAGE:native")
echo "${NATIVE_TIME}с"

echo -n "Під емуляцією ($FOREIGN)… "
FOREIGN_TIME=$(timed_build "$FOREIGN" "$IMAGE:foreign")
echo "${FOREIGN_TIME}с"

echo ""
echo "Нативно:       ${NATIVE_TIME}с"
echo "Емуляція:      ${FOREIGN_TIME}с"
if [ "$NATIVE_TIME" -gt 0 ]; then
  echo "Різниця:       $(python3 -c "print(f'{$FOREIGN_TIME/$NATIVE_TIME:.1f}x')")"
fi

cat <<EOF

Що з цим робити:
  * На Apple Silicon увімкніть Rosetta (Docker Desktop -> Settings -> General).
    Без неї працює QEMU, і різниця буде не в рази, а в десятки разів.
  * НЕ запускайте amd64-образ з torch на arm64-хості: torch обирає AVX2-ядра
    за CPUID і падає з "Illegal instruction". Збирати можна, запускати — ні.
  * Найпростіше рішення — деплоїти на ту саму архітектуру, що й хост збірки.
    Саме тому Makefile визначає її через uname -m.
EOF

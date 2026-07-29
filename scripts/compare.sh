#!/usr/bin/env bash
# Fat vs Slim (слайд 46) — на РЕАЛЬНИХ числах, а не на картинці зі слайда.
#
# За замовчуванням нічого не збирає і нічого не качає: використовує
# `pip install --dry-run --report`, який показує повний список пакетів, що
# були б встановлені, разом з посиланнями на колеса. Розміри дізнаємось
# HEAD-запитами. Ціна питання — секунд десять.
#
#   ./compare.sh            швидкий звіт (безпечно робити наживо)
#   ./compare.sh --build    реальна збірка обох образів (~10 ГБ, ЗАЗДАЛЕГІДЬ!)
#
# Платформу можна перевизначити:  PLATFORM=linux/amd64 ./compare.sh

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

: "${DOCKER_PLATFORM:=linux/amd64}"
: "${PLATFORM:=$DOCKER_PLATFORM}"
: "${IMAGE:=goit-mlops06-resnet18}"

PY_IMAGE=python:3.12-slim
CPU_INDEX=https://download.pytorch.org/whl/cpu

# Пакети наївного варіанту: звичайний PyPI, torch без суфікса, torchvision у рантаймі.
NAIVE_PKGS=(torch torchvision fastapi uvicorn pillow python-multipart redis)
# Оптимізований: CPU-індекс, явний +cpu, без torchvision.
SLIM_PKGS=(torch==2.13.0+cpu fastapi uvicorn pillow python-multipart redis)

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

dry_run() {
  # $1 — імʼя звіту, далі — аргументи pip
  local name="$1"; shift
  docker run --rm --platform "$PLATFORM" -v "$TMP:/out" "$PY_IMAGE" \
    pip install --dry-run --quiet --report "/out/$name.json" "$@" >/dev/null 2>&1 \
    || { echo "✗ pip не зміг порахувати варіант '$name' для $PLATFORM" >&2; return 1; }
}

echo "── Fat vs Slim, платформа $PLATFORM ─────────────────────────"
echo "Рахую (нічого не встановлюється й не збирається)…"

dry_run naive "${NAIVE_PKGS[@]}"
dry_run slim --extra-index-url "$CPU_INDEX" "${SLIM_PKGS[@]}"

python3 - "$TMP/naive.json" "$TMP/slim.json" <<'PY'
import json, sys
from concurrent.futures import ThreadPoolExecutor
from urllib.request import Request, urlopen

CUDA_MARKERS = ("nvidia", "triton", "cuda", "cudnn", "nccl", "cublas", "cusparse", "cufft")

def load(path):
    with open(path) as fh:
        report = json.load(fh)
    out = []
    for item in report.get("install", []):
        meta = item.get("metadata", {})
        url = item.get("download_info", {}).get("url", "")
        out.append({"name": meta.get("name", "?"), "version": meta.get("version", "?"), "url": url})
    return out

# CDN PyTorch віддає 403 на дефолтний User-Agent urllib, тож представляємось
# браузером. Без цього torch мовчки рахувався б як 0 МБ — і вся таблиця
# показувала б красиву, але брехливу цифру.
HEADERS = {"User-Agent": "Mozilla/5.0 (compare.sh)"}


def size_of(pkg):
    if not pkg["url"].startswith("http"):
        return 0
    try:
        with urlopen(Request(pkg["url"], method="HEAD", headers=HEADERS), timeout=20) as response:
            return int(response.headers.get("Content-Length", 0))
    except Exception:
        return 0

def measure(packages):
    with ThreadPoolExecutor(max_workers=16) as pool:
        for pkg, size in zip(packages, pool.map(size_of, packages)):
            pkg["size"] = size
    return packages

def mb(value):
    return value / 1024 / 1024

naive = measure(load(sys.argv[1]))
slim = measure(load(sys.argv[2]))

naive_total = sum(p["size"] for p in naive)
slim_total = sum(p["size"] for p in slim)
cuda = [p for p in naive if any(m in p["name"].lower() for m in CUDA_MARKERS)]
cuda_total = sum(p["size"] for p in cuda)

print()
print(f"{'':28} {'НАЇВНО':>14} {'ОПТИМІЗОВАНО':>14}")
print("─" * 60)
print(f"{'Пакетів до встановлення':28} {len(naive):>14} {len(slim):>14}")
print(f"{'Завантажень, МБ':28} {mb(naive_total):>14.0f} {mb(slim_total):>14.0f}")
print(f"{'З них CUDA-стек, МБ':28} {mb(cuda_total):>14.0f} {0:>14}")
print("─" * 60)
if slim_total:
    print(f"{'Різниця':28} {naive_total / slim_total:>13.1f}x {'':>14}")

if cuda:
    print()
    print(f"CUDA-пакети, які наївний варіант тягне на CPU-інстанс ({len(cuda)} шт.):")
    for pkg in sorted(cuda, key=lambda p: -p["size"])[:10]:
        print(f"   {pkg['name']:<34} {mb(pkg['size']):>8.0f} МБ")
    if len(cuda) > 10:
        print(f"   … і ще {len(cuda) - 10}")
    print()
    print("Жоден з них не виконає НІ ОДНОЇ інструкції на Fargate без GPU.")
else:
    print()
    print("На цій платформі PyPI-колесо torch не тягне CUDA-стек.")
    print("Спробуйте: PLATFORM=linux/amd64 make compare — там різниця драматична.")

# Якщо якийсь розмір не виміряли — краще сказати про це вголос, ніж показати
# занижене число з упевненим виглядом.
unknown = [p["name"] for p in naive + slim if not p["size"]]
if unknown:
    print()
    print(f"! Не вдалося дізнатись розмір {len(unknown)} пакетів: {', '.join(sorted(set(unknown))[:6])}")
    print("  Підсумки нижчі за реальні.")

print()
print("Це розміри ЗАВАНТАЖЕНЬ. Розпакованими в образі вони більші приблизно вдвічі.")
PY

if [ "${1:-}" != "--build" ]; then
  cat <<'EOF'

Щоб перевірити реальною збіркою (довго, ~10 ГБ трафіку — робіть заздалегідь):
    make compare-build
EOF
  exit 0
fi

echo ""
echo "── Реальна збірка обох образів ──────────────────────────────"

build_and_time() {
  local tag="$1" dockerfile="$2" target="${3:-}"
  local args=(build --platform "$PLATFORM" -f "app/$dockerfile" -t "$tag" app --progress=plain)
  [ -n "$target" ] && args+=(--target "$target")
  local started
  started=$(date +%s)
  docker "${args[@]}" >/dev/null 2>&1 || { echo "✗ збірка $tag впала" >&2; return 1; }
  echo $(( $(date +%s) - started ))
}

echo "Збираю оптимізований…"
SLIM_TIME=$(build_and_time "$IMAGE:slim" Dockerfile runtime)
echo "Збираю наївний (це надовго)…"
NAIVE_TIME=$(build_and_time "$IMAGE:naive" Dockerfile.naive)

printf '\n%-22s %14s %14s\n' "" "НАЇВНО" "ОПТИМІЗОВАНО"
printf '%s\n' "──────────────────────────────────────────────────────"
printf '%-22s %14s %14s\n' "Розмір образу" \
  "$(docker images --format '{{.Size}}' "$IMAGE:naive")" \
  "$(docker images --format '{{.Size}}' "$IMAGE:slim")"
printf '%-22s %14s %14s\n' "Шарів" \
  "$(docker history -q "$IMAGE:naive" | wc -l | tr -d ' ')" \
  "$(docker history -q "$IMAGE:slim" | wc -l | tr -d ' ')"
printf '%-22s %13ss %13ss\n' "Час збірки" "$NAIVE_TIME" "$SLIM_TIME"

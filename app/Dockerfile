# syntax=docker/dockerfile:1
#
# ОПТИМІЗОВАНИЙ образ (слайди 41-46). Порівняння з наївним варіантом —
# `make compare`, наївний варіант лежить у Dockerfile.naive.
#
# Що саме тут зроблено:
#   1. Multi-stage: pip, його кеш і тимчасові файли лишаються в стадії builder
#      і НЕ потрапляють у фінальний образ.
#   2. CPU-only колеса torch (див. requirements.txt) — мінус ~9 ГБ CUDA-стеку.
#   3. Порядок шарів: те, що змінюється рідко (залежності), йде ПЕРЕД тим,
#      що змінюється щохвилини (код). Правка main.py перезбирає образ за
#      ~10 секунд замість кількох хвилин.
#   4. Базовий образ slim (~125 МБ проти ~1 ГБ у повного python).
#   5. Запуск від непривілейованого користувача.


# ─────────────────────── Стадія 1: збірка залежностей ───────────────────────
FROM python:3.12-slim AS builder

ENV PIP_DISABLE_PIP_VERSION_CHECK=1 \
    PIP_ROOT_USER_ACTION=ignore

WORKDIR /build

# Спершу — ТІЛЬКИ файл залежностей. Поки він не змінився, Docker бере
# наступний (найдовший) шар з кешу, навіть якщо весь код переписано.
COPY requirements.txt .

# cache mount тримає завантажені колеса між збірками поза образом:
# 190-мегабайтне колесо torch качається один раз на машину, а не щоразу.
RUN --mount=type=cache,target=/root/.cache/pip \
    python -m venv /opt/venv \
    && /opt/venv/bin/pip install --upgrade pip \
    && /opt/venv/bin/pip install -r requirements.txt


# ────────────────────── Стадія 2: чистка залежностей ────────────────────────
# Слайд 43, «очистка після встановлення». Прибираємо те, що фізично не може
# знадобитись під час інференсу.
#
# Чому окрема стадія, а не rm у рантаймі: видалення файлу в наступному шарі
# НЕ зменшує образ — дані лишаються в нижньому шарі, а зверху лягає лише
# позначка «видалено». Зменшує розмір тільки те, що ніколи туди не потрапило.
# Runtime копіює venv саме звідси, тож видалене не існує для нього взагалі.
#
#   torch/test    (~90 МБ) — бінарники тестів самого PyTorch
#   torch/include (~63 МБ) — C++ заголовки для збірки розширень
#   pip/setuptools (~22 МБ) — у рантаймі ми нічого не встановлюємо
#
# А ОСЬ torch/bin (~48 МБ) ВИДАЛЯТИ НЕ МОЖНА, хоч і дуже хочеться: torch
# перевіряє наявність torch_shm_manager прямо в __init__.py, і без нього
# `import torch` падає з RuntimeError. Ми на це вже наступили — і найгірше,
# що юніт-тести цього НЕ помітили: вони ганяються на стадії builder, де
# чистки ще не було. Саме тому `make test` додатково піднімає фінальний
# образ і стукає в нього по-справжньому (scripts/smoke.sh).
#
# .pyc НЕ чіпаємо навмисно: без них torch байт-компілювався б при першому
# імпорті вже в контейнері, додаючи 5-20 секунд саме до холодного старту.
FROM builder AS prune

RUN rm -rf /opt/venv/lib/python3.12/site-packages/torch/test \
           /opt/venv/lib/python3.12/site-packages/torch/include \
    && /opt/venv/bin/pip uninstall -y pip setuptools


# ─────────────────────────── Стадія 3: тести ────────────────────────────────
# Успадковує venv від builder (а НЕ від prune — тут pip ще потрібен).
# Використовується лише через `make test`; у фінальний образ не входить.
FROM builder AS test

RUN --mount=type=cache,target=/root/.cache/pip \
    /opt/venv/bin/pip install pytest==9.1.1 httpx==0.28.1

WORKDIR /app
COPY model/ ./model/
COPY static/ ./static/
COPY main.py ./
COPY tests/ ./tests/

ENV PATH="/opt/venv/bin:$PATH" PYTHONPATH=/app
RUN python -m pytest -q


# ────────────────────────── Стадія 4: рантайм ───────────────────────────────
# Чиста база: сюди приїжджає лише почищений venv і код. Ні pip-кешу,
# ні компіляторів, ні requirements.txt, ні тестів.
FROM python:3.12-slim AS runtime

ENV PATH="/opt/venv/bin:$PATH" \
    PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=0 \
    OMP_NUM_THREADS=1 \
    MKL_NUM_THREADS=1

COPY --from=prune /opt/venv /opt/venv

# Непривілейований користувач: якщо контейнер скомпрометують, зловмисник
# не отримає root навіть усередині контейнера.
#
# Користувача створюємо ДО копіювання, а власника виставляємо прапорцем
# --chown прямо в COPY. Якби ми зробили `RUN chown -R /app` після копіювання,
# Docker створив би ще один шар з ПОВНОЮ копією всіх змінених файлів —
# тобто модель на 45 МБ лежала б в образі двічі.
RUN useradd --create-home --uid 10001 appuser

WORKDIR /app

# Порядок за частотою змін: модель (45 МБ, майже ніколи) → статика → код.
COPY --chown=appuser:appuser model/ ./model/
COPY --chown=appuser:appuser static/ ./static/
COPY --chown=appuser:appuser main.py ./

USER appuser

EXPOSE 8000

# У slim-образі НЕМАЄ curl чи wget — це і є та сама «безпека через
# відсутність зайвого» зі слайда 43. Тому health check пишемо на Python.
HEALTHCHECK --interval=15s --timeout=5s --start-period=90s --retries=3 \
    CMD python -c "import urllib.request,sys; sys.exit(0 if urllib.request.urlopen('http://127.0.0.1:8000/health', timeout=4).status == 200 else 1)"

# `python -m uvicorn`, а не `uvicorn`: консольний скрипт залежить від shebang,
# який може вказувати на інший інтерпретатор після копіювання venv між стадіями.
# --workers 1 — кілька воркерів × torch не влізуть у 2 ГБ памʼяті таски.
CMD ["python", "-m", "uvicorn", "main:app", "--host", "0.0.0.0", "--port", "8000", "--workers", "1"]

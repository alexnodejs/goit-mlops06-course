# syntax=docker/dockerfile:1
#
# ТРЕТІЙ образ у цьому репозиторії — і три різні набори залежностей:
#
#   app/Dockerfile.export  torch + torchvision           ~1.34 ГБ   експорт моделі
#   app/Dockerfile         torch + Pillow                 255 МіБ*  сервінг
#   training/Dockerfile    torch + torchvision + boto3   ~300 МіБ*  тренування
#                                                        (* стиснуті, як у ECR)
#
# Чому тренер — окрема тека, а не ще одна стадія в app/Dockerfile:
# terraform-ecs-alb/ecr.tf рахує тег образу інференсу як md5 від app/*.py.
# Якби train.py лежав у app/, кожна правка тренувального коду міняла б тег
# продакшн-образу і спричиняла зайвий 4-хвилинний редеплой живого сервісу.


# ─────────────────────── Стадія 1: залежності + ваги ────────────────────────
FROM python:3.12-slim AS builder

ENV PIP_DISABLE_PIP_VERSION_CHECK=1 \
    PIP_ROOT_USER_ACTION=ignore

WORKDIR /build
COPY requirements-train.txt .

RUN --mount=type=cache,target=/root/.cache/pip \
    python -m venv /opt/venv \
    && /opt/venv/bin/pip install --upgrade pip \
    && /opt/venv/bin/pip install -r requirements-train.txt

# Ваги ImageNet (~45 МБ) запікаємо в образ ПІД ЧАС ЗБІРКИ.
#
# Інакше torchvision качав би їх із download.pytorch.org при кожному запуску
# таски — тобто демо на уроці залежало б від інтернету в аудиторії. Це рівно
# та проблема, через яку в цьому репо /docs вважається ненадійним (тягне JS
# з CDN), а список класів генерується з метаданих ваг, а не з URL на GitHub.
ENV TORCH_HOME=/opt/torch
RUN /opt/venv/bin/python -c \
    "from torchvision.models import resnet18, ResNet18_Weights; resnet18(weights=ResNet18_Weights.IMAGENET1K_V1)"


# ─────────────────────── Стадія 2: чистка залежностей ───────────────────────
FROM builder AS prune

# torch/test і torch/include не потрібні для тренування так само, як і для
# інференсу. А от torch/bin ЧІПАТИ НЕ МОЖНА: torch перевіряє наявність
# torch_shm_manager прямо в __init__.py. Ми на цьому вже наступили в Темі 3 —
# див. коментар в app/Dockerfile.
RUN rm -rf /opt/venv/lib/python3.12/site-packages/torch/test \
           /opt/venv/lib/python3.12/site-packages/torch/include \
    && /opt/venv/bin/pip uninstall -y pip setuptools


# ────────────────────────── Стадія 3: рантайм ───────────────────────────────
FROM python:3.12-slim AS runtime

ENV PATH="/opt/venv/bin:$PATH" \
    PYTHONUNBUFFERED=1 \
    TORCH_HOME=/opt/torch \
    # Fargate НЕ віддає AWS_REGION, а IMDS там немає — без цього рядка
    # boto3 падає з NoRegionError. Значення перекривається в task definition.
    AWS_REGION=eu-central-1 \
    AWS_DEFAULT_REGION=eu-central-1 \
    AWS_EC2_METADATA_DISABLED=true

COPY --from=prune /opt/venv /opt/venv
COPY --from=prune /opt/torch /opt/torch

RUN useradd --create-home --uid 10001 trainer

WORKDIR /app
COPY --chown=trainer:trainer common.py train.py ./

USER trainer

# OMP_NUM_THREADS тут НЕ фіксуємо в 1, на відміну від образу інференсу:
# тренер отримує 2 vCPU, і з одним потоком ми платили б за два ядра,
# використовуючи одне. Значення приходить із task definition.

ENTRYPOINT ["python"]
CMD ["train.py"]

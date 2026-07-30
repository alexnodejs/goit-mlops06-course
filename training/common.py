"""Спільний код тренера: препроцесинг, доступ до S3, робота з класами.

НАЙВАЖЛИВІШЕ В ЦЬОМУ ФАЙЛІ — функція preprocess(). Вона мусить бути
ПОБІТОВО тією самою, що й у app/main.py. Якщо тренер міряє точність на одному
препроцесингу, а прод рахує передбачення на іншому, то заявлена точність —
це просто неправда, і жоден quality gate її не впіймає.

Тому код навмисно продубльовано, а не імпортовано: app/ і training/ — це два
різні образи з різними наборами залежностей, спільної бібліотеки між ними немає.
Ціна дублювання — цей коментар; ціна спільного пакета була б значно вищою.
"""

from __future__ import annotations

import os
from io import BytesIO
from pathlib import Path

import torch
from PIL import Image, ImageOps

# Ті самі константи, що в app/main.py.
MEAN = torch.tensor([0.485, 0.456, 0.406]).view(3, 1, 1)
STD = torch.tensor([0.229, 0.224, 0.225]).view(3, 1, 1)

# Порядок класів фіксуємо сортуванням. Індекс 0 = ants, 1 = bees.
# Якби порядок «поїхав» між запусками, стара й нова модель мали б різні
# значення тих самих індексів — і метрики стали б несумісними.
def class_names(root: Path) -> list[str]:
    return sorted(d.name for d in root.iterdir() if d.is_dir() and not d.name.startswith("."))


def preprocess(image: Image.Image) -> torch.Tensor:
    """resize(коротка сторона 256) → center-crop(224) → нормалізація ImageNet."""
    image = ImageOps.exif_transpose(image)
    image = image.convert("RGB")

    width, height = image.size
    scale = 256 / min(width, height)
    image = image.resize((round(width * scale), round(height * scale)), Image.BILINEAR)

    width, height = image.size
    left, top = (width - 224) // 2, (height - 224) // 2
    image = image.crop((left, top, left + 224, top + 224))

    tensor = torch.frombuffer(bytearray(image.tobytes()), dtype=torch.uint8)
    tensor = tensor.view(224, 224, 3).permute(2, 0, 1).float().div(255.0)
    return (tensor - MEAN) / STD


def load_image(source) -> torch.Tensor:
    """source — шлях на диску або bytes із S3."""
    if isinstance(source, (bytes, bytearray)):
        return preprocess(Image.open(BytesIO(source)))
    return preprocess(Image.open(source))


def s3_client():
    """boto3-клієнт з короткими таймаутами.

    Дефолтні 60 с × 5 спроб означають, що зависла мережа з'їсть 5 хвилин
    мовчки. У Fargate немає IMDS, тож регіон треба задавати явно, інакше
    botocore падає з NoRegionError.
    """
    import boto3
    from botocore.config import Config

    return boto3.client(
        "s3",
        region_name=os.environ.get("AWS_REGION", "eu-central-1"),
        config=Config(
            connect_timeout=5,
            read_timeout=30,
            retries={"max_attempts": 3, "mode": "standard"},
        ),
    )


def set_threads() -> int:
    """Кількість потоків torch = виділені таск-і vCPU.

    В app/main.py жорстко стоїть set_num_threads(1) — це правильно для
    інференсу на 1 vCPU. Сюди цей рядок копіювати НЕ МОЖНА: тренер отримує
    2 vCPU, і з одним потоком ми б платили за два ядра, використовуючи одне.
    """
    threads = int(os.environ.get("OMP_NUM_THREADS", "2"))
    torch.set_num_threads(threads)
    return threads

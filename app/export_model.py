"""Експорт ResNet18 у формат TorchScript (слайд 35 презентації).

Файл навмисно називається export_model.py, а не train.py: ми нічого не тренуємо.
Беремо готові ваги ImageNet і перепаковуємо модель у формат, придатний для
інференсу та деплою.

Запускається через `make model` — усередині контейнера з тим самим запіненим
torch, що й у продакшн-образі. Результат:

    app/model/resnet18.pt            — TorchScript-архів (~45 МБ, у .gitignore)
    app/model/imagenet_classes.txt   — 1000 міток (комітиться в git)
    app/static/sample.jpg            — тестове зображення для демо

Чому саме TorchScript:
  * архів самодостатній — містить і граф, і ваги;
  * для завантаження не потрібен ані torchvision, ані код класу моделі;
  * не залежить від архітектури CPU: .pt, зроблений на arm64-Mac, спокійно
    вантажиться на x86_64-Fargate.
"""

from __future__ import annotations

import sys
import urllib.error
import urllib.request
from pathlib import Path

import torch
from torchvision.models import ResNet18_Weights, resnet18

HERE = Path(__file__).resolve().parent
MODEL_DIR = HERE / "model"
STATIC_DIR = HERE / "static"

MODEL_PATH = MODEL_DIR / "resnet18.pt"
CLASSES_PATH = MODEL_DIR / "imagenet_classes.txt"
SAMPLE_PATH = STATIC_DIR / "sample.jpg"

# Канонічне тестове зображення з репозиторію pytorch/hub (собака породи самоїд).
SAMPLE_URL = "https://raw.githubusercontent.com/pytorch/hub/master/images/dog.jpg"


def export_model() -> None:
    """Трасує ResNet18 і зберігає замороженим TorchScript-архівом."""
    weights = ResNet18_Weights.IMAGENET1K_V1
    model = resnet18(weights=weights)
    model.eval()

    # trace, а не script: torch.jit.script на моделях torchvision регулярно
    # ламається між версіями, бо чіпляється за анотації типів усередині
    # бібліотеки. trace просто протягує приклад через граф.
    example = torch.randn(1, 3, 224, 224)
    with torch.no_grad():
        traced = torch.jit.trace(model, example)

    # freeze вшиває ваги в граф як константи та згортає dropout/batchnorm.
    # Дає трохи менший файл і швидший перший forward.
    frozen = torch.jit.freeze(traced)

    # Перевіряємо, що заморожена копія рахує те саме, що й оригінал.
    with torch.no_grad():
        expected = model(example)
        actual = frozen(example)
    max_diff = (expected - actual).abs().max().item()
    if max_diff > 1e-4:
        raise SystemExit(f"TorchScript розійшовся з оригіналом: max diff {max_diff}")

    MODEL_DIR.mkdir(parents=True, exist_ok=True)
    frozen.save(str(MODEL_PATH))

    size_mb = MODEL_PATH.stat().st_size / 1024 / 1024
    print(f"✓ {MODEL_PATH.relative_to(HERE.parent)} — {size_mb:.1f} МБ (max diff {max_diff:.2e})")

    # Мітки беремо з метаданих САМИХ ваг, а не з URL на GitHub. Так мітки
    # фізично не можуть розʼїхатись з вагами, і немає зовнішньої залежності,
    # яка може відвалитись під час уроку.
    categories = weights.meta["categories"]
    CLASSES_PATH.write_text("\n".join(categories) + "\n", encoding="utf-8")
    print(f"✓ {CLASSES_PATH.relative_to(HERE.parent)} — {len(categories)} класів")


def fetch_sample() -> None:
    """Кладе тестове фото в static/. Без мережі — малює заглушку."""
    STATIC_DIR.mkdir(parents=True, exist_ok=True)
    if SAMPLE_PATH.exists():
        print(f"• {SAMPLE_PATH.relative_to(HERE.parent)} вже на місці — пропускаю")
        return

    try:
        with urllib.request.urlopen(SAMPLE_URL, timeout=15) as response:
            SAMPLE_PATH.write_bytes(response.read())
        print(f"✓ {SAMPLE_PATH.relative_to(HERE.parent)} завантажено")
    except (urllib.error.URLError, TimeoutError, OSError) as exc:
        # Офлайн — не валимо весь експорт через картинку.
        print(f"! Не вдалося завантажити тестове фото ({exc}). Малюю заглушку.")
        from PIL import Image

        Image.new("RGB", (640, 480), (110, 140, 90)).save(SAMPLE_PATH, quality=90)
        print(f"✓ {SAMPLE_PATH.relative_to(HERE.parent)} — синтетична заглушка")


def main() -> int:
    print(f"torch {torch.__version__}")
    export_model()
    fetch_sample()
    print("\nГотово. Далі: make local (локально) або make up (в AWS).")
    return 0


if __name__ == "__main__":
    sys.exit(main())

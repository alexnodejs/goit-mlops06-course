"""Готує навчальний датасет із hymenoptera_data (мурахи / бджоли).

Джерело: https://download.pytorch.org/tutorial/hymenoptera_data.zip
Це канонічний датасет з офіційного туторіалу PyTorch про transfer learning.

Скрипт запускається ОДИН РАЗ автором курсу; його результат комітиться в git,
щоб `make seed` працював без інтернету. Студентам запускати не потрібно.

    python3 data/prepare.py ~/Downloads/hymenoptera_data

Що робить:
  1. Зменшує зображення до 320 px по короткій стороні (для навчання все одно
     ріжеться до 224) — 45 МБ перетворюються на ~6 МБ, які не соромно тримати в git.
  2. Оригінальний val-спліт (153 зображення) стає ЗАМОРОЖЕНИМ holdout.
     Він ніколи не потрапляє в тренування і не змінюється між запусками —
     інакше порівнювати точність різних версій моделі не має сенсу.
  3. Train-спліт (245 зображень) ріже на три батчі, які студент завантажує
     по черзі. Третій — НАВМИСНО ЗІПСОВАНИЙ: зображення бджіл лежать у теці
     ants/ і навпаки. На ньому quality gate має відхилити промоут.

Розподіл детермінований (сортування за іменем + рівномірне чергування),
тож повторний запуск дає той самий результат.

ЧОМУ ПЕРШИЙ БАТЧ НЕЗБАЛАНСОВАНИЙ (50 мурах проти 6 бджіл)

Спершу ми зробили перший батч просто маленьким. Виявилось, що це не працює:
заморожені фічі ResNet18 роблять мурах і бджіл майже лінійно роздільними, тож
80 зображень одразу дають ~0.93, а другий батч додає лише ~1-2 п.п. — це в
межах довірчого інтервалу, тобто чесний gate мусив би відхилити його як шум.
А якщо зменшити батч до 6-12 зображень, результат стрибає непередбачувано
(зміряно: 0.88, потім 0.50, потім 0.83) — для живого уроку непридатно.

Тому перший батч не малий, а НЕЗБАЛАНСОВАНИЙ. Це дає стабільно відтворювану
вироджену модель «завжди відповідай ants»: recall ants = 1.00, recall bees = 0.27.
Дисбаланс класів — найпоширеніша реальна проблема з даними, і саме на ній
критерій «мінімальний recall по класах» показує, навіщо він потрібен:
загальна точність 0.60 ще могла б здатись «майже прийнятною», а нульовий
recall на другому класі — ні.

Отриманий сценарій прогону (числа зміряні, див. README):

    batch-1  0.60, recall bees 0.27  → ВІДХИЛЕНО (поріг 0.80 і recall 0.50)
    batch-2  0.92, recall bees 0.86  → ПРОМОУТ
    batch-3  0.71 (отруєний)         → ВІДХИЛЕНО (гірше за поточну і за поріг)

Кожен критерій gate отримує власну демонстрацію.
"""

from __future__ import annotations

import shutil
import sys
from pathlib import Path

from PIL import Image, ImageOps

CLASSES = ["ants", "bees"]
SHORT_SIDE = 320
JPEG_QUALITY = 85
N_BATCHES = 3
POISONED_BATCH = 3  # саме цей батч має завалити quality gate

# Навмисний дисбаланс першого батча — пояснення в докстрингу вище.
BATCH_1_SIZES = {"ants": 50, "bees": 6}

HERE = Path(__file__).resolve().parent


def shrink(src: Path, dst: Path) -> None:
    """Зменшує зображення до SHORT_SIDE по короткій стороні."""
    image = ImageOps.exif_transpose(Image.open(src)).convert("RGB")
    width, height = image.size
    scale = SHORT_SIDE / min(width, height)
    if scale < 1:
        image = image.resize((round(width * scale), round(height * scale)), Image.LANCZOS)
    dst.parent.mkdir(parents=True, exist_ok=True)
    image.save(dst, "JPEG", quality=JPEG_QUALITY, optimize=True)


def build_holdout(source: Path) -> int:
    """Оригінальний val-спліт → заморожений holdout."""
    total = 0
    for cls in CLASSES:
        for src in sorted((source / "val" / cls).glob("*.jpg")):
            shrink(src, HERE / "holdout" / cls / src.name)
            total += 1
    return total


def build_batches(source: Path) -> dict[int, int]:
    """Train-спліт → 3 батчі. Перший навмисно крихітний, третій — отруєний."""
    counts: dict[int, int] = {i: 0 for i in range(1, N_BATCHES + 1)}

    for cls in CLASSES:
        files = sorted((source / "train" / cls).glob("*.jpg"))
        head = BATCH_1_SIZES[cls]

        for index, src in enumerate(files):
            if index < head:
                batch = 1
            else:
                # Решту ділимо навпіл чергуванням, а не підряд: так батч-2
                # і батч-3 отримують зображення з усього діапазону й схожі
                # за складністю.
                batch = 2 if (index - head) % 2 == 0 else 3

            if batch == POISONED_BATCH:
                # Ось воно: мурахи їдуть у теку bees/, бджоли — в ants/.
                # Класична помилка розмітки, і саме її має впіймати gate.
                label = CLASSES[1 - CLASSES.index(cls)]
            else:
                label = cls

            shrink(src, HERE / "batches" / f"batch-{batch}" / label / src.name)
            counts[batch] += 1

    return counts


def main() -> int:
    if len(sys.argv) != 2:
        print(__doc__)
        return 2

    source = Path(sys.argv[1]).expanduser().resolve()
    if not (source / "train").is_dir() or not (source / "val").is_dir():
        print(f"✗ У {source} немає тек train/ і val/", file=sys.stderr)
        return 1

    for stale in ("holdout", "batches"):
        shutil.rmtree(HERE / stale, ignore_errors=True)

    holdout = build_holdout(source)
    batches = build_batches(source)

    print(f"✓ holdout (заморожений): {holdout} зображень")
    for batch, count in batches.items():
        mark = "  ← НАВМИСНО ЗІПСОВАНИЙ (мітки переставлені)" if batch == POISONED_BATCH else ""
        print(f"✓ batch-{batch}: {count} зображень{mark}")

    size_mb = sum(f.stat().st_size for f in HERE.rglob("*.jpg")) / 1024 / 1024
    print(f"\nЗагалом на диску: {size_mb:.1f} МБ")
    return 0


if __name__ == "__main__":
    sys.exit(main())

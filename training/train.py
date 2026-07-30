"""Дотренування ResNet18 на нових даних (transfer learning).

Два режими, ОДИН і той самий код — щоб те, що ви відрепетирували локально,
поводилось на Fargate так само:

    # локально, для репетиції перед уроком
    python train.py --local data --batches batch-1,batch-2

    # у ECS, як його запускає Step Functions
    BUCKET=... MANIFEST_KEY=runs/<run>/manifest.json OUTPUT_PREFIX=runs/<run>/candidates/0.01 \
      LEARNING_RATE=0.01 python train.py

Підхід — «заморожений backbone + лінійна голова на кешованих фічах»:

  1. Проганяємо всі зображення через ResNet18 БЕЗ останнього шару рівно один
     раз і зберігаємо 512-вимірні вектори.
  2. Тренуємо на цих векторах звичайний nn.Linear(512, 2).

Крок 1 — єдине, що реально коштує часу; крок 2 виконується за секунди, тож
30 епох коштують стільки ж, скільки одна. На 2 vCPU повний цикл — ~30-40 секунд
замість ~3 хвилин, якщо тренувати всю мережу.

Ціна цього рішення, і про неї треба сказати вголос: кешовані фічі означають
ФІКСОВАНІ трансформації, тобто ніякої аугментації. На 245 зображеннях це
прийнятно, на реальному датасеті — вже ні.

Оцінка робиться ТУТ, а не в Lambda: у Lambda фізично не влізе torch
(ліміт розпакованого пакета — 250 МБ). Lambda лише читає готові metrics.json
кандидатів і застосовує правила промоції.
"""

from __future__ import annotations

import argparse
import json
import os
import random
import sys
import time
from pathlib import Path

import torch
from torch import nn
from torchvision.models import ResNet18_Weights, resnet18

from common import class_names, load_image, s3_client, set_threads

SEED = 42
EPOCHS = 30
FEATURE_DIM = 512


def build_backbone() -> nn.Module:
    """ResNet18 з ImageNet-вагами, без останнього шару → екстрактор фіч 512-d.

    Ваги беруться з TORCH_HOME, запеченого в образ на етапі збірки. Жодних
    завантажень з інтернету під час запуску — той самий принцип, через який
    у цьому репо список класів генерується з метаданих ваг, а не тягнеться
    з GitHub.
    """
    model = resnet18(weights=ResNet18_Weights.IMAGENET1K_V1)
    model.fc = nn.Identity()
    model.eval()
    return model


# Тут саме no_grad, а НЕ inference_mode, хоч в app/main.py використано друге.
# inference_mode дає трохи швидші тензори, але позначає їх особливим прапорцем,
# і подати такий тензор в autograd уже не можна:
#   RuntimeError: Inference tensors cannot be saved for backward
# Для інференсу це найкращий вибір, для кешованих фіч, на яких ми ЗАРАЗ будемо
# тренувати голову, — помилка.
@torch.no_grad()
def extract_features(backbone: nn.Module, images: list, log_every: int = 50) -> torch.Tensor:
    """Проганяє зображення через backbone. Найдовший крок усього тренування."""
    features = []
    started = time.perf_counter()
    for index, source in enumerate(images, 1):
        tensor = load_image(source).unsqueeze(0)
        features.append(backbone(tensor).squeeze(0))
        if index % log_every == 0:
            rate = index / (time.perf_counter() - started)
            print(f"    фічі: {index}/{len(images)} ({rate:.1f} зобр/с)", flush=True)
    return torch.stack(features)


def train_head(features: torch.Tensor, labels: torch.Tensor, lr: float, n_classes: int) -> nn.Linear:
    """Тренує лінійну голову на кешованих фічах."""
    torch.manual_seed(SEED)
    head = nn.Linear(FEATURE_DIM, n_classes)
    optimizer = torch.optim.Adam(head.parameters(), lr=lr)
    loss_fn = nn.CrossEntropyLoss()

    for epoch in range(1, EPOCHS + 1):
        optimizer.zero_grad()
        loss = loss_fn(head(features), labels)
        loss.backward()
        optimizer.step()
        if epoch % 10 == 0:
            print(f"    епоха {epoch:>2}/{EPOCHS}  loss={loss.item():.4f}", flush=True)

    return head


def bootstrap_ci(correct: list[int], iterations: int = 2000) -> tuple[float, float]:
    """95% довірчий інтервал для точності — щоб не приймати шум за покращення.

    Без numpy: 2000 ресемплів на 153 елементах — це частки секунди.
    Генератор із фіксованим сідом, тож число відтворюване.
    """
    rng = random.Random(SEED)
    n = len(correct)
    means = sorted(sum(rng.choices(correct, k=n)) / n for _ in range(iterations))
    return means[int(0.025 * iterations)], means[int(0.975 * iterations)]


@torch.inference_mode()
def evaluate(head: nn.Linear, features: torch.Tensor, labels: torch.Tensor, classes: list[str]) -> dict:
    """Точність на замороженому holdout + recall по кожному класу."""
    predictions = head(features).argmax(dim=1)
    correct = (predictions == labels).int().tolist()
    accuracy = sum(correct) / len(correct)

    # Recall по класах ловить вироджену модель «завжди відповідай bees»:
    # на збалансованому holdout вона дасть чесні ~50% загальної точності,
    # але нульовий recall на другому класі.
    per_class = {}
    for index, name in enumerate(classes):
        mask = labels == index
        total = int(mask.sum())
        per_class[name] = round(float((predictions[mask] == index).sum()) / total, 4) if total else 0.0

    low, high = bootstrap_ci(correct)
    return {
        "holdout_accuracy": round(accuracy, 4),
        "holdout_n": len(correct),
        "ci95_low": round(low, 4),
        "ci95_high": round(high, 4),
        "per_class_recall": per_class,
        "min_class_recall": round(min(per_class.values()), 4),
    }


def export_torchscript(backbone: nn.Module, head: nn.Linear, path: Path) -> str:
    """Збирає backbone + навчену голову в один TorchScript-архів.

    Формат зафіксований контрактом app/main.py, який робить torch.jit.load.
    trace + freeze — рівно те саме, що в app/export_model.py.
    """
    model = resnet18()
    model.load_state_dict({k: v for k, v in backbone.state_dict().items() if not k.startswith("fc.")}, strict=False)
    model.fc = head
    model.eval()

    example = torch.randn(1, 3, 224, 224)
    with torch.no_grad():
        traced = torch.jit.trace(model, example)
    frozen = torch.jit.freeze(traced)
    frozen.save(str(path))

    import hashlib

    return hashlib.sha256(path.read_bytes()).hexdigest()


# ─────────────────────────── джерела даних ──────────────────────────────────

def gather_local(root: Path, batches: list[str]) -> tuple[list[Path], list[int], list[str]]:
    """Накопичувальний набір із локальних тек батчів."""
    classes = class_names(root / "holdout")
    paths, labels = [], []
    for batch in batches:
        for index, name in enumerate(classes):
            for image in sorted((root / "batches" / batch / name).glob("*.jpg")):
                paths.append(image)
                labels.append(index)
    return paths, labels, classes


def gather_holdout_local(root: Path, classes: list[str]) -> tuple[list[Path], list[int]]:
    paths, labels = [], []
    for index, name in enumerate(classes):
        for image in sorted((root / "holdout" / name).glob("*.jpg")):
            paths.append(image)
            labels.append(index)
    return paths, labels


def gather_s3(s3, bucket: str, keys: list[str], classes: list[str]) -> tuple[list[bytes], list[int]]:
    """Тягне обʼєкти з S3 у памʼять. Клас — з передостаннього сегмента ключа."""
    blobs, labels = [], []
    for key in keys:
        label = key.rstrip("/").split("/")[-2]
        blobs.append(s3.get_object(Bucket=bucket, Key=key)["Body"].read())
        labels.append(classes.index(label))
    return blobs, labels


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--local", type=Path, help="тека з holdout/ і batches/ (режим репетиції)")
    parser.add_argument("--batches", default="batch-1", help="через кому, лише для --local")
    parser.add_argument("--lr", type=float, default=float(os.environ.get("LEARNING_RATE", "0.01")))
    args = parser.parse_args()

    threads = set_threads()
    torch.manual_seed(SEED)
    started = time.perf_counter()
    print(f"torch {torch.__version__}, потоків: {threads}, lr={args.lr}")

    print("→ завантажую backbone (ваги з образу, без мережі)")
    backbone = build_backbone()

    if args.local:
        root = args.local.resolve()
        batches = [b.strip() for b in args.batches.split(",") if b.strip()]
        train_sources, train_labels, classes = gather_local(root, batches)
        holdout_sources, holdout_labels = gather_holdout_local(root, classes)
        print(f"→ локально: батчі {batches} → {len(train_sources)} зображень, holdout {len(holdout_sources)}")
    else:
        bucket = os.environ["BUCKET"]
        s3 = s3_client()
        manifest = json.loads(s3.get_object(Bucket=bucket, Key=os.environ["MANIFEST_KEY"])["Body"].read())
        classes = manifest["classes"]
        train_sources, train_labels = gather_s3(s3, bucket, manifest["train_keys"], classes)
        holdout_sources, holdout_labels = gather_s3(s3, bucket, manifest["holdout_keys"], classes)
        print(f"→ з S3: {len(train_sources)} тренувальних, {len(holdout_sources)} holdout")

    if not train_sources:
        print("✗ Немає тренувальних зображень", file=sys.stderr)
        return 1

    print("→ кешую фічі тренувального набору")
    train_features = extract_features(backbone, train_sources)
    print("→ кешую фічі holdout")
    holdout_features = extract_features(backbone, holdout_sources)

    print(f"→ треную голову {FEATURE_DIM}→{len(classes)}")
    head = train_head(train_features, torch.tensor(train_labels), args.lr, len(classes))

    metrics = evaluate(head, holdout_features, torch.tensor(holdout_labels), classes)
    metrics.update(
        learning_rate=args.lr,
        train_images=len(train_sources),
        classes=classes,
        torch_version=torch.__version__,
        train_seconds=round(time.perf_counter() - started, 1),
    )

    out_dir = Path(os.environ.get("LOCAL_OUT", "/tmp/candidate"))
    out_dir.mkdir(parents=True, exist_ok=True)
    model_path = out_dir / "model.pt"
    metrics["sha256"] = export_torchscript(backbone, head, model_path)
    (out_dir / "classes.txt").write_text("\n".join(classes) + "\n", encoding="utf-8")
    (out_dir / "metrics.json").write_text(json.dumps(metrics, indent=2), encoding="utf-8")

    print("\n" + "─" * 58)
    print(f"  точність на holdout : {metrics['holdout_accuracy']:.4f} "
          f"[{metrics['ci95_low']:.3f}; {metrics['ci95_high']:.3f}], n={metrics['holdout_n']}")
    for name, value in metrics["per_class_recall"].items():
        print(f"  recall {name:<14}: {value:.4f}")
    print(f"  час                 : {metrics['train_seconds']} с")
    print("─" * 58)

    if not args.local:
        bucket = os.environ["BUCKET"]
        prefix = os.environ["OUTPUT_PREFIX"].rstrip("/")
        s3 = s3_client()
        for name in ("model.pt", "classes.txt", "metrics.json"):
            s3.put_object(Bucket=bucket, Key=f"{prefix}/{name}", Body=(out_dir / name).read_bytes())
        print(f"✓ кандидат вивантажено: s3://{bucket}/{prefix}/")

    return 0


if __name__ == "__main__":
    sys.exit(main())

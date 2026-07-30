"""FastAPI-сервіс інференсу ResNet18 (слайд 36 презентації).

Ендпоінти:
    GET  /         — сторінка з drag&drop (головна демо-поверхня)
    GET  /health   — health check для ALB та docker compose
    POST /predict  — multipart-завантаження зображення -> top-3 класи
    GET  /docs     — Swagger UI (увага: тягне JS з CDN, див. README)

Свідомі рішення, які варто пояснити студентам:

1. Модель вантажиться в lifespan ДО того, як застосунок почне слухати порт.
   Тому ALB під час завантаження бачить «connection refused» (це покриває
   health_check_grace_period_seconds), а не 200 від сервісу, який насправді
   ще не готовий відповідати.

2. torch.set_num_threads(1). Torch визначає кількість потоків за кількістю CPU
   ХОСТА, а не за квотою контейнера. На Fargate з 1 vCPU він інакше створює
   16 потоків і молотить сам себе.

3. Препроцесинг написаний руками на PIL + torch, без torchvision. Це не
   мікрооптимізація — це демонстрація того, що залежності для експорту моделі
   й для її сервінгу — це різні набори.
"""

from __future__ import annotations

import hashlib
import json
import logging
import os
import socket
import time
from contextlib import asynccontextmanager
from io import BytesIO
from pathlib import Path

import torch
from fastapi import FastAPI, File, HTTPException, UploadFile
from fastapi.responses import FileResponse, JSONResponse
from fastapi.staticfiles import StaticFiles
from PIL import Image, ImageOps, UnidentifiedImageError

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
log = logging.getLogger("model-api")

HERE = Path(__file__).resolve().parent
MODEL_PATH = Path(os.getenv("MODEL_PATH", HERE / "model" / "resnet18.pt"))
CLASSES_PATH = Path(os.getenv("CLASSES_PATH", HERE / "model" / "imagenet_classes.txt"))
STATIC_DIR = HERE / "static"

MAX_UPLOAD_BYTES = int(os.getenv("MAX_UPLOAD_BYTES", 10 * 1024 * 1024))  # 10 МБ
TOP_K = int(os.getenv("TOP_K", 3))

# Реєстр моделей у S3. Якщо REGISTRY_BUCKET не заданий (наприклад, у
# docker compose), сервіс просто працює з моделлю, вшитою в образ.
REGISTRY_BUCKET = os.getenv("REGISTRY_BUCKET", "")
MODEL_POINTER = os.getenv("MODEL_POINTER", "models/current.json")

# Нормалізація ImageNet — ті самі числа, на яких модель тренували.
MEAN = torch.tensor([0.485, 0.456, 0.406]).view(3, 1, 1)
STD = torch.tensor([0.229, 0.224, 0.225]).view(3, 1, 1)

HOSTNAME = socket.gethostname()

# Заповнюється в lifespan. Модель, класи й версія міняються ЗАВЖДИ РАЗОМ,
# одним присвоєнням — див. swap_bundle().
STATE: dict[str, object] = {
    "model": None,
    "classes": [],
    "version": "baked-in",
    "source": "baked-in",
    "sha256": None,
}


def swap_bundle(model, classes: list[str], version: str, source: str, sha256: str | None) -> None:
    """Атомарна підміна моделі разом з її мітками.

    Якби модель і список класів жили окремо, можна було б отримати нову
    модель зі старими мітками — сервіс упевнено віддавав би неправильні
    відповіді, і жоден health check цього б не помітив.
    """
    STATE.update(model=model, classes=classes, version=version, source=source, sha256=sha256)


# --------------------------------------------------------------------------
# Кеш передбачень
# --------------------------------------------------------------------------
# Той самий образ їде і в docker compose (де redis є), і на Fargate (де його
# немає). Тому redis тут СУВОРО опційний: немає REDIS_URL — беремо словник
# у памʼяті. Інакше `docker run` цього ж образу сипав би помилками зʼєднання.
class PredictionCache:
    def __init__(self) -> None:
        self.backend = "memory"
        self._redis = None
        self._local: dict[str, str] = {}

        url = os.getenv("REDIS_URL")
        if not url:
            return
        try:
            import redis

            client = redis.Redis.from_url(
                url, socket_connect_timeout=2, socket_timeout=2, decode_responses=True
            )
            client.ping()
            self._redis = client
            self.backend = "redis"
            log.info("Кеш передбачень: redis (%s)", url)
        except Exception as exc:  # noqa: BLE001 — падати через кеш не можна
            log.warning("Redis недоступний (%s) — використовую кеш у памʼяті", exc)

    def get(self, key: str):
        try:
            raw = self._redis.get(key) if self._redis else self._local.get(key)
        except Exception as exc:  # noqa: BLE001
            log.warning("Помилка читання з кешу: %s", exc)
            return None
        return json.loads(raw) if raw else None

    def set(self, key: str, value) -> None:
        raw = json.dumps(value)
        try:
            if self._redis:
                self._redis.setex(key, 3600, raw)
            else:
                if len(self._local) > 256:  # щоб не з'їсти памʼять контейнера
                    self._local.clear()
                self._local[key] = raw
        except Exception as exc:  # noqa: BLE001
            log.warning("Помилка запису в кеш: %s", exc)


CACHE = PredictionCache()


# --------------------------------------------------------------------------
# Препроцесинг: resize(256) -> center-crop(224) -> normalize
# --------------------------------------------------------------------------
def preprocess(image: Image.Image) -> torch.Tensor:
    # Фото з телефона часто «лежить на боці», а справжня орієнтація лежить
    # в EXIF. Без цього рядка модель класифікує повернуте зображення.
    image = ImageOps.exif_transpose(image)
    # PNG з альфа-каналом або чорно-біле JPEG інакше дадуть не 3 канали.
    image = image.convert("RGB")

    width, height = image.size
    scale = 256 / min(width, height)
    image = image.resize((round(width * scale), round(height * scale)), Image.BILINEAR)

    width, height = image.size
    left, top = (width - 224) // 2, (height - 224) // 2
    image = image.crop((left, top, left + 224, top + 224))

    # bytearray, а не bytes: torch.frombuffer інакше свариться на read-only буфер.
    tensor = torch.frombuffer(bytearray(image.tobytes()), dtype=torch.uint8)
    tensor = tensor.view(224, 224, 3).permute(2, 0, 1).float().div(255.0)
    return ((tensor - MEAN) / STD).unsqueeze(0)


def classify(image_bytes: bytes) -> list[dict]:
    model = STATE["model"]
    classes = STATE["classes"]

    image = Image.open(BytesIO(image_bytes))
    tensor = preprocess(image)

    # inference_mode вимикає побудову графа — швидше й менше памʼяті за no_grad.
    with torch.inference_mode():
        logits = model(tensor)
    probs = torch.softmax(logits[0], dim=0)
    # Обмежуємо k і за кількістю виходів моделі теж. Модель із реєстру може
    # мати 2 класи замість 1000, і topk(k=3) на двох елементах — це
    # RuntimeError: selected index k out of range на першому ж запиті.
    top = torch.topk(probs, k=min(TOP_K, probs.shape[-1], len(classes)))

    return [
        {"label": classes[idx], "probability": round(float(score), 4)}
        for score, idx in zip(top.values, top.indices)
    ]


# --------------------------------------------------------------------------
# Життєвий цикл застосунку
# --------------------------------------------------------------------------
def load_and_verify(model_bytes: bytes, classes: list[str], expected_sha: str | None):
    """Завантажує модель і ПЕРЕВІРЯЄ, що нею взагалі можна користуватись.

    Побитий файл чудово завантажується з S3 і падає вже на jit.load.
    Модель із неправильною кількістю виходів завантажується успішно й падає
    аж на першому передбаченні — тобто вже перед студентами. Тому перевірка
    складається з трьох частин: хеш, завантаження, пробний forward.
    """
    if expected_sha:
        actual = hashlib.sha256(model_bytes).hexdigest()
        if actual != expected_sha:
            raise ValueError(f"sha256 не збігається: очікували {expected_sha[:12]}, отримали {actual[:12]}")

    tmp = Path("/tmp") / "registry-model.pt"
    tmp.write_bytes(model_bytes)
    model = torch.jit.load(str(tmp), map_location="cpu")
    model.eval()

    with torch.inference_mode():
        output = model(torch.zeros(1, 3, 224, 224))

    if output.shape[-1] != len(classes):
        raise ValueError(f"модель має {output.shape[-1]} виходів, а міток {len(classes)}")

    return model


def try_load_from_registry():
    """Пробує взяти модель із реєстру. Будь-яка невдача — не привід падати."""
    if not REGISTRY_BUCKET:
        return None

    import boto3
    from botocore.config import Config

    # Дефолтні таймаути botocore — 60 с × 5 спроб, тобто до 5 хвилин мовчання.
    # Застосунок у цей час НЕ слухає порт (lifespan виконується до старту
    # сервера), ALB бачить connection refused і вбиває таску. Тому бюджет
    # на весь шлях сюди — близько 20 секунд.
    s3 = boto3.client(
        "s3",
        region_name=os.getenv("AWS_REGION", "eu-central-1"),
        config=Config(connect_timeout=3, read_timeout=10,
                      retries={"max_attempts": 2, "mode": "standard"}),
    )

    pointer = json.loads(s3.get_object(Bucket=REGISTRY_BUCKET, Key=MODEL_POINTER)["Body"].read())
    if not pointer.get("model_key"):
        log.info("Реєстр порожній — працюю з моделлю з образу")
        return None

    model_bytes = s3.get_object(Bucket=REGISTRY_BUCKET, Key=pointer["model_key"])["Body"].read()
    classes = s3.get_object(Bucket=REGISTRY_BUCKET, Key=pointer["classes_key"])["Body"].read()
    classes = classes.decode("utf-8").splitlines()

    model = load_and_verify(model_bytes, classes, pointer.get("sha256"))
    return model, classes, pointer["version"], pointer.get("sha256")


@asynccontextmanager
async def lifespan(app: FastAPI):
    torch.set_num_threads(1)

    if not MODEL_PATH.exists():
        raise RuntimeError(
            f"Не знайдено {MODEL_PATH}. Спочатку виконайте `make model`."
        )

    started = time.perf_counter()

    # Спершу — модель з образу. Вона завжди на місці й гарантує, що сервіс
    # підніметься навіть якщо S3 недоступний.
    baked = torch.jit.load(str(MODEL_PATH), map_location="cpu")
    baked.eval()
    swap_bundle(baked, CLASSES_PATH.read_text(encoding="utf-8").splitlines(),
                "baked-in", "baked-in", None)

    # А тепер пробуємо перекрити її моделлю з реєстру.
    try:
        loaded = try_load_from_registry()
        if loaded:
            model, classes, version, sha = loaded
            swap_bundle(model, classes, version, "s3", sha)
            log.info("Модель з реєстру: %s (%d класів)", version, len(classes))
    except Exception as exc:  # noqa: BLE001 — падати через реєстр не можна
        log.warning("Не вдалося взяти модель із реєстру (%s) — лишаюсь на вшитій", exc)

    with torch.inference_mode():
        STATE["model"](torch.zeros(1, 3, 224, 224))

    log.info(
        "Готово за %.2f с — джерело %s, версія %s, %d класів, torch %s, host %s",
        time.perf_counter() - started,
        STATE["source"], STATE["version"], len(STATE["classes"]),
        torch.__version__, HOSTNAME,
    )
    yield
    STATE["model"] = None


app = FastAPI(
    title="MLOps Тема 3 — ResNet18 у контейнері",
    description="Демо: ML-модель у Docker → ECR → ECS Fargate за ALB.",
    version="1.0.0",
    lifespan=lifespan,
)

if STATIC_DIR.exists():
    app.mount("/static", StaticFiles(directory=STATIC_DIR), name="static")


@app.get("/", include_in_schema=False)
def index():
    """Головна демо-сторінка. Самодостатня, без зовнішніх CDN."""
    page = STATIC_DIR / "index.html"
    if not page.exists():
        return JSONResponse({"message": "UI не знайдено", "docs": "/docs"})
    return FileResponse(page)


@app.get("/health")
def health():
    """Health check. ALB стукає сюди кожні 15 секунд."""
    ready = STATE["model"] is not None
    body = {
        "status": "ok" if ready else "loading",
        "model_loaded": ready,
        # Ці чотири поля — головна демонстраційна поверхня уроку про
        # автоматичне дотренування: `watch curl .../health` на проєкторі
        # показує, як версія моделі змінюється без перезбірки образу.
        "model_source": STATE["source"],
        "model_version": STATE["version"],
        "model_sha256": (STATE["sha256"] or "")[:12] or None,
        "classes_count": len(STATE["classes"]),
        "torch_version": torch.__version__,
        "cache_backend": CACHE.backend,
        "served_by": HOSTNAME,
    }
    return JSONResponse(body, status_code=200 if ready else 503)


@app.post("/predict")
async def predict(file: UploadFile = File(..., description="Зображення (JPEG/PNG)")):
    """Класифікує зображення і повертає top-3 класи ImageNet."""
    if STATE["model"] is None:
        raise HTTPException(status_code=503, detail="Модель ще не завантажена")

    # Читаємо на байт більше ліміту — так відрізняємо «рівно ліміт» від «більше».
    payload = await file.read(MAX_UPLOAD_BYTES + 1)
    if len(payload) > MAX_UPLOAD_BYTES:
        raise HTTPException(
            status_code=413,
            detail=f"Файл більший за ліміт {MAX_UPLOAD_BYTES // 1024 // 1024} МБ",
        )
    if not payload:
        raise HTTPException(status_code=400, detail="Порожній файл")

    # Версія моделі — ЧАСТИНА ключа кешу. Без неї Redis у docker compose
    # віддавав би передбачення старої моделі після оновлення: та сама
    # картинка, той самий ключ, інша модель.
    key = f"pred:{STATE['version']}:{TOP_K}:{hashlib.sha256(payload).hexdigest()}"
    started = time.perf_counter()

    cached = CACHE.get(key)
    if cached is not None:
        return {
            "predictions": cached,
            "cached": True,
            "latency_ms": round((time.perf_counter() - started) * 1000, 1),
            "model_version": STATE["version"],
            "served_by": HOSTNAME,
        }

    try:
        predictions = classify(payload)
    except UnidentifiedImageError:
        # Свідомо 400, а не 500: на проєкторі стектрейс виглядає погано.
        raise HTTPException(status_code=400, detail="Це не схоже на зображення")
    except Exception as exc:  # noqa: BLE001
        log.exception("Помилка інференсу")
        raise HTTPException(status_code=500, detail=f"Помилка інференсу: {exc}")

    CACHE.set(key, predictions)
    return {
        "predictions": predictions,
        "cached": False,
        "latency_ms": round((time.perf_counter() - started) * 1000, 1),
        "model_version": STATE["version"],
        "served_by": HOSTNAME,
    }

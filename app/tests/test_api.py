"""Тести API. Запускаються всередині образу: `make test`.

Стадія `test` у Dockerfile виконує `pytest` під час збірки — тобто зламані
тести валять збірку образу. Це найпростіша форма quality gate у CI.
"""

from pathlib import Path

import pytest
from fastapi.testclient import TestClient

from main import app

SAMPLE = Path(__file__).resolve().parent.parent / "static" / "sample.jpg"


@pytest.fixture(scope="module")
def client():
    # Контекстний менеджер обовʼязковий: без нього не відпрацює lifespan,
    # і модель не завантажиться.
    with TestClient(app) as test_client:
        yield test_client


def test_health_ok(client):
    response = client.get("/health")
    assert response.status_code == 200

    body = response.json()
    assert body["status"] == "ok"
    assert body["model_loaded"] is True
    assert body["torch_version"]


def test_predict_returns_top3(client):
    with SAMPLE.open("rb") as image:
        response = client.post("/predict", files={"file": ("sample.jpg", image, "image/jpeg")})

    assert response.status_code == 200
    body = response.json()

    predictions = body["predictions"]
    assert len(predictions) == 3
    assert all(p["label"] for p in predictions)

    probabilities = [p["probability"] for p in predictions]
    assert probabilities == sorted(probabilities, reverse=True), "top-K має бути відсортований"
    assert all(0.0 <= p <= 1.0 for p in probabilities)


def test_predict_is_cached_on_second_call(client):
    payload = SAMPLE.read_bytes()
    files = {"file": ("sample.jpg", payload, "image/jpeg")}

    first = client.post("/predict", files=files).json()
    second = client.post("/predict", files={"file": ("sample.jpg", payload, "image/jpeg")}).json()

    assert second["cached"] is True
    assert second["predictions"] == first["predictions"]


def test_non_image_returns_400(client):
    payload = "це точно не картинка".encode("utf-8")
    response = client.post("/predict", files={"file": ("note.txt", payload, "text/plain")})
    assert response.status_code == 400


def test_empty_file_returns_400(client):
    response = client.post("/predict", files={"file": ("empty.jpg", b"", "image/jpeg")})
    assert response.status_code == 400


def test_too_large_returns_413(client, monkeypatch):
    import main

    monkeypatch.setattr(main, "MAX_UPLOAD_BYTES", 10)
    response = client.post("/predict", files={"file": ("big.jpg", b"x" * 64, "image/jpeg")})
    assert response.status_code == 413

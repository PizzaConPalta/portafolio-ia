"""Pruebas sin red: LiteLLM y n8n se simulan con httpx.MockTransport y Qdrant corre en memoria."""
import json
import math
import os

os.environ.update(QDRANT_URL=":memory:", INTERNAL_TOKEN="t0k", RATE_PER_MIN="100", RATE_PER_DAY="100",
                  ALLOWED_ORIGINS="https://pizzaconpalta.github.io")

import httpx  # noqa: E402
import pytest  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from app import main  # noqa: E402

VOCAB = ["devol", "contrase", "remoto", "despach", "vacacion", "garant", "gasto", "licencia", "onboard", "ia"]


def fake_vec(text: str) -> list[float]:
    t = text.lower()
    v = [1.0 if w in t else 0.0 for w in VOCAB] + [0.05]
    n = math.sqrt(sum(x * x for x in v))
    return [x / n for x in v]


def handler(req: httpx.Request) -> httpx.Response:
    body = json.loads(req.content or b"{}")
    if req.url.path == "/v1/embeddings":
        return httpx.Response(200, json={"data": [{"index": i, "embedding": fake_vec(t)} for i, t in enumerate(body["input"])]})
    if req.url.path == "/v1/chat/completions":
        user = body["messages"][-1]["content"]
        return httpx.Response(200, headers={"x-litellm-response-cost": "0.00002",
                                            "x-litellm-model-name": "gemini/gemini-2.5-flash-lite"}, json={
            "model": "chat", "usage": {"total_tokens": 120},
            "choices": [{"message": {"content": f"Respuesta de prueba [1] ({len(user)} chars)"}}]})
    if req.url.path == "/webhook/soporte":
        assert req.headers["x-internal-token"] == "t0k"
        return httpx.Response(200, json=[{"intent": "consulta", "steps": [{"node": "trig"}]}])
    if req.url.path == "/health/liveliness":
        return httpx.Response(200, text="I'm alive!")
    return httpx.Response(404)


@pytest.fixture()
def client():
    main._hits.clear()
    main._day.update(date="", count=0)
    with TestClient(main.app) as c:
        main.app.state.http = httpx.AsyncClient(transport=httpx.MockTransport(handler))
        main.app.state.llm = main.LLM(main.app.state.http)
        yield c


def test_health(client):
    r = client.get("/health")
    assert r.status_code == 200
    assert r.json()["status"] == {"api": "ok", "litellm": "ok", "qdrant": "ok"}


def test_rag_finds_policy(client):
    r = client.post("/rag/ask", json={"question": "¿Cuántos días tengo para devolver un producto?"})
    assert r.status_code == 200, r.text
    j = r.json()
    assert j["hits"][0]["title"] == "Política de devoluciones"
    assert j["sources"][0] == "Política de devoluciones"
    assert j["llm"]["model"] == "gemini-2.5-flash-lite" and j["llm"]["cost_usd"] == 0.00002
    assert "Pregunta:" in j["prompt"]


def test_rag_no_context(client):
    r = client.post("/rag/ask", json={"question": "¿Cuál es el sueldo del gerente?", "threshold": 0.9})
    j = r.json()
    assert j["sources"] == [] and j["llm"] is None
    assert "No encontré" in j["answer"]


def test_router_chat_and_stats(client):
    r = client.post("/router/chat", json={"prompt": "Hola"})
    assert r.status_code == 200 and r.json()["model"] == "gemini-2.5-flash-lite"
    s = client.get("/router/stats").json()
    assert s["gemini-2.5-flash-lite"]["calls"] == 1


def test_workflow_proxies_n8n(client):
    r = client.post("/workflow/run", json={"email": "¿Puedo devolver mis audífonos?"})
    assert r.status_code == 200
    assert r.json()["intent"] == "consulta"


def test_internal_requires_token(client):
    assert client.post("/internal/rag", json={"question": "devolver"}).status_code == 403
    r = client.post("/internal/rag", json={"question": "devolver producto"}, headers={"x-internal-token": "t0k"})
    assert r.status_code == 200


def test_rate_limit_per_minute(client, monkeypatch):
    monkeypatch.setattr(main, "RATE_PER_MIN", 2)
    for _ in range(2):
        assert client.post("/router/chat", json={"prompt": "Hola"}).status_code == 200
    r = client.post("/router/chat", json={"prompt": "Hola"})
    assert r.status_code == 429


def test_spoofed_forwarded_for_does_not_bypass(client, monkeypatch):
    monkeypatch.setattr(main, "RATE_PER_MIN", 1)
    assert client.post("/router/chat", json={"prompt": "Hola"}, headers={"x-forwarded-for": "1.1.1.1, 9.9.9.9"}).status_code == 200
    r = client.post("/router/chat", json={"prompt": "Hola"}, headers={"x-forwarded-for": "2.2.2.2, 9.9.9.9"})
    assert r.status_code == 429


def test_cors_only_portfolio(client):
    ok = client.options("/rag/ask", headers={"Origin": "https://pizzaconpalta.github.io", "Access-Control-Request-Method": "POST"})
    bad = client.options("/rag/ask", headers={"Origin": "https://evil.example", "Access-Control-Request-Method": "POST"})
    assert ok.headers.get("access-control-allow-origin") == "https://pizzaconpalta.github.io"
    assert "access-control-allow-origin" not in bad.headers


def test_input_length_limits(client):
    assert client.post("/rag/ask", json={"question": "x" * 301}).status_code == 422


def test_sources_only_cited(client):
    r = client.post("/rag/ask", json={"question": "¿Cuántos días tengo para devolver un producto?", "k": 3, "threshold": 0.0})
    j = r.json()
    # La respuesta de prueba cita solo [1]: las demás coincidencias no se listan como fuentes.
    assert j["sources"] == [j["hits"][0]["title"]]

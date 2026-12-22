import json

from app.config import Settings
from app.services.web_push import WebPushService, _question_label


def test_push_config_endpoint_is_disabled_by_default(client):
    response = client.get("/api/push/config")
    assert response.status_code == 200
    assert response.json() == {"enabled": False, "public_key": ""}


def test_subscribe_requires_vapid_configuration(client):
    response = client.post(
        "/api/push/subscriptions",
        json={"subscription": {"endpoint": "https://push.example/sub"}},
    )
    assert response.status_code == 503


def test_question_number_is_used_when_present():
    assert _question_label("Questão 12. Qual é a resposta?", "abc123") == "12"
    assert _question_label("Enunciado sem número", "abc12345") == "abc123"


async def test_service_sends_payload_and_removes_subscription(monkeypatch):
    service = WebPushService(
        Settings(
            _env_file=None,
            webpush_vapid_public_key="public",
            webpush_vapid_private_key="private",
        )
    )
    sent = []
    monkeypatch.setattr(service, "_send_one", lambda sub, payload: sent.append(payload))
    subscription = {"endpoint": "https://push.example/sub", "keys": {}}
    await service.subscribe(subscription)
    count = await service.send_answer(
        {
            "id": "capture-1",
            "question": {"question": "Questão 7. Texto"},
            "result": {"answer": "B", "answer_text": "Pilha"},
        }
    )
    assert count == 1
    assert json.loads(sent[0]) == {
        "title": "QVA · Questão 7",
        "body": "Resposta: B — Pilha",
    }
    assert await service.unsubscribe(subscription["endpoint"])
    assert await service.send_answer({}) == 0

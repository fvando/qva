"""Entrega opcional de respostas por Web Push ao PWA subscrito."""

from __future__ import annotations

import asyncio
import json
import logging
import re

from app.config import Settings

logger = logging.getLogger(__name__)


class WebPushService:
    """Mantém subscrições em memória e envia notificações sem bloquear o loop."""

    def __init__(self, settings: Settings) -> None:
        self._settings = settings
        self._subscriptions: dict[str, dict] = {}
        self._lock = asyncio.Lock()

    @property
    def enabled(self) -> bool:
        return self._settings.webpush_enabled

    @property
    def public_key(self) -> str:
        return self._settings.webpush_vapid_public_key if self.enabled else ""

    async def subscribe(self, subscription: dict) -> None:
        endpoint = subscription.get("endpoint")
        if not isinstance(endpoint, str) or not endpoint.startswith("https://"):
            raise ValueError("subscription endpoint inválido")
        async with self._lock:
            self._subscriptions[endpoint] = subscription

    async def unsubscribe(self, endpoint: str) -> bool:
        async with self._lock:
            return self._subscriptions.pop(endpoint, None) is not None

    async def send_answer(self, response: dict) -> int:
        if not self.enabled:
            return 0
        async with self._lock:
            subscriptions = list(self._subscriptions.items())
        if not subscriptions:
            return 0

        question = response.get("question") or {}
        result = response.get("result") or {}
        label = _question_label(question.get("question", ""), response.get("id", ""))
        answer = result.get("answer", "")
        answer_text = result.get("answer_text", "")
        body = f"Resposta: {answer}"
        if answer_text:
            body += f" — {answer_text}"
        payload = json.dumps({"title": f"QVA · Questão {label}", "body": body})

        sent = 0
        stale: list[str] = []
        for endpoint, subscription in subscriptions:
            try:
                await asyncio.to_thread(self._send_one, subscription, payload)
                sent += 1
            except Exception as exc:  # push não deve falhar o pipeline
                status = getattr(getattr(exc, "response", None), "status_code", None)
                if status in (404, 410):
                    stale.append(endpoint)
                logger.warning("WEB_PUSH_FAILED", extra={"error_type": type(exc).__name__})
        if stale:
            async with self._lock:
                for endpoint in stale:
                    self._subscriptions.pop(endpoint, None)
        return sent

    def _send_one(self, subscription: dict, payload: str) -> None:
        from pywebpush import webpush

        webpush(
            subscription_info=subscription,
            data=payload,
            vapid_private_key=self._settings.webpush_vapid_private_key,
            vapid_claims={"sub": self._settings.webpush_vapid_subject},
            ttl=60,
        )


def _question_label(text: str, fallback: str) -> str:
    match = re.match(r"\s*(?:quest(?:ão|ao)?\s*)?(\d{1,4})[.)\s:—-]", text, re.IGNORECASE)
    return match.group(1) if match else (fallback[:6] or "nova")

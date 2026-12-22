"""Endpoints para registar e remover subscrições Web Push do PWA."""

from __future__ import annotations

from typing import Any

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel

from app.dependencies import get_web_push_service
from app.services.web_push import WebPushService

router = APIRouter(prefix="/api/push", tags=["push"])


class SubscriptionRequest(BaseModel):
    subscription: dict[str, Any]


class UnsubscribeRequest(BaseModel):
    endpoint: str


@router.get("/config")
async def push_config(service: WebPushService = Depends(get_web_push_service)) -> dict:
    return {"enabled": service.enabled, "public_key": service.public_key}


@router.post("/subscriptions", status_code=201)
async def subscribe(
    body: SubscriptionRequest,
    service: WebPushService = Depends(get_web_push_service),
) -> dict:
    if not service.enabled:
        raise HTTPException(status_code=503, detail="Web Push não configurado no servidor")
    try:
        await service.subscribe(body.subscription)
    except ValueError as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc
    return {"subscribed": True}


@router.delete("/subscriptions")
async def unsubscribe(
    body: UnsubscribeRequest,
    service: WebPushService = Depends(get_web_push_service),
) -> dict:
    return {"unsubscribed": await service.unsubscribe(body.endpoint)}

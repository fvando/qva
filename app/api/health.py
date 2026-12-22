"""Health checks + estado/escolha do modelo LLM."""

from __future__ import annotations

import asyncio

from fastapi import APIRouter, Depends, HTTPException, status
from pydantic import BaseModel

from app.camera.base import CameraSource
from app.config import Settings, get_settings
from app.dependencies import get_auto_capture_loop, get_camera, get_llm_client
from app.llm.base import LLMClient
from app.llm.http_client import HttpLLMClient
from app.llm.providers import PROVIDER_PRESETS, get_preset
from app.services.auto_capture import AutoCaptureLoop

router = APIRouter(tags=["health"])


@router.get("/health")
async def health(
    camera: CameraSource = Depends(get_camera),
    llm: LLMClient = Depends(get_llm_client),
    settings: Settings = Depends(get_settings),
    auto_loop: AutoCaptureLoop = Depends(get_auto_capture_loop),
) -> dict:
    camera_ok, llm_ok = await asyncio.gather(
        asyncio.to_thread(camera.is_available),
        llm.health(),
    )
    rediscovered_s = None
    if hasattr(camera, "seconds_since_rediscovery"):
        rediscovered_s = camera.seconds_since_rediscovery()
    return {
        "status": "healthy",
        "camera": camera_ok,
        "camera_rediscovered_recently": rediscovered_s is not None and rediscovered_s < 300,
        "llm": llm_ok,
        "auto_capture": auto_loop.is_running,
        "auto_capture_cooldown_s": settings.auto_capture_cooldown_s,
    }


class AutoCaptureToggle(BaseModel):
    enabled: bool


@router.post("/api/auto-capture")
async def set_auto_capture(
    body: AutoCaptureToggle,
    auto_loop: AutoCaptureLoop = Depends(get_auto_capture_loop),
) -> dict:
    """Liga/desliga a captura automática em runtime, sem reiniciar o processo."""
    if body.enabled:
        auto_loop.start()
    else:
        await auto_loop.stop()
    return {"auto_capture": auto_loop.is_running}


@router.get("/api/llm/status")
async def llm_status(
    settings: Settings = Depends(get_settings),
    llm: LLMClient = Depends(get_llm_client),
) -> dict:
    reachable = await llm.health()
    model = llm.model if isinstance(llm, HttpLLMClient) else settings.llm_model
    is_cloud = settings.llm_base_url.startswith("https://") and "localhost" not in settings.llm_base_url
    return {
        "configured_url": settings.llm_url,
        "model": model,
        "mode": settings.llm_mode,
        "supports_vision": settings.llm_supports_vision,
        "cloud": is_cloud,
        "reachable": reachable,
    }


def _allowed_models(settings: Settings) -> set[str] | None:
    raw = settings.llm_models_allowed.strip()
    if not raw:
        return None
    return {m.strip() for m in raw.split(",") if m.strip()}


@router.get("/api/llm/models")
async def llm_models(
    settings: Settings = Depends(get_settings),
    llm: LLMClient = Depends(get_llm_client),
) -> dict:
    """Modelos que a UI pode oferecer.

    Interseção dos modelos que o serviço expõe com `LLM_MODELS_ALLOWED` (se
    definido). O modelo ativo é sempre incluído.
    """
    active = llm.model if isinstance(llm, HttpLLMClient) else settings.llm_model

    allowed = _allowed_models(settings)
    if allowed is not None:
        # Allowlist explícita — não sondar o serviço (pode ter centenas).
        chosen = sorted(allowed)
    else:
        available = []
        if isinstance(llm, HttpLLMClient):
            available = await llm.list_models()
        # Muitos serviços cloud expõem centenas de modelos — não faz sentido
        # numa dropdown. Só listamos se forem poucos.
        chosen = available if 0 < len(available) <= 40 else []

    if active and active not in chosen:
        chosen = [active, *chosen]
    return {"active": active, "models": chosen}


class SelectModelBody(BaseModel):
    model: str


@router.post("/api/llm/select")
async def llm_select(
    body: SelectModelBody,
    settings: Settings = Depends(get_settings),
    llm: LLMClient = Depends(get_llm_client),
) -> dict:
    if not isinstance(llm, HttpLLMClient):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="o cliente LLM atual não suporta troca de modelo",
        )
    name = body.model.strip()
    if not name:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="modelo vazio")

    allowed = _allowed_models(settings)
    if allowed is not None and name not in allowed:
        # Ainda aceitamos se o serviço realmente o tem — a allowlist é só o
        # conjunto "sugerido" para a UI, não uma barreira de segurança.
        available = await llm.list_models()
        if name not in available:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail=f"modelo '{name}' não disponível",
            )

    llm.set_model(name)
    return {"active": name}


@router.get("/api/llm/providers")
async def llm_providers(llm: LLMClient = Depends(get_llm_client)) -> dict:
    """Presets de fornecedores que a UI pode oferecer (TASK-018)."""
    active_base_url = llm.base_url if isinstance(llm, HttpLLMClient) else ""
    return {
        "active_base_url": active_base_url,
        "presets": [p.model_dump() for p in PROVIDER_PRESETS],
    }


class SelectProviderBody(BaseModel):
    provider: str
    api_key: str = ""
    base_url: str = ""
    """Só usado quando `provider == 'custom'`."""
    model: str = ""


@router.post("/api/llm/provider")
async def llm_select_provider(
    body: SelectProviderBody,
    llm: LLMClient = Depends(get_llm_client),
) -> dict:
    """Troca fornecedor (URL + chave) em runtime, sem tocar no `.env`.

    A chave nunca é persistida nem logada — fica só em memória do processo
    (ver `HttpLLMClient.set_provider`)."""
    if not isinstance(llm, HttpLLMClient):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="o cliente LLM atual não suporta troca de fornecedor",
        )

    preset = get_preset(body.provider)
    if preset is None:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="fornecedor desconhecido")

    base_url = body.base_url.strip() if preset.id == "custom" else preset.base_url
    if not base_url:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="base_url vazio")
    if preset.requires_key and not body.api_key.strip():
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=f"fornecedor '{preset.label}' exige API key",
        )

    model = body.model.strip() or preset.default_model or None
    llm.set_provider(base_url=base_url, api_key=body.api_key.strip(), model=model)

    reachable = await llm.health()
    if not reachable:
        raise HTTPException(
            status_code=status.HTTP_502_BAD_GATEWAY,
            detail="fornecedor configurado mas inacessível",
        )

    return {"active_base_url": llm.base_url, "active_model": llm.model}

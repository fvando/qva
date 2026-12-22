"""Ponto de entrada FastAPI (TASK-001).

Monta os routers e serve a interface web estática. A lógica de negócio vive
nos serviços (`app/services/`), nunca aqui.
"""

from __future__ import annotations

from contextlib import asynccontextmanager
from pathlib import Path

from fastapi import FastAPI
from fastapi.responses import FileResponse
from fastapi.staticfiles import StaticFiles

from app import __version__
from app.api import camera, capture, health, history, metrics, push, websocket
from app.config import get_settings
from app.dependencies import get_auto_capture_loop, get_camera, get_llm_client
from app.llm.http_client import HttpLLMClient
from app.logging_config import configure_logging

_STATIC_DIR = Path(__file__).parent / "static"


async def _warm_ocr(settings) -> None:
    """Pré-carrega o motor de OCR no arranque (modo B), para a primeira captura
    não pagar o carregamento dos modelos ONNX (~5s)."""
    if settings.llm_supports_vision:
        return
    import asyncio

    from app.dependencies import get_ocr_engine

    await asyncio.to_thread(get_ocr_engine)


@asynccontextmanager
async def lifespan(app: FastAPI):
    settings = get_settings()

    await _warm_ocr(settings)

    auto_loop = get_auto_capture_loop()
    if settings.auto_capture_enabled:
        auto_loop.start()

    yield

    await auto_loop.stop()
    try:
        get_camera().close()  # liberta a webcam
    except Exception:  # noqa: BLE001
        pass
    client = get_llm_client()
    if isinstance(client, HttpLLMClient):
        await client.aclose()


def create_app() -> FastAPI:
    settings = get_settings()
    configure_logging(settings.log_level)

    app = FastAPI(
        title="Question Vision Assistant", version=__version__, lifespan=lifespan
    )

    app.include_router(health.router)
    app.include_router(camera.router)
    app.include_router(capture.router)
    app.include_router(metrics.router)
    app.include_router(history.router)
    app.include_router(websocket.router)
    app.include_router(push.router)

    # App de consulta: URL limpo /answer -> answer.html
    @app.get("/answer", include_in_schema=False)
    async def answer_page() -> FileResponse:
        return FileResponse(_STATIC_DIR / "answer.html")

    if _STATIC_DIR.is_dir():
        app.mount("/", StaticFiles(directory=_STATIC_DIR, html=True), name="static")

    return app


app = create_app()

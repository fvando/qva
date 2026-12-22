"""TASK-016 — captura automática opcional."""

import asyncio

import cv2
import numpy as np

from app.config import Settings
from app.services.auto_capture import AutoCaptureLoop
from app.services.captures import CaptureRegistry
from app.vision.change_detector import ChangeDetector
from tests.conftest import FakeCamera


class ScriptedCamera(FakeCamera):
    """Devolve uma sequência de frames, repetindo o último."""

    def __init__(self, frames: list[np.ndarray]) -> None:
        super().__init__()
        self._frames = frames
        self._i = 0

    def capture(self) -> np.ndarray:
        frame = self._frames[min(self._i, len(self._frames) - 1)]
        self._i += 1
        return frame.copy()


class RecordingPipeline:
    def __init__(self) -> None:
        self.calls: list = []

    async def process_capture(self, capture_id, *, frame=None):
        self.calls.append((capture_id, frame))


def _scene(seed: int) -> np.ndarray:
    """Cena sintética com texto real (linhas de palavras), parecida com uma
    página — passa no filtro `has_text_like_content`. Blocos de cor (como
    nas versões anteriores) marcam a posição para garantir boa distância de
    hash/histograma entre seeds diferentes; o texto por cima garante
    densidade de bordas suficiente para não ser confundido com uma mão."""
    rng = np.random.default_rng(seed)
    img = np.full((200, 300, 3), 240, dtype=np.uint8)
    for _ in range(25):
        x, y = int(rng.integers(0, 250)), int(rng.integers(0, 150))
        c = tuple(int(v) for v in rng.integers(0, 200, 3))
        cv2.rectangle(img, (x, y), (x + 40, y + 40), c, -1)
    for line in range(5):
        y = 20 + line * 35
        cv2.putText(img, "texto da questao", (5, y), cv2.FONT_HERSHEY_SIMPLEX, 0.5, (20, 20, 20), 1)
    return img


def _blank_hand() -> np.ndarray:
    """Cena lisa, sem traços — simula uma mão/objeto a tapar a câmera."""
    return np.full((200, 300, 3), 180, dtype=np.uint8)


def _settings(**over) -> Settings:
    base = dict(
        _env_file=None,
        auto_capture_enabled=True,
        change_threshold=0.25,
        stabilization_ms=400,
        auto_capture_cooldown_s=0,  # testes não esperam o cooldown por omissão
    )
    base.update(over)
    return Settings(**base)


async def test_start_can_be_toggled_regardless_of_initial_setting():
    """`auto_capture_enabled` só decide se o processo arranca o loop sozinho
    (ver `main.py`) — a UI deve conseguir ligar/desligar na mesma (TASK-020),
    por isso `start()`/`stop()` nunca olham para essa flag."""
    loop = AutoCaptureLoop(
        settings=_settings(auto_capture_enabled=False),
        camera=FakeCamera(),
        detector=ChangeDetector(),
        pipeline=RecordingPipeline(),
        registry=CaptureRegistry(),
    )
    loop.start()
    assert loop.is_running is True
    await loop.stop()
    assert loop.is_running is False


async def test_triggers_pipeline_on_stable_change():
    a, b = _scene(1), _scene(2)
    # frame inicial 'a' (referência), depois muda para 'b' e estabiliza em 'b'
    camera = ScriptedCamera([a, b, b, b, b, b, b, b, b, b])
    detector = ChangeDetector(threshold=0.25)
    detector.register(a)  # 'a' já é a referência
    pipeline = RecordingPipeline()

    loop = AutoCaptureLoop(
        settings=_settings(stabilization_ms=50),
        camera=camera,
        detector=detector,
        pipeline=pipeline,
        registry=CaptureRegistry(),
        poll_interval_s=0.01,
    )
    loop.start()
    # dá tempo ao loop de detetar + estabilizar + disparar


    for _ in range(200):
        await asyncio.sleep(0.01)
        if pipeline.calls:
            break
    await loop.stop()

    assert len(pipeline.calls) >= 1
    _, frame = pipeline.calls[0]
    assert frame is not None  # disparou com o frame estável observado


async def test_no_trigger_when_scene_static():
    a = _scene(7)
    camera = ScriptedCamera([a] * 20)
    detector = ChangeDetector(threshold=0.25)
    detector.register(a)
    pipeline = RecordingPipeline()

    loop = AutoCaptureLoop(
        settings=_settings(),
        camera=camera,
        detector=detector,
        pipeline=pipeline,
        registry=CaptureRegistry(),
        poll_interval_s=0.01,
    )
    loop.start()


    await asyncio.sleep(0.3)
    await loop.stop()

    assert pipeline.calls == []


async def test_cooldown_delays_next_trigger():
    """Depois de disparar, o loop não deve voltar a monitorar mudanças
    antes de AUTO_CAPTURE_COOLDOWN_S — evita re-disparar cedo demais."""
    a, b, c = _scene(1), _scene(2), _scene(3)
    # 'a' referência -> muda para 'b' (estabiliza) -> muda para 'c' logo a seguir
    camera = ScriptedCamera([a, b, b, b, b, c, c, c, c, c, c, c, c, c, c])
    detector = ChangeDetector(threshold=0.25)
    detector.register(a)
    pipeline = RecordingPipeline()

    loop = AutoCaptureLoop(
        settings=_settings(stabilization_ms=20, auto_capture_cooldown_s=0.3),
        camera=camera,
        detector=detector,
        pipeline=pipeline,
        registry=CaptureRegistry(),
        poll_interval_s=0.01,
    )
    loop.start()

    for _ in range(100):
        await asyncio.sleep(0.01)
        if pipeline.calls:
            break
    assert len(pipeline.calls) == 1  # disparou para 'b'

    # ainda dentro do cooldown — 'c' não deve disparar um segundo capture
    await asyncio.sleep(0.15)
    assert len(pipeline.calls) == 1

    # passado o cooldown, a mudança para 'c' já pode disparar
    for _ in range(100):
        await asyncio.sleep(0.01)
        if len(pipeline.calls) >= 2:
            break
    await loop.stop()
    assert len(pipeline.calls) >= 2


async def test_hand_movement_does_not_trigger_capture():
    """Mudança causada por uma mão/objeto passageiro (sem texto) não deve
    disparar o pipeline — mesmo que estabilize momentaneamente."""
    a, hand = _scene(1), _blank_hand()
    camera = ScriptedCamera([a, hand, hand, hand, hand, hand, hand, hand])
    detector = ChangeDetector(threshold=0.25)
    detector.register(a)
    pipeline = RecordingPipeline()

    loop = AutoCaptureLoop(
        settings=_settings(stabilization_ms=50),
        camera=camera,
        detector=detector,
        pipeline=pipeline,
        registry=CaptureRegistry(),
        poll_interval_s=0.01,
    )
    loop.start()
    await asyncio.sleep(0.3)
    await loop.stop()

    assert pipeline.calls == []


async def test_stop_is_idempotent():
    loop = AutoCaptureLoop(
        settings=_settings(),
        camera=ScriptedCamera([_scene(1)] * 5),
        detector=ChangeDetector(),
        pipeline=RecordingPipeline(),
        registry=CaptureRegistry(),
        poll_interval_s=0.01,
    )
    loop.start()
    await loop.stop()
    await loop.stop()
    assert loop.is_running is False

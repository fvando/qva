"""Auto-descoberta de câmera RTSP que mudou de IP (TASK-019).

Quando `CAMERA_TYPE=rtsp` falha repetidamente, a causa mais comum em redes
domésticas não é a câmera estar desligada — é o DHCP ter-lhe dado outro IP.
Este módulo tenta recuperar sozinho: varre a sub-rede /24 do IP conhecido à
procura de um host com a mesma porta aberta, e devolve a nova URL (mesmo
utilizador/senha/caminho) se achar um que aceite ligação RTSP.

Não garante que o host encontrado é *a mesma câmera* (não há como, sem
credenciais específicas do fabricante para verificar identidade) — por isso
quem chama isto deve sempre validar abrindo a câmera (`CameraSource.open()` +
`capture()`) antes de aceitar a troca, nunca confiar só na porta aberta.
"""

from __future__ import annotations

import ipaddress
import logging
import socket
from concurrent.futures import ThreadPoolExecutor
from urllib.parse import urlsplit, urlunsplit

logger = logging.getLogger(__name__)

_SCAN_TIMEOUT_S = 0.3
_SCAN_WORKERS = 64


def _port_open(host: str, port: int, timeout: float = _SCAN_TIMEOUT_S) -> bool:
    try:
        with socket.create_connection((host, port), timeout=timeout):
            return True
    except OSError:
        return False


def rediscover_url(current_url: str) -> str | None:
    """Tenta encontrar a câmera RTSP/HTTP noutro IP da mesma sub-rede /24.

    Devolve a nova URL (mesmas credenciais/caminho, só o host muda) ou
    `None` se não encontrar nenhum host com a porta aberta.
    """
    parts = urlsplit(current_url)
    if not parts.hostname or not parts.port:
        return None

    try:
        network = ipaddress.ip_network(f"{parts.hostname}/24", strict=False)
    except ValueError:
        return None

    candidates = [str(ip) for ip in network.hosts() if str(ip) != parts.hostname]

    with ThreadPoolExecutor(max_workers=_SCAN_WORKERS) as pool:
        results = pool.map(lambda ip: (ip, _port_open(ip, parts.port)), candidates)
        found = [ip for ip, ok in results if ok]

    if not found:
        logger.info("CAMERA_REDISCOVERY_EMPTY", extra={"model": parts.hostname})
        return None

    new_host = found[0]
    logger.info("CAMERA_REDISCOVERY_CANDIDATE", extra={"model": new_host})

    netloc = new_host
    if parts.port:
        netloc += f":{parts.port}"
    if parts.username:
        creds = parts.username
        if parts.password:
            creds += f":{parts.password}"
        netloc = f"{creds}@{netloc}"

    return urlunsplit((parts.scheme, netloc, parts.path, parts.query, parts.fragment))

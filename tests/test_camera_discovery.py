"""Auto-descoberta de câmera RTSP que mudou de IP (TASK-019)."""

from app.camera.discovery import rediscover_url


def test_rediscover_finds_host_with_open_port(monkeypatch):
    def fake_port_open(host, port, timeout=0.3):
        return host == "192.168.68.42"

    monkeypatch.setattr("app.camera.discovery._port_open", fake_port_open)

    new_url = rediscover_url("rtsp://admin:888888@192.168.68.106:10554/tcp/av0_0")
    assert new_url == "rtsp://admin:888888@192.168.68.42:10554/tcp/av0_0"


def test_rediscover_returns_none_when_nothing_found(monkeypatch):
    monkeypatch.setattr("app.camera.discovery._port_open", lambda host, port, timeout=0.3: False)
    assert rediscover_url("rtsp://admin:888888@192.168.68.106:10554/tcp/av0_0") is None


def test_rediscover_without_credentials(monkeypatch):
    def fake_port_open(host, port, timeout=0.3):
        return host == "10.0.0.5"

    monkeypatch.setattr("app.camera.discovery._port_open", fake_port_open)
    new_url = rediscover_url("rtsp://10.0.0.106:554/stream")
    assert new_url == "rtsp://10.0.0.5:554/stream"


def test_rediscover_invalid_url_returns_none():
    assert rediscover_url("") is None
    assert rediscover_url("not-a-url") is None

import urllib.error

import pytest

from app import healthcheck


def test_health_returns_ok(client):
    response = client.get("/health")
    assert response.status_code == 200
    assert response.json() == {"status": "ok"}


class _FakeResponse:
    def __init__(self, status: int) -> None:
        self.status = status

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False


@pytest.mark.parametrize(("status", "expected"), [(200, True), (503, False)])
def test_healthcheck_check_status(monkeypatch, status, expected):
    monkeypatch.setattr(
        healthcheck.urllib.request, "urlopen", lambda url, timeout: _FakeResponse(status)
    )
    assert healthcheck.check(8080) is expected


def test_healthcheck_check_connection_error(monkeypatch):
    def refuse(url, timeout):
        raise urllib.error.URLError("connection refused")

    monkeypatch.setattr(healthcheck.urllib.request, "urlopen", refuse)
    assert healthcheck.check(8080) is False


def test_healthcheck_main_uses_port_from_env(monkeypatch):
    seen = {}

    def fake_check(port):
        seen["port"] = port
        return True

    monkeypatch.setenv("PORT", "9123")
    monkeypatch.setattr(healthcheck, "check", fake_check)
    assert healthcheck.main() == 0
    assert seen["port"] == 9123


def test_healthcheck_main_unhealthy(monkeypatch):
    monkeypatch.delenv("PORT", raising=False)
    monkeypatch.setattr(healthcheck, "check", lambda port: False)
    assert healthcheck.main() == 1


def test_healthcheck_main_invalid_config(monkeypatch, capsys):
    monkeypatch.setenv("PORT", "not-a-port")
    assert healthcheck.main() == 1
    assert "invalid configuration" in capsys.readouterr().err

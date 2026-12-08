from collections.abc import Callable, Iterator, Mapping

import pytest
from fastapi.testclient import TestClient
from prometheus_client import REGISTRY

from app.config import load_settings
from app.main import create_app

ClientFactory = Callable[..., TestClient]


@pytest.fixture
def make_client() -> Iterator[ClientFactory]:
    """Build a TestClient for an app configured from the given environment mapping.

    Lifespan events run (startup/shutdown) because the client is used as a context manager.
    """
    clients: list[TestClient] = []

    def factory(env: Mapping[str, str] | None = None) -> TestClient:
        app = create_app(load_settings(dict(env or {})))
        client = TestClient(app)
        client.__enter__()
        clients.append(client)
        return client

    yield factory
    for client in clients:
        client.__exit__(None, None, None)


@pytest.fixture
def client(make_client: ClientFactory) -> TestClient:
    return make_client({"APP_VERSION": "9.9.9"})


def sample(name: str, **labels: str) -> float:
    """Current value of a metric sample (0.0 if it does not exist yet)."""
    return REGISTRY.get_sample_value(name, labels) or 0.0

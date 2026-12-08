def test_root_returns_required_shape(client):
    response = client.get("/")
    assert response.status_code == 200
    assert response.json() == {
        "message": "Hello from DevOps Task!",
        "status": "running",
        "version": "9.9.9",
    }


def test_root_uses_default_version_when_unset(make_client):
    response = make_client({}).get("/")
    assert response.json()["version"] == "0.0.0-dev"


def test_unknown_path_returns_404(client):
    assert client.get("/does-not-exist").status_code == 404


def test_api_docs_are_disabled(client):
    for path in ("/docs", "/redoc", "/openapi.json"):
        assert client.get(path).status_code == 404

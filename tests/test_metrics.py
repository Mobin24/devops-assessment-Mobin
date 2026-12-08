import json
import logging

from tests.conftest import sample


def test_metrics_endpoint_exposes_prometheus_text(client):
    client.get("/")
    response = client.get("/metrics")
    assert response.status_code == 200
    assert response.headers["content-type"].startswith("text/plain")
    body = response.text
    for name in (
        "http_requests_total",
        "http_request_errors_total",
        "http_request_duration_seconds_bucket",
        "app_info",
    ):
        assert name in body


def test_request_is_counted_with_route_template(client):
    before = sample("http_requests_total", method="GET", route="/", status="200")
    client.get("/")
    after = sample("http_requests_total", method="GET", route="/", status="200")
    assert after == before + 1


def test_unknown_paths_share_one_label(client):
    labels = {"method": "GET", "route": "unmatched", "status": "404"}
    before = sample("http_requests_total", **labels)
    client.get("/random-a")
    client.get("/random-b/123")
    assert sample("http_requests_total", **labels) == before + 2
    # The raw URL must never become a label value.
    assert 'route="/random-a"' not in client.get("/metrics").text


def test_unknown_methods_are_normalised(client):
    before = sample("http_requests_total", method="OTHER", route="/", status="405")
    client.request("PROPFIND", "/")
    assert sample("http_requests_total", method="OTHER", route="/", status="405") == before + 1


def test_4xx_is_not_an_error(client):
    before = sample("http_request_errors_total", method="GET", route="unmatched", status="404")
    client.get("/nope")
    assert (
        sample("http_request_errors_total", method="GET", route="unmatched", status="404") == before
    )


def test_latency_histogram_is_observed(client):
    before = sample("http_request_duration_seconds_count", method="GET", route="/health")
    client.get("/health")
    assert (
        sample("http_request_duration_seconds_count", method="GET", route="/health") == before + 1
    )


def test_unhandled_exception_becomes_counted_500(client):
    app = client.app

    @app.get("/boom")
    def boom():
        raise RuntimeError("kaboom")

    before = sample("http_request_errors_total", method="GET", route="/boom", status="500")
    response = client.get("/boom")
    assert response.status_code == 500
    assert response.json() == {"detail": "Internal Server Error"}
    assert (
        sample("http_request_errors_total", method="GET", route="/boom", status="500") == before + 1
    )


def test_request_log_line_is_json(client, capsys):
    client.get("/")
    lines = [line for line in capsys.readouterr().out.splitlines() if line.startswith("{")]
    records = [json.loads(line) for line in lines]
    request_logs = [r for r in records if r.get("message") == "request" and r.get("route") == "/"]
    assert request_logs, records
    record = request_logs[-1]
    assert record["level"] == "info"
    assert record["method"] == "GET"
    assert record["path"] == "/"
    assert record["status"] == 200
    assert isinstance(record["latency_ms"], float)
    assert record["timestamp"].endswith("Z")


def test_probe_requests_are_logged_at_debug(client, caplog):
    with caplog.at_level(logging.DEBUG, logger="app.request"):
        client.get("/health")
    record = [r for r in caplog.records if getattr(r, "route", None) == "/health"][-1]
    assert record.levelno == logging.DEBUG


def test_created_series_are_disabled(client):
    assert "_created" not in client.get("/metrics").text


def test_uvicorn_colour_field_is_dropped():
    import logging

    from app.logging_config import JsonFormatter

    record = logging.makeLogRecord({"msg": "hi", "color_message": "\x1b[36mhi\x1b[0m"})
    assert "color_message" not in JsonFormatter().format(record)

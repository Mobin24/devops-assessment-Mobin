"""Fault-injection test matrix F1-F13 (README: fault injection).

Injection is active only when ENVIRONMENT == "local" AND FAULT_INJECTION_ENABLED == "true",
and only for GET / with the header X-Test-Fault: 500.
"""

import json
import logging

import pytest

from tests.conftest import sample

LOCAL_ON = {"ENVIRONMENT": "local", "FAULT_INJECTION_ENABLED": "true"}
FAULT = {"X-Test-Fault": "500"}
IGNORED_MESSAGE = "FAULT_INJECTION_ENABLED is ignored outside the local environment"


def test_f1_injects_500_and_counts_error(make_client, capsys):
    client = make_client(LOCAL_ON)
    before = sample("http_request_errors_total", method="GET", route="/", status="500")
    response = client.get("/", headers=FAULT)
    assert response.status_code == 500
    assert sample("http_request_errors_total", method="GET", route="/", status="500") == before + 1
    records = [json.loads(x) for x in capsys.readouterr().out.splitlines() if x.startswith("{")]
    fault_logs = [r for r in records if r.get("fault_injected")]
    assert fault_logs and fault_logs[-1]["status"] == 500
    assert fault_logs[-1]["level"] == "error"


def test_f2_no_header_returns_200(make_client):
    assert make_client(LOCAL_ON).get("/").status_code == 200


def test_f3_other_header_value_is_ignored(make_client):
    assert make_client(LOCAL_ON).get("/", headers={"X-Test-Fault": "404"}).status_code == 200


def test_f4_flag_false_ignores_header(make_client):
    client = make_client({"ENVIRONMENT": "local", "FAULT_INJECTION_ENABLED": "false"})
    assert client.get("/", headers=FAULT).status_code == 200


def test_f5_environment_unset_is_not_local(make_client):
    client = make_client({"FAULT_INJECTION_ENABLED": "true"})
    assert client.get("/", headers=FAULT).status_code == 200


@pytest.mark.parametrize("environment", ["staging", "production"])
def test_f6_f7_non_local_ignores_flag_and_warns_once(make_client, caplog, environment):
    with caplog.at_level(logging.WARNING):
        client = make_client(
            {
                "ENVIRONMENT": environment,
                "FAULT_INJECTION_ENABLED": "true",
                "FEATURE_FLAGS_URL": "http://flags.test",
            }
        )
        assert client.get("/", headers=FAULT).status_code == 200
        assert client.get("/", headers=FAULT).status_code == 200
    warnings = [r for r in caplog.records if r.getMessage() == IGNORED_MESSAGE]
    assert len(warnings) == 1


def test_f8_environment_match_is_case_sensitive(make_client):
    client = make_client({"ENVIRONMENT": "Local", "FAULT_INJECTION_ENABLED": "true"})
    assert client.get("/", headers=FAULT).status_code == 200


@pytest.mark.parametrize("flag", ["TRUE", "True", "1", "yes"])
def test_f9_flag_requires_exact_true(make_client, flag):
    client = make_client({"ENVIRONMENT": "local", "FAULT_INJECTION_ENABLED": flag})
    assert client.get("/", headers=FAULT).status_code == 200


def test_f10_health_is_never_affected(make_client):
    assert make_client(LOCAL_ON).get("/health", headers=FAULT).status_code == 200


def test_f11_metrics_is_never_affected(make_client):
    assert make_client(LOCAL_ON).get("/metrics", headers=FAULT).status_code == 200


def test_f12_unknown_path_returns_404_not_500(make_client):
    assert make_client(LOCAL_ON).get("/unknown", headers=FAULT).status_code == 404


def test_f13_injected_fault_updates_all_metrics_with_template_label(make_client):
    client = make_client(LOCAL_ON)
    req = {"method": "GET", "route": "/", "status": "500"}
    hist = {"method": "GET", "route": "/"}
    before_req = sample("http_requests_total", **req)
    before_err = sample("http_request_errors_total", **req)
    before_hist = sample("http_request_duration_seconds_count", **hist)

    client.get("/", headers=FAULT)

    assert sample("http_requests_total", **req) == before_req + 1
    assert sample("http_request_errors_total", **req) == before_err + 1
    assert sample("http_request_duration_seconds_count", **hist) == before_hist + 1
    assert 'route="/"' in client.get("/metrics").text


def test_post_root_with_header_is_not_injected(make_client):
    # Only GET / is eligible; POST / is a normal 405.
    assert make_client(LOCAL_ON).post("/", headers=FAULT).status_code == 405

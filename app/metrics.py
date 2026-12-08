"""Prometheus metrics.

These names and labels are a contract shared with monitoring/prometheus/rules/alerts.yml
and the Grafana dashboards. Renaming them breaks alerts and panels.

Label cardinality is bounded on purpose:
- route  : the route template (for example "/health"), or "unmatched" for unknown paths,
           never the raw URL
- method : a fixed set of HTTP methods, anything else becomes "OTHER"
- status : the numeric HTTP status code
"""

from __future__ import annotations

from prometheus_client import Counter, Histogram, Info, disable_created_metrics

# The *_created series double the series count and are not used by any query here.
disable_created_metrics()

KNOWN_METHODS = frozenset({"GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"})
UNMATCHED_ROUTE = "unmatched"

HTTP_REQUESTS = Counter(
    "http_requests_total",
    "Total HTTP requests handled, by method, route template and status code.",
    ["method", "route", "status"],
)

# An error is a server-side failure (HTTP 5xx). 4xx responses are client mistakes and
# are visible in http_requests_total, but they do not page anyone.
HTTP_ERRORS = Counter(
    "http_request_errors_total",
    "Total HTTP requests that ended with a 5xx status.",
    ["method", "route", "status"],
)

HTTP_LATENCY = Histogram(
    "http_request_duration_seconds",
    "HTTP request latency in seconds, by method and route template.",
    ["method", "route"],
    buckets=(0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0, 10.0),
)

APP_INFO = Info("app", "Static application information.")


def normalise_method(method: str) -> str:
    method = method.upper()
    return method if method in KNOWN_METHODS else "OTHER"


def observe_request(method: str, route: str, status: int, duration_seconds: float) -> None:
    method = normalise_method(method)
    status_label = str(status)
    HTTP_REQUESTS.labels(method=method, route=route, status=status_label).inc()
    HTTP_LATENCY.labels(method=method, route=route).observe(duration_seconds)
    if status >= 500:
        HTTP_ERRORS.labels(method=method, route=route, status=status_label).inc()

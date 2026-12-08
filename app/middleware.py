"""Request observability middleware: timing, metrics, one JSON log line per request,
and the guarded fault injection used for the local alerting demo."""

from __future__ import annotations

import logging
import time

from fastapi.responses import JSONResponse
from starlette.middleware.base import BaseHTTPMiddleware, RequestResponseEndpoint
from starlette.requests import Request
from starlette.responses import Response

from app.config import Settings
from app.metrics import UNMATCHED_ROUTE, observe_request

logger = logging.getLogger("app.request")

FAULT_HEADER = "x-test-fault"
FAULT_HEADER_VALUE = "500"
FAULT_ROUTE = "/"

# Successful probe and scrape requests are logged at DEBUG so that health checks and the
# 15 s Prometheus scrape do not drown real traffic in Loki. They are still counted.
QUIET_ROUTES = frozenset({"/health", "/metrics"})


def resolve_route(request: Request) -> str:
    """Return the matched route template (for example "/items/{id}"), never the raw URL.

    The router stores the matched route in the ASGI scope, so this must be called after
    the request has been routed. Unknown paths share the single "unmatched" label.
    """
    route = request.scope.get("route")
    return getattr(route, "path", None) or UNMATCHED_ROUTE


class RequestObservabilityMiddleware(BaseHTTPMiddleware):
    def __init__(self, app, settings: Settings) -> None:
        super().__init__(app)
        self.settings = settings

    def _should_inject_fault(self, request: Request) -> bool:
        return (
            self.settings.fault_injection_active
            and request.method == "GET"
            and request.url.path == FAULT_ROUTE
            and request.headers.get(FAULT_HEADER) == FAULT_HEADER_VALUE
        )

    async def dispatch(self, request: Request, call_next: RequestResponseEndpoint) -> Response:
        start = time.perf_counter()
        fault_injected = False

        if self._should_inject_fault(request):
            fault_injected = True
            route = FAULT_ROUTE  # short-circuited before routing, so set the template here
            response: Response = JSONResponse({"detail": "Injected test fault"}, status_code=500)
        else:
            try:
                response = await call_next(request)
            except Exception:
                logger.exception(
                    "unhandled exception",
                    extra={
                        "method": request.method,
                        "path": request.url.path,
                        "route": resolve_route(request),
                    },
                )
                response = JSONResponse({"detail": "Internal Server Error"}, status_code=500)
            route = resolve_route(request)

        duration = time.perf_counter() - start
        status = response.status_code
        observe_request(request.method, route, status, duration)

        if status >= 500:
            level = logging.ERROR
        elif route in QUIET_ROUTES and status < 400:
            level = logging.DEBUG
        else:
            level = logging.INFO

        fields = {
            "method": request.method,
            "path": request.url.path,
            "route": route,
            "status": status,
            "latency_ms": round(duration * 1000, 2),
        }
        if fault_injected:
            fields["fault_injected"] = True
        logger.log(level, "fault injected" if fault_injected else "request", extra=fields)
        return response

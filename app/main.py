"""Application factory and process entry point.

Run in a container as ``python -m app.main``: the Python process is PID 1, so it receives
SIGTERM directly. uvicorn then stops accepting connections, lets in-flight requests finish
(up to GRACEFUL_SHUTDOWN_SECONDS), runs the lifespan shutdown below and exits with code 0.
"""

from __future__ import annotations

import logging
from collections.abc import AsyncIterator
from contextlib import asynccontextmanager

import uvicorn
from fastapi import FastAPI

from app.config import Settings, load_settings
from app.logging_config import configure_logging
from app.metrics import APP_INFO
from app.middleware import RequestObservabilityMiddleware
from app.routes import health, metrics_route, root

logger = logging.getLogger("app")

# Below Docker's default 10 s stop timeout, so the process exits before SIGKILL.
GRACEFUL_SHUTDOWN_SECONDS = 8


def create_app(settings: Settings | None = None) -> FastAPI:
    settings = settings or load_settings()
    configure_logging(settings.log_level)

    @asynccontextmanager
    async def lifespan(_: FastAPI) -> AsyncIterator[None]:
        logger.info(
            "application startup",
            extra={"version": settings.app_version, "environment": settings.environment},
        )
        if settings.fault_injection_ignored:
            logger.warning(
                "FAULT_INJECTION_ENABLED is ignored outside the local environment",
                extra={"environment": settings.environment},
            )
        elif settings.fault_injection_active:
            logger.warning("fault injection is ACTIVE (local testing only)")
        yield
        logger.info("application shutdown complete")

    app = FastAPI(
        title="devops-assessment",
        version=settings.app_version,
        lifespan=lifespan,
        # No interactive docs: a smaller public surface for a service that does not need them.
        docs_url=None,
        redoc_url=None,
        openapi_url=None,
    )
    app.state.settings = settings
    APP_INFO.info({"version": settings.app_version, "environment": settings.environment or ""})
    app.add_middleware(RequestObservabilityMiddleware, settings=settings)
    app.include_router(root.router)
    app.include_router(health.router)
    app.include_router(metrics_route.router)
    return app


def main() -> None:
    settings = load_settings()
    uvicorn.run(
        create_app(settings),
        host="0.0.0.0",  # noqa: S104 - must listen on all interfaces inside the container
        port=settings.port,
        log_config=None,  # keep the JSON logging configured in create_app
        access_log=False,  # the middleware writes one structured line per request
        timeout_graceful_shutdown=GRACEFUL_SHUTDOWN_SECONDS,
    )


if __name__ == "__main__":
    main()

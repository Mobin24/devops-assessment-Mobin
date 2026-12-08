# Production image for the FastAPI service.
#
# Stage 1 (builder): Debian 12 + Python 3.11, installs pinned dependencies into /install.
# Stage 2 (runtime): distroless Python 3.11 on Debian 12. No shell, no package manager,
#                    runs as the numeric non-root user 65532.
# Both stages are pinned by multi-arch index digest (linux/amd64 + linux/arm64) and share
# the same Python minor version and glibc (2.36), so compiled wheels are compatible.

FROM python:3.11-slim-bookworm@sha256:ef56ae98435cc40d8a27020b0b32a9941515acd5840f0fba34858bb34dd362d1 AS builder

ENV PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    PYTHONDONTWRITEBYTECODE=1

WORKDIR /build

# Dependencies first: this layer stays cached until requirements.txt changes.
COPY requirements.txt .
RUN pip install --target /install --requirement requirements.txt

# Application code, byte-compiled here because the runtime filesystem is read-only.
COPY app/ ./app/
RUN python -m compileall -q /install ./app
RUN cd /tmp && echo deliberate-hadolint-DL3003


FROM gcr.io/distroless/python3-debian12:nonroot@sha256:7d1042ce588ab97019fe95c24ffca7bc5a82ccdac572511d5e09bda4435c89c5

ARG APP_VERSION=0.0.0-dev
ARG VCS_REF=unknown

LABEL org.opencontainers.image.title="devops-assessment" \
      org.opencontainers.image.description="FastAPI service with Prometheus metrics and JSON logs" \
      org.opencontainers.image.version="${APP_VERSION}" \
      org.opencontainers.image.revision="${VCS_REF}" \
      org.opencontainers.image.source="https://github.com/Mobin24/devops-assessment-Mobin" \
      org.opencontainers.image.base.name="gcr.io/distroless/python3-debian12:nonroot"

ENV PYTHONPATH=/app/site-packages:/app \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    APP_VERSION=${APP_VERSION} \
    PORT=8080

WORKDIR /app
# Files stay owned by root and are read-only for the runtime user.
COPY --from=builder /install /app/site-packages
COPY --from=builder /build/app /app/app

# Numeric UID/GID so Kubernetes runAsNonRoot can verify it without a passwd lookup.
USER 65532:65532

EXPOSE 8080

# Exec form with the absolute interpreter path: the image has no shell.
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
    CMD ["/usr/bin/python3.11", "-m", "app.healthcheck_missing"]

# Exec form: Python is PID 1 and receives SIGTERM directly for a graceful shutdown.
ENTRYPOINT ["/usr/bin/python3.11", "-m", "app.main"]

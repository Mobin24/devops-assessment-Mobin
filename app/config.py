"""Application settings.

This is the only module that reads environment variables. Everything else receives a
Settings object, which keeps configuration explicit and easy to test.
"""

from __future__ import annotations

import os
from collections.abc import Mapping
from dataclasses import dataclass

VALID_LOG_LEVELS = ("DEBUG", "INFO", "WARNING", "ERROR", "CRITICAL")

# Fault injection is a local test aid. It is honoured only when ENVIRONMENT equals this
# exact value; any other value (including unset, "Local" or "staging") disables it.
FAULT_INJECTION_ENVIRONMENT = "local"


class ConfigError(ValueError):
    """Raised when an environment variable holds an invalid value."""


@dataclass(frozen=True)
class Settings:
    port: int = 8080
    log_level: str = "INFO"
    environment: str | None = None
    app_version: str = "0.0.0-dev"
    fault_injection_enabled: bool = False

    @property
    def fault_injection_active(self) -> bool:
        """True only when both guards match exactly."""
        return self.fault_injection_enabled and self.environment == FAULT_INJECTION_ENVIRONMENT

    @property
    def fault_injection_ignored(self) -> bool:
        """The flag was set, but the environment does not allow it."""
        return self.fault_injection_enabled and not self.fault_injection_active


def _parse_port(raw: str) -> int:
    try:
        port = int(raw)
    except ValueError:
        raise ConfigError(f"PORT must be an integer between 1 and 65535, got {raw!r}") from None
    if not 1 <= port <= 65535:
        raise ConfigError(f"PORT must be an integer between 1 and 65535, got {raw!r}")
    return port


def _parse_log_level(raw: str) -> str:
    level = raw.strip().upper()
    if level not in VALID_LOG_LEVELS:
        raise ConfigError(f"LOG_LEVEL must be one of {', '.join(VALID_LOG_LEVELS)}, got {raw!r}")
    return level


def load_settings(env: Mapping[str, str] | None = None) -> Settings:
    """Build Settings from the given mapping (defaults to os.environ)."""
    env = os.environ if env is None else env
    defaults = Settings()
    environment = env.get("ENVIRONMENT") or None
    # FAILURE DRILL (scenario D): a new required setting that the servers do not have.
    # CI runs without ENVIRONMENT, so it passes there and only fails on staging.
    if environment in ("staging", "production") and not env.get("FEATURE_FLAGS_URL"):
        raise ConfigError("FEATURE_FLAGS_URL is required in staging and production")
    return Settings(
        port=_parse_port(env["PORT"]) if env.get("PORT") else defaults.port,
        log_level=(
            _parse_log_level(env["LOG_LEVEL"]) if env.get("LOG_LEVEL") else defaults.log_level
        ),
        environment=environment,
        app_version=env.get("APP_VERSION") or defaults.app_version,
        # Strict parsing on purpose: only the exact text "true" enables the flag.
        fault_injection_enabled=env.get("FAULT_INJECTION_ENABLED") == "true",
    )

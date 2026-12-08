"""Structured JSON logging to stdout.

One JSON object per line. Extra fields passed through ``logger.info(..., extra={...})``
(for example method, path, route, status, latency_ms) are added as top-level keys, so
Grafana Alloy and Loki can parse them with ``| json``.
"""

from __future__ import annotations

import json
import logging
import sys
from datetime import UTC, datetime

# Attributes present on every LogRecord; anything else came from ``extra=``.
# uvicorn's "color_message" (the same text with ANSI colour codes) is dropped as noise.
_RESERVED = set(logging.makeLogRecord({}).__dict__) | {
    "message",
    "asctime",
    "taskName",
    "color_message",
}


class JsonFormatter(logging.Formatter):
    def format(self, record: logging.LogRecord) -> str:
        payload: dict[str, object] = {
            "timestamp": datetime.fromtimestamp(record.created, UTC)
            .isoformat(timespec="milliseconds")
            .replace("+00:00", "Z"),
            "level": record.levelname.lower(),
            "logger": record.name,
            "message": record.getMessage(),
        }
        for key, value in record.__dict__.items():
            if key not in _RESERVED and not key.startswith("_"):
                payload[key] = value
        if record.exc_info:
            payload["exception"] = self.formatException(record.exc_info)
        return json.dumps(payload, default=str)


class StdoutHandler(logging.StreamHandler):
    """StreamHandler that always writes to the current sys.stdout.

    Resolving the stream at emit time keeps logging correct when stdout is replaced after
    configuration (for example by test output capture).
    """

    def __init__(self) -> None:
        super().__init__(sys.stdout)

    @property
    def stream(self):  # type: ignore[override]
        return sys.stdout

    @stream.setter
    def stream(self, _value) -> None:
        pass


def configure_logging(level: str) -> None:
    """Install the JSON handler on the root logger.

    Only handlers installed by this function are replaced, so calling it twice (or under
    pytest, which adds its own capture handler) does not duplicate or drop output.
    """
    root = logging.getLogger()
    for handler in list(root.handlers):
        if getattr(handler, "_app_json", False):
            root.removeHandler(handler)

    handler = StdoutHandler()
    handler.setFormatter(JsonFormatter())
    handler._app_json = True  # type: ignore[attr-defined]
    root.addHandler(handler)
    root.setLevel(level)

    # uvicorn's own loggers propagate to root, so their lines are JSON too.
    for name in ("uvicorn", "uvicorn.error"):
        logging.getLogger(name).handlers.clear()
        logging.getLogger(name).propagate = True

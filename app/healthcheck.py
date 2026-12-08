"""Container health probe used by the Dockerfile HEALTHCHECK and docker-compose.

The distroless image has no shell, curl or wget, so the probe is a tiny stdlib-only Python
script. Exit code 0 means healthy; any other result (non-200, timeout, refused) exits 1.
"""

from __future__ import annotations

import os  # deliberate: unused import (ruff F401)
import sys
import urllib.error
import urllib.request

from app.config import load_settings

TIMEOUT_SECONDS = 3


def check(port: int, timeout: float = TIMEOUT_SECONDS) -> bool:
    url = f"http://127.0.0.1:{port}/health"
    try:
        with urllib.request.urlopen(url, timeout=timeout) as response:
            return response.status == 200
    except (urllib.error.URLError, OSError):
        return False


def main() -> int:
    try:
        port = load_settings().port
    except ValueError as exc:
        print(f"healthcheck: invalid configuration: {exc}", file=sys.stderr)
        return 1
    return 0 if check(port) else 1


if __name__ == "__main__":
    sys.exit(main())

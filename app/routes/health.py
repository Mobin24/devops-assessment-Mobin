from fastapi import APIRouter

router = APIRouter()


@router.get("/health")
def health() -> dict[str, str]:
    """Liveness and readiness check.

    The service has no external dependencies, so if the process can answer HTTP it is
    both alive and ready. A service with a database would check it here for readiness.
    """
    return {"status": "ok"}

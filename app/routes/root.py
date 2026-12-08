from fastapi import APIRouter, Request

router = APIRouter()

MESSAGE = "Hello from DevOps Task!"


@router.get("/")
def root(request: Request) -> dict[str, str]:
    return {
        "message": MESSAGE,
        "status": "running",
        "version": request.app.state.settings.app_version,
    }

import logging
from contextlib import ExitStack
from typing import Annotated

from azure.core.exceptions import (
    ClientAuthenticationError,
    HttpResponseError,
    ServiceRequestError,
)
from fastapi import APIRouter, HTTPException, Request
from fastapi import Depends
from azure.storage.blob import BlobServiceClient
from app.auth import (
    AuthenticatedUser,
    CurrentUser,
    get_authenticated_user,
    get_current_user,
)
from app.credentials import create_storage_credential

from app.storage import list_blob_page

logger = logging.getLogger("uvicorn.error")

router = APIRouter(prefix="/api", tags=["API"], dependencies=[Depends(get_current_user)],)

@router.get("/me")
def me(
    user: CurrentUser = Depends(get_current_user),
) -> CurrentUser:
    return user

@router.get("/hello")
def hello() -> dict[str, str]:
    return {"message": "Hello from Python"}


@router.get("/blobs")
def get_blobs(
    request: Request,
    authenticated: Annotated[AuthenticatedUser, Depends(get_authenticated_user)],
    continuation_token: str | None = None,
) -> dict[str, object]:
    mode = request.app.state.storage_auth_mode
    try:
        with ExitStack() as stack:
            if mode == "obo":
                credential = create_storage_credential(
                    mode=mode,
                    user_assertion=authenticated.access_token,
                )
                stack.callback(credential.close)
                client = stack.enter_context(
                    BlobServiceClient(
                        account_url=request.app.state.account_url,
                        credential=credential,
                    )
                )
            else:
                client = request.app.state.blob_client

            return list_blob_page(
                client=client,
                container_name=request.app.state.container_name,
                continuation_token=continuation_token,
            )
    except ClientAuthenticationError as error:
        logger.error("Storage credential authentication failed: mode=%s", mode)
        raise HTTPException(
            status_code=502,
            detail=(
                "OBO token acquisition failed. Check delegated consent, "
                "sign-in requirements, and the backend client credential."
                if mode == "obo"
                else "Backend could not authenticate to Storage."
            ),
        ) from error
    except HttpResponseError as error:
        logger.error(
            "Storage rejected request: status=%s code=%s",
            error.status_code,
            getattr(error, "error_code", None),
        )
        raise HTTPException(
            status_code=403 if mode == "obo" and error.status_code == 403 else 502,
            detail=(
                "Storage denied the delegated user's request."
                if mode == "obo" and error.status_code == 403
                else "Storage rejected the backend request."
            ),
        ) from error
    except ServiceRequestError as error:
        logger.error("Backend could not connect to Storage")
        raise HTTPException(
            status_code=503,
            detail="Storage is currently unreachable.",
        ) from error
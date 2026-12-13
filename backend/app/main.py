import logging
import os
from contextlib import ExitStack, asynccontextmanager

from azure.storage.blob import BlobServiceClient
from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware

from app.credentials import create_storage_credential, get_storage_auth_mode
from app.routes import router

from app.auth import TokenValidator

logger = logging.getLogger("uvicorn.error")

from pathlib import Path
from dotenv import load_dotenv

env_path = Path(__file__).parent / ".env"
load_dotenv(dotenv_path=env_path)


@asynccontextmanager
async def lifespan(app: FastAPI):
    account_name = os.environ["AZURE_STORAGE_ACCOUNT_NAME"]
    container_name = os.environ["AZURE_STORAGE_CONTAINER"]

    if not account_name or not container_name:
        raise ValueError("Storage account and container must be configured.")

    mode = get_storage_auth_mode()
    app.state.storage_auth_mode = mode
    app.state.account_url = f"https://{account_name}.blob.core.windows.net"
    app.state.container_name = container_name

    with ExitStack() as stack:
        if mode != "obo":
            credential = create_storage_credential(mode=mode)
            stack.callback(credential.close)
            app.state.blob_client = stack.enter_context(
                BlobServiceClient(
                    account_url=app.state.account_url,
                    credential=credential,
                )
            )

        logger.info("API starting: storage authentication mode=%s", mode)
        try:
            yield
        finally:
            logger.info("API stopping")


app = FastAPI(lifespan=lifespan)
app.state.token_validator = TokenValidator()

app.add_middleware(
    CORSMiddleware,
    allow_origins=[
        "http://localhost:5173",
        "http://127.0.0.1:5173",
    ],
    allow_methods=["GET", "POST"],
    allow_headers=["*"],
)

app.include_router(router)


if __name__ == "__main__":
    import uvicorn

    uvicorn.run(
        "app.main:app",
        host="127.0.0.1",
        port=8000,
        reload=True,
    )
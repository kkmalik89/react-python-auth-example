import os

from azure.identity import (
    AzureCliCredential,
    ManagedIdentityCredential,
    OnBehalfOfCredential,
)

from pathlib import Path
from dotenv import load_dotenv

env_path = Path(__file__).parent / ".env"
load_dotenv(dotenv_path=env_path)


def get_storage_auth_mode() -> str:
    mode = os.environ["AZURE_AUTH_MODE"]

    if mode not in ("local", "managed_identity", "obo"):
        raise ValueError(
            "AZURE_AUTH_MODE must be 'local', 'managed_identity', or 'obo'."
        )

    if mode == "obo" and not os.environ.get("ENTRA_CLIENT_SECRET", "").strip():
        raise ValueError("ENTRA_CLIENT_SECRET must be configured for OBO.")

    return mode


def create_storage_credential(
    *,
    mode: str | None = None,
    user_assertion: str | None = None,
) -> AzureCliCredential | ManagedIdentityCredential | OnBehalfOfCredential:
    if mode is None:
        mode = get_storage_auth_mode()

    if mode == "local":
        return AzureCliCredential()

    if mode == "managed_identity":
        client_id = os.getenv("AZURE_MANAGED_IDENTITY_CLIENT_ID")

        if client_id:
            return ManagedIdentityCredential(client_id=client_id)

        return ManagedIdentityCredential()

    if mode == "obo":
        if not user_assertion:
            raise ValueError("A validated user access token is required for OBO.")

        return OnBehalfOfCredential(
            tenant_id=os.environ["ENTRA_TENANT_ID"],
            client_id=os.environ["ENTRA_API_CLIENT_ID"],
            client_secret=os.environ["ENTRA_CLIENT_SECRET"],
            user_assertion=user_assertion,
        )

    raise ValueError(
        "AZURE_AUTH_MODE must be 'local', 'managed_identity', or 'obo'."
    )
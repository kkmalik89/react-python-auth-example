import logging
import os
from dataclasses import dataclass, field
from typing import Annotated
from uuid import UUID

import jwt
from fastapi import Depends, HTTPException, Request
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from jwt.exceptions import (
    InvalidTokenError,
    PyJWKClientConnectionError,
    PyJWKClientError,
)
from pydantic import BaseModel

logger = logging.getLogger("uvicorn.error")
bearer = HTTPBearer(auto_error=False)


class CurrentUser(BaseModel):
    object_id: str
    tenant_id: str


@dataclass(frozen=True)
class AuthenticatedUser:
    user: CurrentUser
    access_token: str = field(repr=False)


class TokenValidator:
    def __init__(self) -> None:
        self.tenant_id = str(UUID(os.environ["ENTRA_TENANT_ID"]))
        self.api_client_id = str(UUID(os.environ["ENTRA_API_CLIENT_ID"]))
        self.frontend_client_id = str(
            UUID(os.environ["ENTRA_FRONTEND_CLIENT_ID"])
        )
        self.required_scope = os.environ["ENTRA_REQUIRED_SCOPE"].strip()

        if not self.required_scope:
            raise ValueError("ENTRA_REQUIRED_SCOPE cannot be empty.")

        self.issuer = (
            f"https://login.microsoftonline.com/{self.tenant_id}/v2.0"
        )
        self.keys = jwt.PyJWKClient(
            f"https://login.microsoftonline.com/"
            f"{self.tenant_id}/discovery/v2.0/keys",
            timeout=10,
        )

    def validate(self, token: str) -> CurrentUser:
        try:
            signing_key = self.keys.get_signing_key_from_jwt(token)

            claims = jwt.decode(
                token,
                signing_key.key,
                algorithms=["RS256"],
                audience=self.api_client_id,
                issuer=self.issuer,
                options={
                    "require": [
                        "exp", "iat", "nbf", "iss", "aud",
                        "tid", "oid", "ver",
                    ],
                },
            )

            if claims["ver"] != "2.0":
                raise InvalidTokenError("Expected a v2 access token.")

            if claims["tid"] != self.tenant_id:
                raise InvalidTokenError("Unexpected tenant.")

            object_id = str(UUID(claims["oid"]))

        except PyJWKClientConnectionError as error:
            logger.error("Could not retrieve Entra signing keys")
            raise HTTPException(
                status_code=503,
                detail="Authentication service is unavailable.",
            ) from error

        except (
            InvalidTokenError,
            PyJWKClientError,
            ValueError,
            TypeError,
            AttributeError,
        ) as error:
            logger.warning("Bearer token validation failed")
            raise HTTPException(
                status_code=401,
                detail="Invalid or expired access token.",
                headers={"WWW-Authenticate": "Bearer"},
            ) from error

        scopes = claims.get("scp")

        if (
            not isinstance(scopes, str)
            or self.required_scope not in scopes.split()
        ):
            logger.warning("Required delegated scope is missing")
            raise HTTPException(
                status_code=403,
                detail="Required API permission is missing.",
            )

        if claims.get("azp") != self.frontend_client_id:
            logger.warning("Calling application is not permitted")
            raise HTTPException(
                status_code=403,
                detail="Calling application is not permitted.",
            )

        return CurrentUser(
            object_id=object_id,
            tenant_id=self.tenant_id,
        )


def get_authenticated_user(
    request: Request,
    credentials: Annotated[
        HTTPAuthorizationCredentials | None,
        Depends(bearer),
    ],
) -> AuthenticatedUser:
    if credentials is None:
        raise HTTPException(
            status_code=401,
            detail="Bearer token is required.",
            headers={"WWW-Authenticate": "Bearer"},
        )

    validator: TokenValidator = request.app.state.token_validator
    user = validator.validate(credentials.credentials)
    return AuthenticatedUser(
        user=user,
        access_token=credentials.credentials,
    )


def get_current_user(
    authenticated: Annotated[AuthenticatedUser, Depends(get_authenticated_user)],
) -> CurrentUser:
    return authenticated.user
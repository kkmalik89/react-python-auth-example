import asyncio
import json
import os
from threading import Barrier
import unittest
from unittest.mock import MagicMock, Mock, patch

from azure.core.exceptions import ClientAuthenticationError, HttpResponseError
from fastapi import FastAPI, HTTPException

from app.auth import CurrentUser
from app.credentials import create_storage_credential, get_storage_auth_mode
from app.routes import router


ENV = {
    "AZURE_AUTH_MODE": "local",
    "AZURE_STORAGE_ACCOUNT_NAME": "teststorage",
    "AZURE_STORAGE_CONTAINER": "documents",
    "ENTRA_TENANT_ID": "11111111-1111-1111-1111-111111111111",
    "ENTRA_API_CLIENT_ID": "22222222-2222-2222-2222-222222222222",
    "ENTRA_FRONTEND_CLIENT_ID": "33333333-3333-3333-3333-333333333333",
    "ENTRA_REQUIRED_SCOPE": "my-api-scope",
    "ENTRA_CLIENT_SECRET": "fake-test-secret",
}


class CredentialSelectionTests(unittest.TestCase):
    def setUp(self):
        environment = patch.dict(os.environ, ENV, clear=True)
        environment.start()
        self.addCleanup(environment.stop)

    def test_selects_existing_credentials_without_obo(self):
        with (
            patch("app.credentials.AzureCliCredential") as cli,
            patch("app.credentials.ManagedIdentityCredential") as managed,
            patch("app.credentials.OnBehalfOfCredential") as obo,
        ):
            self.assertIs(create_storage_credential(), cli.return_value)
            os.environ["AZURE_AUTH_MODE"] = "managed_identity"
            self.assertIs(create_storage_credential(), managed.return_value)
            managed.assert_called_once_with()
            os.environ["AZURE_MANAGED_IDENTITY_CLIENT_ID"] = "user-assigned-client"
            create_storage_credential()
            managed.assert_called_with(client_id="user-assigned-client")
            obo.assert_not_called()

    def test_obo_uses_backend_registration_and_user_assertion(self):
        os.environ["AZURE_AUTH_MODE"] = "obo"
        with patch("app.credentials.OnBehalfOfCredential") as obo:
            self.assertIs(
                create_storage_credential(user_assertion="fake-user-token"),
                obo.return_value,
            )
            obo.assert_called_once_with(
                tenant_id=ENV["ENTRA_TENANT_ID"],
                client_id=ENV["ENTRA_API_CLIENT_ID"],
                client_secret=ENV["ENTRA_CLIENT_SECRET"],
                user_assertion="fake-user-token",
            )

    def test_rejects_invalid_mode_and_missing_obo_configuration(self):
        for mode, secret, message in (
            ("unknown", "fake", "AZURE_AUTH_MODE"),
            ("obo", "", "ENTRA_CLIENT_SECRET"),
            ("obo", "   ", "ENTRA_CLIENT_SECRET"),
        ):
            with self.subTest(mode=mode, secret=secret):
                os.environ["AZURE_AUTH_MODE"] = mode
                os.environ["ENTRA_CLIENT_SECRET"] = secret
                with self.assertRaisesRegex(ValueError, message):
                    get_storage_auth_mode()
        os.environ["ENTRA_CLIENT_SECRET"] = "fake-test-secret"
        with self.assertRaisesRegex(ValueError, "validated user access token"):
            create_storage_credential()


class StorageRequestTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        environment = patch.dict(os.environ, ENV, clear=True)
        environment.start()
        self.addCleanup(environment.stop)
        self.app = FastAPI()
        self.app.include_router(router)
        self.user = CurrentUser(
            object_id="44444444-4444-4444-4444-444444444444",
            tenant_id=ENV["ENTRA_TENANT_ID"],
        )
        self.validator = Mock()
        self.validator.validate.return_value = self.user
        self.app.state.token_validator = self.validator
        self.app.state.storage_auth_mode = "obo"
        self.app.state.account_url = "https://teststorage.blob.core.windows.net"
        self.app.state.container_name = "documents"

    async def request(self, path="/api/blobs", token="fake-user-token", query=b""):
        messages = []

        async def receive():
            return {"type": "http.request", "body": b"", "more_body": False}

        async def send(message):
            messages.append(message)

        await self.app(
            {
                "type": "http",
                "asgi": {"version": "3.0"},
                "http_version": "1.1",
                "method": "GET",
                "scheme": "http",
                "path": path,
                "raw_path": path.encode(),
                "query_string": query,
                "root_path": "",
                "headers": (
                    [(b"authorization", f"Bearer {token}".encode())]
                    if token is not None
                    else []
                ),
                "server": ("testserver", 80),
                "client": ("127.0.0.1", 1234),
            },
            receive,
            send,
        )
        status = next(m["status"] for m in messages if m["type"] == "http.response.start")
        body = b"".join(m.get("body", b"") for m in messages if m["type"] == "http.response.body")
        return status, json.loads(body)

    async def test_shared_modes_reuse_client_and_preserve_pagination(self):
        for mode in ("local", "managed_identity"):
            with self.subTest(mode=mode):
                self.app.state.storage_auth_mode = mode
                shared = Mock()
                self.app.state.blob_client = shared
                with (
                    patch("app.routes.create_storage_credential") as create,
                    patch("app.routes.list_blob_page", return_value={"names": ["one"], "next_token": None}) as listing,
                ):
                    status, body = await self.request(query=b"continuation_token=next-page")
                    self.assertEqual(status, 200)
                    self.assertEqual(body["names"], ["one"])
                    listing.assert_called_once_with(
                        client=shared,
                        container_name="documents",
                        continuation_token="next-page",
                    )
                    create.assert_not_called()
                    shared.close.assert_not_called()

    async def test_obo_isolates_users_validates_once_and_closes_resources(self):
        credentials = [Mock(), Mock()]
        clients = [MagicMock(), MagicMock()]
        for client in clients:
            client.__enter__.return_value = client
        with (
            patch("app.routes.create_storage_credential", side_effect=credentials) as create,
            patch("app.routes.BlobServiceClient", side_effect=clients),
            patch("app.routes.list_blob_page", return_value={"names": [], "next_token": None}) as listing,
        ):
            for index, token in enumerate(("fake-user-one", "fake-user-two")):
                status, _ = await self.request(token=token)
                self.assertEqual(status, 200)
                self.assertEqual(self.validator.validate.call_count, index + 1)
                create.assert_called_with(mode="obo", user_assertion=token)
                self.assertIs(listing.call_args.kwargs["client"], clients[index])
                credentials[index].close.assert_called_once_with()
                clients[index].__exit__.assert_called_once()

    async def test_missing_and_invalid_tokens_never_create_storage_credentials(self):
        with patch("app.routes.create_storage_credential") as create:
            status, _ = await self.request(token=None)
            self.assertEqual(status, 401)
            self.validator.validate.assert_not_called()
            self.validator.validate.side_effect = HTTPException(status_code=401, detail="Invalid token")
            status, _ = await self.request(token="invalid")
            self.assertEqual(status, 401)
            create.assert_not_called()

    async def test_concurrent_obo_requests_keep_assertions_isolated(self):
        barrier = Barrier(2)
        credentials = []

        def create_credential(*, mode, user_assertion):
            self.assertEqual(mode, "obo")
            credential = Mock()
            credential.assertion = user_assertion
            credentials.append(credential)
            return credential

        def create_client(*, account_url, credential):
            client = MagicMock()
            client.__enter__.return_value = client
            client.assertion = credential.assertion
            return client

        def list_page(*, client, container_name, continuation_token):
            barrier.wait(timeout=10)
            return {"names": [client.assertion], "next_token": None}

        with (
            patch("app.routes.create_storage_credential", side_effect=create_credential),
            patch("app.routes.BlobServiceClient", side_effect=create_client),
            patch("app.routes.list_blob_page", side_effect=list_page),
        ):
            first, second = await asyncio.gather(
                self.request(token="fake-user-one"),
                self.request(token="fake-user-two"),
            )
        self.assertEqual(first, (200, {"names": ["fake-user-one"], "next_token": None}))
        self.assertEqual(second, (200, {"names": ["fake-user-two"], "next_token": None}))
        for credential in credentials:
            credential.close.assert_called_once_with()

    async def test_me_does_not_expose_assertion_or_acquire_storage_token(self):
        with patch("app.routes.create_storage_credential") as create:
            status, body = await self.request(path="/api/me")
            self.assertEqual(status, 200)
            self.assertEqual(body, self.user.model_dump())
            self.validator.validate.assert_called_once_with("fake-user-token")
            create.assert_not_called()

    async def test_obo_failure_closes_resources_and_never_falls_back(self):
        credential = Mock()
        client = MagicMock()
        client.__enter__.return_value = client
        with (
            patch("app.routes.create_storage_credential", return_value=credential) as create,
            patch("app.routes.BlobServiceClient", return_value=client),
            patch("app.routes.list_blob_page", side_effect=ClientAuthenticationError(message="fake exchange failure")),
        ):
            status, body = await self.request()
            self.assertEqual(status, 502)
            self.assertIn("OBO token acquisition failed", body["detail"])
            create.assert_called_once_with(mode="obo", user_assertion="fake-user-token")
            credential.close.assert_called_once_with()
            client.__exit__.assert_called_once()

    async def test_storage_forbidden_maps_to_user_denial_only_in_obo(self):
        error = HttpResponseError(message="fake storage denial")
        error.status_code = 403
        for mode, expected in (("obo", 403), ("local", 502), ("managed_identity", 502)):
            with self.subTest(mode=mode):
                self.app.state.storage_auth_mode = mode
                self.app.state.blob_client = Mock()
                with (
                    patch("app.routes.create_storage_credential"),
                    patch("app.routes.BlobServiceClient"),
                    patch("app.routes.list_blob_page", side_effect=error),
                ):
                    status, _ = await self.request()
                    self.assertEqual(status, expected)

    async def test_lifespan_only_creates_shared_client_for_existing_modes(self):
        from app.main import lifespan

        for mode in ("local", "managed_identity", "obo"):
            with self.subTest(mode=mode):
                os.environ["AZURE_AUTH_MODE"] = mode
                app = FastAPI()
                credential = Mock()
                client = MagicMock()
                client.__enter__.return_value = client
                with (
                    patch("app.main.create_storage_credential", return_value=credential) as create,
                    patch("app.main.BlobServiceClient", return_value=client) as storage,
                ):
                    async with lifespan(app):
                        self.assertEqual(app.state.storage_auth_mode, mode)
                        if mode == "obo":
                            self.assertFalse(hasattr(app.state, "blob_client"))
                            create.assert_not_called()
                            storage.assert_not_called()
                        else:
                            self.assertIs(app.state.blob_client, client)
                            create.assert_called_once_with(mode=mode)
                    if mode == "obo":
                        credential.close.assert_not_called()
                    else:
                        client.__exit__.assert_called_once()
                        credential.close.assert_called_once_with()


if __name__ == "__main__":
    unittest.main()

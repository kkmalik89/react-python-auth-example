# Authentication code walkthrough

This guide follows the authentication path from React sign-in to FastAPI
validation and outbound Storage access. Code excerpts are selected from the
current implementation; omitted surrounding code is explained in prose.
For project features, registration setup, environment values, and run commands,
see the [README](./README.md).

## 1. Three identities and two access tokens

There are two app registrations: the **frontend SPA** and the **backend API**.
Azure Storage is a separate downstream resource.

| Item | Purpose | Where used |
| --- | --- | --- |
| Frontend client ID | Identifies the public browser application | MSAL configuration; incoming token's `azp` |
| Backend client ID | Identifies the protected API and OBO confidential client | Incoming token's `aud`; OBO client authentication |
| ID token | Supplies frontend sign-in/profile information | MSAL account/profile; not an API bearer token |
| API access token | Authorizes calls to this backend | Browser bearer header; validated OBO user assertion |
| Storage access token | Authorizes the outbound blob operation | Blob SDK bearer header; not returned to React |
| Backend client secret | Authenticates the backend during OBO | Backend-to-Entra exchange only |
| Continuation token | Resumes a blob listing | Query parameter; not an authentication token |

Authentication of the incoming request and authorization at Storage are separate
boundaries. All API modes require the same validated delegated API access token.
Only the **outbound Storage identity** changes with `AZURE_AUTH_MODE`.

```mermaid
sequenceDiagram
    actor User
    participant SPA as React / MSAL
    participant Entra as Microsoft Entra ID
    participant API as FastAPI
    participant Blob as Blob SDK
    participant Storage as Azure Storage
    User->>SPA: Sign in
    SPA->>Entra: Authorization code flow with PKCE
    Entra-->>SPA: Redirect; MSAL processes response and acquires tokens
    User->>SPA: Load blobs
    SPA->>SPA: Acquire API access token silently if possible
    SPA->>API: GET /api/blobs + API bearer token
    API->>API: Validate signature, claims, scope, caller
    alt OBO mode
        API->>Blob: Request-specific client with user assertion credential
        Blob->>Entra: OBO exchange: user assertion + backend authentication + Storage scope
        Entra-->>Blob: Delegated Storage token
    else CLI or managed identity mode
        API->>Blob: Reuse shared client
        Blob->>Blob: Obtain Storage token through CLI or managed identity
    end
    Blob->>Storage: List blobs + Storage bearer token
    Storage->>Storage: Authorize outbound identity and operation
    Storage-->>API: Blob page through SDK
    API-->>SPA: names + next_token
```

Token acquisition can use SDK/MSAL caches where available; the diagram shows the
logical token path, not a guarantee of a network exchange for every operation.

## 2. Configure the browser authentication client

Source: [auth.ts](./src/auth.ts).

```typescript
return {
  auth: {
    clientId,
    authority: `https://login.microsoftonline.com/${tenantId}`,
    redirectUri: window.location.origin,
    postLogoutRedirectUri: window.location.origin,
  },
  cache: { cacheLocation: "sessionStorage" },
};
```

- `clientId` is the SPA registration, not the backend registration.
- The tenant-specific authority limits sign-in to the configured directory.
- MSAL handles authorization code flow with PKCE; the SPA has no secret.
- Redirects return to the browser's origin. Entra must have that exact SPA
  redirect URI registered.
- MSAL's authentication cache is in browser `sessionStorage`. This is not
  backend Storage-token persistence.
- GUID checks catch malformed configuration, not nonexistent registrations.
- `VITE_` variables are public browser configuration; never put credentials there.

The current sign-in request is:

```typescript
export const loginRequest = {
  scopes: [
    "api://814aef2b-ad5d-4b93-b8b5-559c3dec14cb/.default",
  ],
  prompt: "select_account",
};
```

This is a **hardcoded backend identifier**. When using other registrations,
change this value as well as `VITE_API_SCOPE`. The latter controls API-token
acquisition, not this sign-in declaration.

`.default` requests the resource's statically configured permissions; it is not
a custom scope to create. `select_account` requests account selection, not
mandatory re-consent or password entry. MSAL supplies the standard OIDC scopes.
Do not mix `.default` and explicit delegated API scopes in one request.

## 3. Initialize MSAL and process the redirect

Source: [main.tsx](./src/main.tsx).

```typescript
const instance = createAuthClient();
await instance.initialize();
const response = await instance.handleRedirectPromise();
if (response?.account) {
  instance.setActiveAccount(response.account);
}
```

Initialization happens once before mounting the authenticated application.
`handleRedirectPromise()` processes a returning authorization response.
Only an account explicitly returned by the redirect is selected here; the code
does not arbitrarily choose the first cached account on reload.

`MsalProvider` then exposes this instance to React components. Startup failures
inside `start()` render an error. The missing `VITE_API_SCOPE` check in the
imported authentication module runs earlier, outside that `try/catch`.

In [App.tsx](./src/App.tsx), the main actions are:

```typescript
const account = instance.getActiveAccount();

return authenticate(() => instance.loginRedirect(loginRequest));
```

The `signIn()` action above also implements **Switch account**. Sign-out uses:

```typescript
return authenticate(() => instance.logoutRedirect({ account }));
```

The action wrapper reports failures and disables account controls while busy.
Changing accounts remounts the blob component using `account.homeAccountId`,
clearing its previous page state. The profile's directory object ID comes from
`account.idTokenClaims?.oid`, not from that MSAL cache identifier.

Signing out of the UI does not itself guarantee immediate revocation of a
previously copied bearer token, and does not revoke a managed identity.

## 4. Acquire an API token and attach it to the request

Source: [getApiAccessToken in auth.ts](./src/auth.ts).

```typescript
const request = {
  account,
  scopes: [scope],
};

try {
  const result = await instance.acquireTokenSilent(request);
  return result.accessToken;
} catch (error) {
  if (error instanceof InteractionRequiredAuthError) {
    await instance.acquireTokenRedirect(request);
    return null;
  }

  throw error;
}
```

Here `scope` comes from `VITE_API_SCOPE`, for example
`api://<backend-client-id>/my-api-scope`. MSAL tries its cache or silent
acquisition before interactive redirect. `null` tells the caller to stop;
it must not send an unauthenticated request. After returning from Entra, the
user can click the load button again.

Source: [BlobList.tsx](./src/BlobList.tsx).

```typescript
const accessToken = await getApiAccessToken(instance, account);

if (accessToken === null) {
  return;
}

const response = await fetch(url, {
  headers: {
    Authorization: `Bearer ${accessToken}`,
  },
});
```

The API URL chooses the HTTP destination; the requested scope chooses the
token's target resource. Setting `VITE_API_BASE_URL` does not change `aud`.
The token goes in an HTTP header, not a URL parameter.

The component checks `response.ok`, validates the JSON response shape, and
replaces the displayed page. It currently shows only HTTP status on API failure,
not the backend's sanitized `detail`.

## 5. Protect every API endpoint through dependencies

Source: [routes.py](../backend/app/routes.py).

```python
router = APIRouter(prefix="/api", tags=["API"], dependencies=[Depends(get_current_user)],)
```

This protects `/api/me`, `/api/hello`, and `/api/blobs`. Hiding frontend controls
is not the security boundary: these dependencies run for direct HTTP callers too.

Source: [auth.py](../backend/app/auth.py).

```python
bearer = HTTPBearer(auto_error=False)
```

The bearer dependency extracts the header. The code handles absent credentials
explicitly with HTTP 401 and `WWW-Authenticate: Bearer`.

```python
validator: TokenValidator = request.app.state.token_validator
user = validator.validate(credentials.credentials)
return AuthenticatedUser(
    user=user,
    access_token=credentials.credentials,
)
```

`get_authenticated_user()` validates the raw token before retaining it as a
request-scoped assertion. `get_current_user()` returns only the identity:

```python
def get_current_user(
    authenticated: Annotated[AuthenticatedUser, Depends(get_authenticated_user)],
) -> CurrentUser:
    return authenticated.user
```

FastAPI's normal dependency cache lets the router and blob handler share this
validation result within one request. It is not a cache across users/requests.

```mermaid
flowchart TD
    Request["Incoming API request"] --> Bearer["Extract bearer credentials"]
    Bearer --> Present{"Credentials present?"}
    Present -->|No| Missing["401"]
    Present -->|Yes| JWT["Verify JWT and required claims"]
    JWT -->|Invalid| Invalid["401"]
    JWT -->|"Signing-key connection failure"| Unavailable["503"]
    JWT -->|Valid| Permission{"Required scp and allowed azp?"}
    Permission -->|No| Forbidden["403"]
    Permission -->|Yes| Context["AuthenticatedUser: identity + validated token"]
    Context --> Identity["get_current_user: identity only"]
    Context --> OBO["Blob handler: token available for OBO"]
    Identity --> Me["/api/me: object_id + tenant_id"]
```

## 6. Validate the token, not just decode it

Source: [TokenValidator in auth.py](../backend/app/auth.py).

```python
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
```

`PyJWKClient` retrieves/caches Entra public signing keys. No backend client secret
is needed for signature validation. The trusted issuer and key endpoint are
built from `ENTRA_TENANT_ID`, not from untrusted token input.

The code requires:

- An RS256 signature verifiable with the trusted tenant's signing keys.
- The configured v2 issuer and backend **client ID** audience.
- Required claims and valid token timing according to PyJWT's checks.
- `ver == "2.0"`, the configured `tid`, and a UUID-shaped `oid`.

Configure the backend registration's `api.requestedAccessTokenVersion` as `2`.
An ID token or Graph/Storage access token is not a replacement for this API token.

Delegated permission and caller checks follow validation:

```python
scopes = claims.get("scp")

if (
    not isinstance(scopes, str)
    or self.required_scope not in scopes.split()
):
```

This requires `ENTRA_REQUIRED_SCOPE`, such as `my-api-scope`, as a complete
space-delimited scope. The failing branch raises HTTP 403.

```python
if claims.get("azp") != self.frontend_client_id:
```

The failing branch also raises 403. `azp` identifies the allowed calling SPA;
it is not a secret and is meaningful only after JWT validation.
App-only roles do not substitute for the delegated `scp` policy.

The internal token context is:

```python
@dataclass(frozen=True)
class AuthenticatedUser:
    user: CurrentUser
    access_token: str = field(repr=False)
```

`repr=False` excludes the token from the dataclass representation; it is not
encryption. `/api/me` returns `CurrentUser`, not this context, so it does not
serialize the token. Use the validated `(tenant_id, object_id)` pair for
application user identification, not browser-supplied identity fields.

## 7. Select the outbound credential

Source: [credentials.py](../backend/app/credentials.py).

```python
mode = os.environ["AZURE_AUTH_MODE"]

if mode not in ("local", "managed_identity", "obo"):
    raise ValueError(
        "AZURE_AUTH_MODE must be 'local', 'managed_identity', or 'obo'."
    )

if mode == "obo" and not os.environ.get("ENTRA_CLIENT_SECRET", "").strip():
    raise ValueError("ENTRA_CLIENT_SECRET must be configured for OBO.")
```

Startup rejects unsupported modes or a missing/blank OBO secret. There is no
silent identity fallback. The factory's main branches return:

```python
if mode == "local":
    return AzureCliCredential()
```

For managed identity, `AZURE_MANAGED_IDENTITY_CLIENT_ID` selects a user-assigned
identity; without it, `ManagedIdentityCredential()` selects system-assigned.

The OBO branch is:

```python
if mode == "obo":
    if not user_assertion:
        raise ValueError("A validated user access token is required for OBO.")

    return OnBehalfOfCredential(
        tenant_id=os.environ["ENTRA_TENANT_ID"],
        client_id=os.environ["ENTRA_API_CLIENT_ID"],
        client_secret=os.environ["ENTRA_CLIENT_SECRET"],
        user_assertion=user_assertion,
    )
```

- `client_id` and `client_secret` authenticate the **backend** to Entra.
- `user_assertion` is the previously validated **incoming API token**.
- The constructor configures how to acquire tokens; it does not immediately
  perform an OBO exchange.
- The factory does not select a target account or pass a Storage scope. Those
  are supplied later by the Blob client and its authentication pipeline.
- Entra issues the new token; the backend does not mint one itself.

The current implementation uses a client secret only. Although the installed
Azure Identity credential supports certificate authentication, certificate and
federated configuration are not implemented in this factory or startup checks.

## 8. Why create Blob clients in both startup and the route?

Source: [main.py](../backend/app/main.py).

```python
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
```

The lifespan creates a shared client **only for CLI/managed identity**. Their
outbound identity is independent of the current browser user. The surrounding
lifespan yields while serving requests and closes the client, then its
credential, when the application stops.

For OBO, startup skips client creation because no user's assertion exists yet.
Source: [get_blobs in routes.py](../backend/app/routes.py).

```python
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
```

Only OBO creates a client here. Each request gets its own user-specific
credential/client, closed by the request's `ExitStack`, including on failure.
Never mutate a shared client's credential to switch users.

```mermaid
flowchart TD
    Start["Backend startup"] --> Mode{"Configured mode"}
    Mode -->|"local / managed_identity"| Shared["Create shared credential and Blob client"]
    Mode -->|obo| Config["Store account URL and container only"]
    Shared --> Valid["Receive and validate API request"]
    Config --> Valid
    Valid --> RequestMode{"Stored mode"}
    RequestMode -->|"local / managed_identity"| Reuse["Reuse shared Blob client"]
    RequestMode -->|obo| PerUser["Create credential and client with this user's assertion"]
    Reuse --> List["Fetch blob page"]
    PerUser --> List
    List --> Lifetime{"Client lifetime"}
    Lifetime -->|OBO| Close["Close request client and credential"]
    Lifetime -->|Shared| Keep["Keep until application shutdown"]
```

The mode is stored at startup. Restart after changing mode/configuration.
The backend loads the environment file alongside
[main.py](../backend/app/main.py) and [credentials.py](../backend/app/credentials.py),
not from the backend folder itself. Process environment values take precedence.
`TokenValidator()` is constructed at module import; invalid authentication
configuration can fail before lifespan starts.

## 9. Where the Storage scope and bearer header come from

Source: [storage.py](../backend/app/storage.py).

```python
container = client.get_container_client(container_name)

pages = container.list_blobs(
    results_per_page=1,
).by_page(continuation_token=continuation_token)

try:
    page = next(pages)
except StopIteration:
    return {"names": [], "next_token": None}
```

`list_blob_page()` receives the **configured client**, not a raw credential or
access token. Iterating the lazy listing makes the network request.

The following is a conceptual view of SDK internals, **not additional code in
this repository**:

```python
storage_token = credential.get_token("https://storage.azure.com/.default")
# The SDK attaches: Authorization: Bearer <storage_token.token>
```

The pipeline can use `get_token_info(...)` instead of `get_token(...)`; both
receive the target scope. The Blob SDK's built-in default is
`https://storage.azure.com/.default` when no alternate audience is configured.
In OBO mode, Azure Identity passes that scope and the stored user assertion
into the Entra exchange.

```mermaid
sequenceDiagram
    participant Route as Blob route
    participant SDK as Blob SDK
    participant Cred as OnBehalfOfCredential
    participant Entra as Microsoft Entra ID
    participant Storage as Storage account
    Route->>Cred: Construct with validated API token and backend secret
    Note over Cred: No exchange at construction
    Route->>SDK: Construct client with account_url and credential
    Route->>SDK: Fetch first or next blob page
    SDK->>Cred: Request token for https://storage.azure.com/.default
    Cred->>Entra: OBO assertion + client authentication + requested scope
    Entra-->>Cred: Storage access token
    Cred-->>SDK: Access token
    SDK->>Storage: HTTP request with Storage bearer token
    Storage-->>SDK: Authorized blob page or denial
    SDK-->>Route: Page or SDK exception
```

The **scope identifies the Storage service**; `account_url` selects the account.
The user's data role and Storage restrictions determine whether the particular
operation is permitted. The incoming API token is never forwarded as Storage's
bearer token, and the Storage token is never returned to React.

Each OBO credential is disposed after its request, so there is no cross-request
OBO token cache. CLI/managed identity clients remain shared.

For a custom downstream API without an authentication-aware SDK, the equivalent
is to call `credential.get_token("api://<downstream-app-id>/.default")` explicitly
and attach its `.token` to the outgoing bearer header. Configure/consent the
downstream delegated permission first. That API validates its own audience and
permissions; its calling application is this backend, not the original SPA.

## 10. Consent, API permissions, and Storage roles

These are different checks:

1. **SPA to backend:** the SPA requests the backend's delegated API permission.
   The backend requires it in `scp` and permits the SPA through `azp`.
2. **Backend to Storage in OBO:** configure Storage's delegated
   `user_impersonation` permission on the backend registration and obtain
   applicable user/admin consent before the noninteractive exchange can succeed.
3. **Storage data authorization:** grant the outbound identity an appropriate
   data role, such as **Storage Blob Data Reader**, at the container or an
   inherited scope. Management-plane Reader/Contributor/Owner roles do not
   themselves grant blob data access.

For combined consent, configure the frontend ID in the backend's
`api.knownClientApplications` and the corresponding delegated permissions.
User consent depends on tenant policy; assignment-required applications need
admin consent. Preauthorizing the SPA for the backend scope is not a grant of
Storage permission and does not force a downstream consent prompt.

In CLI mode grant the data role to the CLI identity; in managed identity mode,
to the managed identity; in OBO mode, to the user/group. Network restrictions
apply to all modes. Working CLI access is not proof of working OBO.

There are no extra per-user container/name filters in this API. In shared modes,
any caller satisfying the API policy reaches the configured container using the
shared outbound identity. Add application authorization if users should have
different access.

## 11. Errors, token handling, and implementation limits

| Boundary | HTTP result | Meaning |
| --- | --- | --- |
| Missing/invalid/expired API token | 401 | Incoming authentication failed |
| Missing API scope or unapproved `azp` | 403 | Incoming API authorization failed |
| Signing-key retrieval connection failure | 503 | Authentication service unavailable |
| OBO/Storage credential authentication failure | 502 | Exchange or outbound authentication failed |
| Storage responds 403 in OBO mode | 403 | Delegated Storage request denied |
| Other rejected Storage response; shared-mode Storage 403 | 502 | Downstream Storage failure |
| Storage connection failure | 503 | Storage unreachable |

The route maps SDK exceptions to sanitized details; it does not return the
incoming assertion, backend secret, or Storage token. Backend logs identify the
mode or Storage status/error code, not token contents.

The frontend's existing `InteractionRequiredAuthError` handling acquires an
**API token**. It does not automatically recover a downstream OBO consent or
Conditional Access claims challenge. That end-to-end recovery is not implemented.
Do not retry failed OBO by silently substituting managed identity.

The [development token viewer](./src/AccessTokenViewer.tsx) is gated by
`import.meta.env.DEV` in [App.tsx](./src/App.tsx). It displays only the backend API
token on demand. Treat it as a password: never share screenshots or paste it
into external decoders. Hiding it clears displayed state, not the system
clipboard or MSAL's cache. It is not rendered in production builds.

CORS allows the two configured localhost frontend origins. It is a browser
cross-origin policy, not token validation or authorization. Register deployed
HTTPS redirects and update CORS separately.

## 12. What the tests prove and what still needs live verification

[Backend tests](../backend/tests/test_storage_auth.py) use standard-library
`unittest`, mocked credentials/Storage, and a mocked incoming token validator.
They exercise credential selection, mode configuration, dependency short-circuiting,
shared-client reuse, per-user/concurrent OBO isolation, cleanup, no fallback,
`/me` token non-disclosure, and mode-specific Storage 403 handling.

They **do not** verify actual JWT cryptography/claim enforcement, real token
exchanges, tenant consent/Conditional Access, or live blob pagination. The
pagination route check verifies forwarding to a mocked helper.

The frontend [application tests](./src/App.test.tsx),
[profile tests](./src/Profile.test.tsx), and
[token-viewer tests](./src/AccessTokenViewer.test.tsx) mock the MSAL boundary and
cover UI/configuration behavior, not real Entra redirects or Storage access.

From the frontend folder:

```powershell
npm test
npm run build
```

Tests import the authentication module, which requires `VITE_API_SCOPE` to be
configured. From the backend folder:

```powershell
.\.venv\Scripts\python.exe -m unittest discover -s tests -v
```

Before deploying:

- Check a permitted user and a user without Storage access in OBO mode.
- Verify CLI and managed identity separately when those modes are used.
- Check missing/wrong-audience/expired tokens return 401; use genuinely issued
  tokens to test missing scope/wrong caller. Editing a JWT breaks its signature
  and tests invalid-token handling instead.
- Confirm account switching clears old UI state and sign-out hides authenticated
  UI; confirm the production build has no token viewer.
- Validate consent and Conditional Access requirements against the tenant.
- Use HTTPS, protect/rotate the backend credential, and plan certificate/federated
  integration and user-isolated caching if required for production.

## References

- [MSAL React](https://learn.microsoft.com/en-us/entra/msal/javascript/react/getting-started)
- [Microsoft identity platform OBO flow](https://learn.microsoft.com/en-us/entra/identity-platform/v2-oauth2-on-behalf-of-flow)
- [OnBehalfOfCredential](https://learn.microsoft.com/en-us/python/api/azure-identity/azure.identity.onbehalfofcredential)
- [Azure Blob Storage Python client](https://learn.microsoft.com/en-us/azure/storage/blobs/storage-blob-python-get-started)

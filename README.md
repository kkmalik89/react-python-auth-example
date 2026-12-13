# React + Python Entra authentication

A full-stack sample demonstrating Microsoft Entra sign-in, a protected Python
API, and authenticated Azure Blob Storage access. It has no database and does
not upload or download blob contents: the current operation lists blob names.

## What the project does

- **React + TypeScript + Vite:** presents sign-in, profile, account switching,
  sign-out, and paginated blob listing.
- **MSAL Browser + MSAL React:** handle authorization code flow with PKCE,
  redirect processing, and browser-side API token acquisition.
- **FastAPI + PyJWT:** validate incoming delegated access tokens before allowing
  any of the three application API endpoints to run.
- **Azure Identity + Blob SDK:** acquire a separate Storage access token and
  list blobs using the selected outbound identity.

`AZURE_AUTH_MODE` selects Storage authentication only. Incoming API authentication
is mandatory in **every** mode:

| Mode | Identity authorized by Storage | Storage client lifetime |
| --- | --- | --- |
| `local` | Developer signed in through Azure CLI | Shared for the backend's lifetime |
| `managed_identity` | Hosting resource's system/user-assigned managed identity | Shared for the backend's lifetime |
| `obo` | Signed-in user through a delegated On-Behalf-Of exchange | Separate credential and client per blob request |

There is no automatic fallback between identities.

## Architecture and request flow

```mermaid
flowchart TD
    User["User"] --> SPA["React SPA / MSAL"]
    SPA <-->|"Sign-in with PKCE; API token acquisition"| Entra["Microsoft Entra ID"]
    SPA -->|"API access token in bearer header"| API["FastAPI: validate token and API permission"]
    API --> Mode{"AZURE_AUTH_MODE"}
    Mode -->|local| CLI["Azure CLI credential"]
    Mode -->|managed_identity| MI["Managed identity credential"]
    Mode -->|obo| OBO["OBO credential: validated user token + backend secret"]
    CLI --> SDK["Azure Blob SDK"]
    MI --> SDK
    OBO --> SDK
    SDK <-->|"Acquire a separate Storage token"| Entra
    SDK -->|"Storage bearer token; list configured container"| Storage["Azure Blob Storage"]
    Storage -->|"Blob page"| API
    API -->|"names + next_token"| SPA
```

The browser's token targets the **backend API**, not Storage. The Blob SDK uses
the chosen credential to acquire a token for **Storage**, then attaches it to
the outgoing Storage request. In OBO mode it exchanges the validated API token;
the other modes use an independent CLI/managed identity.

For code excerpts and detailed authentication sequences, read the
[authentication walkthrough](./CODE_WALKTHROUGH.md).

## Prerequisites

- Node.js 22.12+ and npm.
- Python 3.10+ and pip (the backend uses Python 3.10 type syntax).
- Azure CLI for local Storage authentication.
- Access to configure Entra app registrations and an existing Azure Storage
  account/container.

Commands below use PowerShell and start from the project root unless noted.

## Configure Microsoft Entra ID

Create two single-tenant app registrations in the same directory:

1. **Backend API**
   - Under **Expose an API**, set an Application ID URI such as
     `api://<backend-client-id>` and add a delegated scope named `my-api-scope`.
   - In the manifest, set `api.requestedAccessTokenVersion` to `2`. The backend
     requires v2 access tokens with the backend application client ID as audience.
2. **Frontend SPA**
   - Under **Authentication**, add the **Single-page application (SPA)** platform
     with redirect URI **http://localhost:5173**. Do not choose the Web platform.
   - Leave implicit grant and "Allow public client flows" disabled. MSAL uses
     authorization code flow with PKCE; do not create a client secret for the SPA.
   - Under **API permissions**, add the backend's delegated `my-api-scope`
     permission. Grant consent as required by your tenant's policy.

If assignment is required on the frontend enterprise application, assign the
users or groups that should be able to sign in.

## Configure and run the backend

Create a virtual environment and install dependencies:

```powershell
Set-Location .\backend
python -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r requirements.txt
```

Create `backend\app\.env` (relative to the project root). The backend explicitly
loads this location, not `backend\.env`:

```dotenv
ENTRA_TENANT_ID=<directory-tenant-id>
ENTRA_API_CLIENT_ID=<backend-application-client-id>
ENTRA_FRONTEND_CLIENT_ID=<frontend-application-client-id>
ENTRA_REQUIRED_SCOPE=my-api-scope
AZURE_STORAGE_ACCOUNT_NAME=<storage-account-name>
AZURE_STORAGE_CONTAINER=<existing-container-name>
AZURE_AUTH_MODE=local
```

`ENTRA_REQUIRED_SCOPE` is the scope name only; the frontend uses its full URI.
Replace angle-bracket placeholders with your own values.

Assign **Storage Blob Data Reader** to the local Azure CLI identity at the
container or storage account scope. A management-plane Reader role alone does
not grant blob data access. The identity also needs network access to the account.

From `backend`, sign in to the configured tenant and start the API:

```powershell
az login --tenant <directory-tenant-id>
.\.venv\Scripts\python.exe -m uvicorn app.main:app --reload --host 127.0.0.1 --port 8000
```

The API is available at **http://127.0.0.1:8000**, with interactive documentation
at **http://127.0.0.1:8000/docs**.

For Azure hosting, set `AZURE_AUTH_MODE=managed_identity` and grant the same blob
data role to the hosting resource's managed identity. Set
`AZURE_MANAGED_IDENTITY_CLIENT_ID` only when selecting a user-assigned identity;
otherwise the backend uses the system-assigned identity.

### Select Storage authentication

- `AZURE_AUTH_MODE=local`: Azure CLI identity; shared Storage client.
- `AZURE_AUTH_MODE=managed_identity`: system/user-assigned managed identity;
  shared Storage client.
- `AZURE_AUTH_MODE=obo`: signed-in user's delegated Storage access;
  request-specific credential and Storage client.

To enable OBO, configure the following in the backend process environment or
`backend\app\.env`, then restart the backend:

```dotenv
AZURE_AUTH_MODE=obo
ENTRA_CLIENT_SECRET=<backend-app-client-secret-value>
```

Use the secret **value**, not the Secret ID. Keep the existing `ENTRA_TENANT_ID`,
`ENTRA_API_CLIENT_ID`, `ENTRA_FRONTEND_CLIENT_ID`, `ENTRA_REQUIRED_SCOPE`, and
Storage settings. The secret belongs to the backend registration; never place it
in a `VITE_` variable, source control, or logs. It is not required in the other modes.
OBO startup rejects a missing/blank secret.

On the backend registration, configure Azure Storage's **delegated**
`user_impersonation` permission and obtain user or admin consent. For combined
user consent, add the frontend client ID to the backend's
`api.knownClientApplications` and retain the frontend's configured API permission.
Preauthorizing the frontend's API scope alone does not grant downstream Storage
consent. User consent remains subject to tenant policy; assignment-required
applications need admin consent. Grant the signed-in user/group the appropriate
Storage data role.

React still sends a token for the backend API. After validating it, Python uses
`OnBehalfOfCredential` with the backend secret to obtain a separate Storage token;
the Blob SDK requests `https://storage.azure.com/.default`. Credentials and clients
are closed after each OBO request and never shared across users. `/api/me` returns
only identity information, not the incoming token.

There is **no automatic fallback** between modes. OBO exchange failures return
502 with a diagnostic API message; delegated Storage denials return 403.
Automatic consent/Conditional Access claims-challenge recovery is not implemented:
missing consent, required interaction, and backend credential problems must be
resolved before retrying. The blob UI currently displays the HTTP status; inspect
the API response's `detail` for guidance. A new credential per request also means
there is no cross-request OBO token cache.

## Configure and run the frontend

In a second terminal, from the project root:

```powershell
Set-Location .\frontend
Copy-Item .env.example .env.local
```

Fill in `.env.local`:

```dotenv
VITE_ENTRA_CLIENT_ID=<frontend-application-client-id>
VITE_ENTRA_TENANT_ID=<directory-tenant-id>
VITE_API_BASE_URL=http://127.0.0.1:8000
VITE_API_SCOPE=api://<backend-application-client-id>/my-api-scope
```

Use the exact scope URI exposed by your API registration. Start the frontend:

```powershell
npm install
npm run dev
```

Open **http://localhost:5173** and select **Sign in**.

**When using different app registrations:** the sign-in `loginRequest` in
[auth.ts](./src/auth.ts) currently hardcodes this sample backend's `.default`
scope. Update that value to your backend's Application ID URI plus `/.default`
as well as setting `VITE_API_SCOPE`. Setting the environment variable alone does
not change the sign-in request.

- The profile displays the signed-in name, object ID (`oid`), tenant ID, frontend
  client ID, backend URL, and API scope.
- **Load first page** calls the protected blob endpoint. **Next page** appears
  when a continuation token is available. Each page currently requests one blob;
  navigating replaces the displayed page rather than appending to it.
- **Switch account** starts account selection; **Sign out** ends the Entra session.
  MSAL caches authentication in `sessionStorage` and preserves the active account
  across reloads in the same tab.
- In the Vite development server only, **Show access token** displays the backend
  API token, with controls to copy or hide it. Treat it like a password: never
  share it, commit it, or paste it into third-party tools. This viewer is not
  rendered in production builds.

Restart Vite after changing environment values. `VITE_` values are public and
bundled into the browser application: never put secrets in them. Keep local
environment files and populated bearer tokens out of source control.

## API and authentication behavior

All routes below require `Authorization: Bearer <API-access-token>`:

| Route | Response |
| --- | --- |
| `GET /api/me` | Validated user's `object_id` and `tenant_id`. |
| `GET /api/hello` | `{"message":"Hello from Python"}`. |
| `GET /api/blobs` | `{"names":["blob-name"],"next_token":"..."}`; `next_token` is `null` at the end. |

Pass the returned continuation token as the `continuation_token` query parameter
to retrieve the next blob page.

The backend validates the token's signature, issuer, audience, lifetime, tenant,
v2 version, user object ID, delegated scope (`scp`), and calling frontend (`azp`).
Use an **access token issued for this API**, not an ID token or Microsoft Graph
token. Missing or invalid tokens return **401**; missing scope or an unapproved
calling application returns **403**. Signing-key retrieval failures return
**503**. Storage authentication/rejected requests return **502** (except delegated
Storage 403 responses, which remain **403** in OBO mode); Storage
connection failures return **503**.

Sign-in requests the backend's `api://814aef2b-ad5d-4b93-b8b5-559c3dec14cb/.default`
scope; MSAL supplies the standard OpenID Connect scopes. Combined downstream
consent requires the backend's `knownClientApplications` list to include the
frontend client ID and the corresponding delegated API permissions to be configured
in Entra. User consent remains subject to tenant policy; the request does not
force a new consent prompt on every sign-in. The backend performs OBO only when
`AZURE_AUTH_MODE=obo`; changing frontend scopes alone does not enable it.
API calls still request the named `VITE_API_SCOPE`, acquired silently when
possible; interaction-required errors start a redirect.
The root URL processes redirects directly using `loginRedirect`/`logoutRedirect`,
not popups.

For hosting, register the exact HTTPS origin as a SPA redirect URI, configure
the frontend API URL, and update the backend CORS allowlist. It currently permits
only `http://localhost:5173` and `http://127.0.0.1:5173`. Subpath hosting also
requires adjusting the redirect configuration.

## Codebase map

The two application folders are [frontend](.) and [backend](../backend).
This README and the walkthrough live in the frontend folder but describe both.

| File | Responsibility |
| --- | --- |
| [Frontend entry point](./src/main.tsx) | Initialize MSAL, process redirects, mount the React provider |
| [Authentication helpers](./src/auth.ts) | Authority, scopes, session cache, API token acquisition |
| [Application shell](./src/App.tsx) | Sign-in/out, active account, account switching, UI state |
| [Profile](./src/Profile.tsx) | Display identity claims and public configuration |
| [Blob list](./src/BlobList.tsx) | Attach the API bearer token, validate the response, navigate pages |
| [Token viewer](./src/AccessTokenViewer.tsx) | Development-only API-token display/copy |
| [Backend entry point](../backend/app/main.py) | Environment loading, lifespan, shared clients, CORS |
| [API authentication](../backend/app/auth.py) | JWT validation and request-scoped authenticated user context |
| [Credential factory](../backend/app/credentials.py) | CLI, managed identity, or OBO credential selection |
| [Routes](../backend/app/routes.py) | Protected endpoints, request-specific OBO clients, error mapping |
| [Storage helper](../backend/app/storage.py) | Fetch one blob page and return a continuation token |
| [Backend tests](../backend/tests/test_storage_auth.py) | Mocked authentication-mode and resource-lifecycle checks |

```mermaid
flowchart LR
    Entry["main.tsx"] --> Auth["auth.ts"]
    Entry --> App["App.tsx / MsalProvider"]
    App --> Profile["Profile.tsx"]
    App --> Blobs["BlobList.tsx"]
    App --> Viewer["AccessTokenViewer.tsx - dev only"]
    Blobs --> Auth
    Viewer --> Auth
    Blobs -->|"GET /api/blobs"| Routes["routes.py"]
    Main["main.py"] --> Routes
    Main --> Credentials["credentials.py"]
    Routes --> Validation["auth.py"]
    Routes --> Credentials
    Routes --> Storage["storage.py"]
```

## Validation

From `frontend`:

```powershell
npm test
npm run build
```

Tests mock the MSAL boundary; they do not prove live Entra or Storage integration.
For an end-to-end smoke check, run both services, sign in, load and advance blob
pages, switch accounts, and sign out. Calling `/api/blobs` without a bearer token
should return **401**.

From `backend`, run the isolated authentication-mode tests:

```powershell
.\.venv\Scripts\python.exe -m unittest discover -s tests -v
```

These mock Entra validation and Storage calls to exercise mode selection, client
lifecycle, rejected requests, failure handling, and concurrent user isolation.
They do not prove a live OBO exchange. For that, enable `obo`, sign in with consent
and user Storage access, and load blobs. Check that another user without access
is denied and that the backend no longer depends on the developer's CLI session.

## Current boundaries and deployment considerations

- OBO currently uses `ENTRA_CLIENT_SECRET`. Certificate/federated authentication
  is **not wired into this sample's configuration or credential factory**.
- Request-specific OBO credentials have no cross-request token cache.
- Automatic downstream consent/Conditional Access challenge recovery is not
  implemented; existing API-token interaction handling in React is separate.
- The API has no custom per-user container/name filtering. In CLI/managed identity
  modes, authenticated users access the configured container through the shared
  outbound identity. Add application authorization if that is too broad.
- Use HTTPS outside local development, protect/rotate backend credentials, and
  validate live positive and negative authorization cases before deployment.

## Switch GitHub accounts for Git pushes

The root [Switch-GitHubAccount.ps1](../Switch-GitHubAccount.ps1) script requires
**PowerShell 7.3+**, Git, and GitHub CLI. It supports `github.com` HTTPS remotes;
it does not change SSH keys or remote URLs, rewrite existing commits, or perform a push.

From the project root, default to **repository-only** authentication:

```powershell
pwsh -NoProfile -File .\Switch-GitHubAccount.ps1 -Account kkmalik89
```

This writes a repository-local credential helper pinned to the selected saved
account. It leaves the global `gh` active account unchanged. The setting applies
to this repository's `github.com` HTTPS remotes (and worktrees sharing its local
configuration), not just the selected `origin`. Use `-RepositoryPath` to select
another working tree and `-Remote` to select the push destination to verify.
An initial commit is not required.

The script also sets **future commit identity** at the selected scope:

- `user.name`: the verified GitHub username.
- `user.email`: `<numeric-account-id>+<username>@users.noreply.github.com`, using
  the ID returned by GitHub for the selected token.

GitHub associates commits with an account primarily through the commit email,
not the account used to push them. No personal email lookup or additional email
permission is needed. Rerun the script when changing accounts, then check:

```powershell
git var GIT_AUTHOR_IDENT
git var GIT_COMMITTER_IDENT
git config --show-origin --get user.email
```

Only future commits use the updated identity. Existing commits are not amended
or rewritten, and co-author trailers/signing keys are not changed.

To explicitly change **global Git authentication, future commit identity, and
the active gh account**:

```powershell
pwsh -NoProfile -File .\Switch-GitHubAccount.ps1 -Account kkmalik2 -Scope Global
```

Repository-local pins take precedence over global Git settings. To stop pinning
this repository and return to inherited credential configuration, run these from
the repository root; they remove the script's local settings, not saved gh logins:

```powershell
git config --local --unset-all credential.https://github.com.helper
git config --local --unset-all credential.https://github.com.username
```

These two commands leave the commit identity intact. To also return to inherited
identity, explicitly remove the local `user.name` and `user.email` settings.
Global identity affects **all** Git repositories without overriding local
identity, not just GitHub repositories.

If the intended account is not saved, the script automatically starts GitHub's
interactive browser/device login and displays its instructions. Authorize the
requested account (use an InPrivate/incognito window if another account is signed
in). It checks the saved account and actual token identity before continuing.
Cancellation/failure or authorizing the wrong account stops the operation without
writing repository credential settings.

An existing globally active gh account is restored after the login attempt, even
on failure; global mode switches to the requested account only after verification.
With no saved accounts, the first login necessarily becomes globally active.
Newly authorized accounts remain saved even if later verification fails; the
script never automatically logs accounts out. Login preserves the effective gh
Git protocol and isolates any offered Git global-config setup in a temporary file.
GitHub CLI manages saved credentials; do not use its insecure-storage option.

Before writing settings, the script checks the selected token's actual identity
and, in repository mode, GitHub's reported push permission. It automatically
removes `GH_TOKEN` (including an empty value) from the current process because
GitHub CLI prioritizes it over saved account credentials. The value is not shown
or restored; persistent User/Machine environment settings and saved logins are
unchanged. A parent shell is unaffected when launching through `pwsh -File`;
clear its `GH_TOKEN` before pushing, or invoke the script directly in PowerShell 7.
Other token overrides still require explicit removal.
It rejects SSH/non-GitHub/credential-bearing URLs, multiple push URLs,
HTTP Authorization overrides, and per-worktree config. Failed config writes
attempt to restore prior authentication and identity settings and report any
rollback failure. Author/committer identity environment overrides are rejected;
repository mode also rejects explicit `author.*`/`committer.*` name/email config
that would override `user.name`/`user.email`. Later environment changes,
`git -c`, or `commit --author` can still override the configured identity. Tokens are
retrieved into memory, never printed or written into the script/configuration.
The installed helper also rejects GitHub token environment overrides at use time.

A permission check cannot guarantee a successful push: branch protections,
fine-grained token restrictions, organization/SSO policies, higher-priority Git
settings, or later access changes may still block it. This script does not
bypass those policies. Global mode does not check a particular repository.

Run the isolated tests from the project root:

```powershell
pwsh -NoProfile -File .\tests\Switch-GitHubAccount.Tests.ps1
```

The tests use temporary Git repositories/configuration and fake GitHub credentials;
they never switch real accounts or contact GitHub.

## Troubleshooting

- **Missing environment configuration:** verify both environment files are in the
  locations above and restart the affected service.
- **401 from the API:** verify the token targets the backend client ID, uses v2,
  belongs to the configured tenant, and has not expired.
- **403 from the API:** verify the delegated scope and that
  `ENTRA_FRONTEND_CLIENT_ID` matches the SPA client ID. In OBO mode, also check
  the signed-in user's Storage permissions.
- **502 when loading blobs:** in OBO mode, inspect the API response for exchange
  failures and check consent, sign-in requirements, and backend secret validity.
  In the other modes, check the backend identity's Storage data role. Check
  Storage account restrictions and backend logs in all modes.
- **Browser CORS errors:** use a permitted frontend origin and the correct backend
  URL. A registered Entra redirect URI does not automatically configure API CORS.

Reference: [Microsoft MSAL React documentation](https://learn.microsoft.com/en-us/entra/msal/javascript/react/getting-started).

import type { AccountInfo } from "@azure/msal-browser";

export function Profile({ account }: { account: AccountInfo }) {
  const objectId = account.idTokenClaims?.oid;
  const frontendClientId = import.meta.env.VITE_ENTRA_CLIENT_ID;
  const apiUrl = import.meta.env.VITE_API_BASE_URL;
  const apiScope = import.meta.env.VITE_API_SCOPE;

  return (
    <>
      <h1>Hello {account.name || account.username}</h1>
      {typeof objectId === "string" && objectId ? (
        <p>Object ID: <code>{objectId}</code></p>
      ) : (
        <p role="alert">The Entra ID token does not contain an object ID (oid).</p>
      )}
      <dl className="profile-details">
        <dt>Tenant ID</dt>
        <dd><code>{account.tenantId}</code></dd>
        <dt>Frontend application (client) ID</dt>
        <dd>
          {frontendClientId ? <code>{frontendClientId}</code> : (
            <span role="alert">VITE_ENTRA_CLIENT_ID is not configured.</span>
          )}
        </dd>
        <dt>Backend API URL</dt>
        <dd>
          {apiUrl ? <code>{apiUrl}</code> : (
            <span role="alert">VITE_API_BASE_URL is not configured.</span>
          )}
        </dd>
        <dt>Backend API scope</dt>
        <dd>
          {apiScope ? <code>{apiScope}</code> : (
            <span role="alert">VITE_API_SCOPE is not configured.</span>
          )}
        </dd>
      </dl>
    </>
  );
}

import { useState } from "react";
import type { ReactNode } from "react";
import { InteractionStatus } from "@azure/msal-browser";
import { useMsal } from "@azure/msal-react";
import { loginRequest } from "./auth";
import { Profile } from "./Profile";
import { BlobList } from "./BlobList";
import { AccessTokenViewer } from "./AccessTokenViewer";

export function App() {
  const { instance, inProgress } = useMsal();
  const [error, setError] = useState("");
  const [pending, setPending] = useState(false);
  // Remove first account Fallback
  // const account = instance.getActiveAccount() ?? accounts[0];
  const account = instance.getActiveAccount();
  const busy = pending || inProgress !== InteractionStatus.None;

  async function authenticate(action: () => Promise<void>) {
    setError("");
    setPending(true);
    try {
      await action();
    } catch (error) {
      setError(error instanceof Error ? error.message : String(error));
    } finally {
      setPending(false);
    }
  }

  function signIn() {
    return authenticate(() => instance.loginRedirect(loginRequest));
  }

  function signOut() {
    return authenticate(() => instance.logoutRedirect({ account }));
  }

  let content: ReactNode;

  if (account) {
  content = (
    <>
      <Profile account={account} />

      <BlobList key={account.homeAccountId} />
      {import.meta.env.DEV && (
        <AccessTokenViewer
          key={`${account.homeAccountId}:${account.tenantId}`}
          account={account}
          busy={busy}
        />
      )}

      <div className="account-actions">
        <button disabled={busy} onClick={signIn}>
          Switch account
        </button>
        <button disabled={busy} onClick={signOut}>
          Sign out
        </button>
      </div>
    </>
  );
  } else {
    content = (
      <>
        <h1>Entra sign-in</h1>
        <p>Sign in with your work or school account.</p>
        <button disabled={busy} onClick={signIn}>
          Sign in
        </button>
      </>
    );
  }

  return (
    <main>
      {content}
      {busy && <p role="status">Authentication in progress...</p>}
      {error && <p role="alert">{error}</p>}
    </main>
  );
}

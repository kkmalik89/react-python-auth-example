import { useEffect, useRef, useState } from "react";
import type { AccountInfo } from "@azure/msal-browser";
import { useMsal } from "@azure/msal-react";
import { getApiAccessToken } from "./auth";

export function AccessTokenViewer({
  account,
  busy,
}: {
  account: AccountInfo;
  busy: boolean;
}) {
  const { instance } = useMsal();
  const [token, setToken] = useState("");
  const [error, setError] = useState("");
  const [loading, setLoading] = useState(false);
  const [copiedToken, setCopiedToken] = useState("");
  const requestId = useRef(0);

  useEffect(() => {
    if (busy) {
      requestId.current += 1;
      setToken("");
      setCopiedToken("");
    }
  }, [busy]);

  async function showToken() {
    const id = ++requestId.current;
    setToken("");
    setCopiedToken("");
    setError("");
    setLoading(true);
    try {
      const accessToken = await getApiAccessToken(instance, account);
      if (id === requestId.current && accessToken !== null) {
        if (!accessToken) throw new Error("Entra returned an empty access token.");
        setToken(accessToken);
      }
    } catch (error) {
      setError(error instanceof Error ? error.message : String(error));
    } finally {
      setLoading(false);
    }
  }

  async function copyToken() {
    const id = requestId.current;
    setError("");
    setCopiedToken("");
    try {
      if (!navigator.clipboard?.writeText) {
        throw new Error("Clipboard access is unavailable. Use localhost or HTTPS.");
      }
      await navigator.clipboard.writeText(token);
      if (id === requestId.current) setCopiedToken(token);
    } catch (error) {
      setError(error instanceof Error ? error.message : String(error));
    }
  }

  return (
    <section>
      <h2>Backend API access token</h2>
      <p>Development only. Treat this token like a password; do not share or commit it.</p>
      {token && !busy ? (
        <>
          <div className="token-actions">
            <button onClick={() => { setToken(""); setCopiedToken(""); }}>
              Hide access token
            </button>
            <button onClick={copyToken} aria-label="Copy access token" title="Copy access token">
              <svg width="20" height="20" viewBox="0 0 24 24" fill="none"
                stroke="currentColor" strokeWidth="2" aria-hidden="true">
                <rect x="9" y="9" width="12" height="12" rx="2" />
                <path d="M15 9V5a2 2 0 0 0-2-2H5a2 2 0 0 0-2 2v8a2 2 0 0 0 2 2h4" />
              </svg>
            </button>
          </div>
          {copiedToken === token && <p role="status">Access token copied.</p>}
          <p><code>{token}</code></p>
        </>
      ) : (
        <button disabled={busy || loading} onClick={showToken}>
          Show access token
        </button>
      )}
      {loading && <p role="status">Acquiring access token...</p>}
      {error && <p role="alert">{error}</p>}
    </section>
  );
}

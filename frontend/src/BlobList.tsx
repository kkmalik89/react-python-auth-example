import { useState } from "react";
import { useMsal } from "@azure/msal-react";
import { getApiAccessToken, getAuthErrorMessage } from "./auth";

export function BlobList() {
  const { instance } = useMsal();
  const [names, setNames] = useState<string[]>([]);
  const [nextToken, setNextToken] = useState<string | null>(null);
  const [loaded, setLoaded] = useState(false);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState("");

  async function loadBlobs(token: string | null = null) {
    setLoading(true);
    setError("");

    try {
      const baseUrl = import.meta.env.VITE_API_BASE_URL;

      if (!baseUrl) {
        throw new Error("Set VITE_API_BASE_URL and restart Vite.");
      }

      const url = new URL("/api/blobs", baseUrl);

      if (token !== null) {
        url.searchParams.set("continuation_token", token);
      }

      // Remove first account fallback
      // const account = instance.getActiveAccount() ?? accounts[0];
      const account = instance.getActiveAccount();

      if (!account) {
        throw new Error("Sign in before calling the API.");
      }

      const accessToken = await getApiAccessToken(instance, account);

      if (accessToken === null) {
        return;
      }

      const response = await fetch(url, {
        headers: {
          Authorization: `Bearer ${accessToken}`,
        },
      });

      if (!response.ok) {
        throw new Error(`API request failed: ${response.status}`);
      }

      const data: unknown = await response.json();

      if (
        typeof data !== "object" ||
        data === null ||
        !("names" in data) ||
        !Array.isArray(data.names) ||
        !data.names.every((name: unknown) => typeof name === "string") ||
        !("next_token" in data) ||
        (data.next_token !== null && typeof data.next_token !== "string")
      ) {
        throw new Error("API returned an unexpected response.");
      }

      setNames(data.names);
      setNextToken(data.next_token);
      setLoaded(true);
    } catch (error) {
      setError(getAuthErrorMessage(error));
    } finally {
      setLoading(false);
    }
  }

  return (
    <section>
      <h2>Storage blobs</h2>

      <button disabled={loading} onClick={() => loadBlobs()}>
        Load first page
      </button>

      {nextToken !== null && (
        <button
          disabled={loading}
          onClick={() => loadBlobs(nextToken)}
        >
          Next page
        </button>
      )}

      {loading && <p role="status">Loading blobs...</p>}
      {error && <p role="alert">{error}</p>}

      {loaded && !loading && names.length === 0 && (
        <p>No blobs on this page.</p>
      )}

      <ul>
        {names.map((name) => (
          <li key={name}>{name}</li>
        ))}
      </ul>
    </section>
  );
}
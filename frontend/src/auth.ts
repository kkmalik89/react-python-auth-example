import { PublicClientApplication } from "@azure/msal-browser";
import type { Configuration } from "@azure/msal-browser";
import { InteractionRequiredAuthError } from "@azure/msal-browser";
import type {  AccountInfo,  IPublicClientApplication} from "@azure/msal-browser";
import { AuthError } from "@azure/msal-browser";


const apiScope = import.meta.env.VITE_API_SCOPE;

if (!apiScope) {
  throw new Error("Set VITE_API_SCOPE and restart Vite.");
}

// export const loginRequest = { scopes: ["openid", "profile"], prompt: "select_account" };
export const loginRequest = {
  scopes: [
    "api://814aef2b-ad5d-4b93-b8b5-559c3dec14cb/.default",
  ],
  prompt: "select_account",
};
// export const loginRequest = { scopes: ["openid", "profile", apiScope], prompt: "select_account" };

export function createAuthConfig(clientId: string, tenantId: string): Configuration {
  const guid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
  if (!guid.test(clientId) || !guid.test(tenantId)) {
    throw new Error(
      "Set VITE_ENTRA_CLIENT_ID and VITE_ENTRA_TENANT_ID to valid IDs in .env.local, then restart the dev server.",
    );
  }

  return {
    auth: {
      clientId,
      authority: `https://login.microsoftonline.com/${tenantId}`,
      redirectUri: window.location.origin,
      postLogoutRedirectUri: window.location.origin,
    },
    cache: { cacheLocation: "sessionStorage" },
  };
}

export function createAuthClient() {
  return new PublicClientApplication(
    createAuthConfig(
      import.meta.env.VITE_ENTRA_CLIENT_ID ?? "",
      import.meta.env.VITE_ENTRA_TENANT_ID ?? "",
    ),
  );
}


export async function getApiAccessToken(
  instance: IPublicClientApplication,
  account: AccountInfo,
): Promise<string | null> {
  const scope = import.meta.env.VITE_API_SCOPE;

  if (!scope) {
    throw new Error("Set VITE_API_SCOPE and restart Vite.");
  }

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
}

export function getAuthErrorMessage(error: unknown): string {
  if (error instanceof AuthError) {
    if (error.errorMessage.includes("AADSTS50105")) {
      return "You are not assigned access to this application. Contact your administrator.";
    }

    if (
      error.errorCode === "timed_out" ||
      error.errorCode === "monitor_window_timeout"
    ) {
      return "Unable to complete authentication. Try signing in again. If this continues, contact your administrator.";
    }
  }

  return error instanceof Error ? error.message : String(error);
}
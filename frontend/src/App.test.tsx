import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { InteractionStatus } from "@azure/msal-browser";
import type { AccountInfo } from "@azure/msal-browser";
import { App } from "./App";
import { createAuthConfig, loginRequest } from "./auth";

const instance = vi.hoisted(() => ({
  getActiveAccount: vi.fn(),
  loginRedirect: vi.fn(),
  logoutRedirect: vi.fn(),
}));

const msal: {
  instance: typeof instance;
  accounts: AccountInfo[];
  inProgress: InteractionStatus;
} = {
  instance,
  accounts: [],
  inProgress: InteractionStatus.None,
};

vi.mock("@azure/msal-react", () => ({ useMsal: () => msal }));

const account: AccountInfo = {
  homeAccountId: "home-account",
  localAccountId: "local-account",
  environment: "login.microsoftonline.com",
  tenantId: "11111111-1111-1111-1111-111111111111",
  username: "test@example.com",
  name: "Test User",
  idTokenClaims: { oid: "22222222-2222-2222-2222-222222222222" },
};

beforeEach(() => {
  vi.resetAllMocks();
  msal.accounts = [];
  msal.inProgress = InteractionStatus.None;
});
afterEach(cleanup);

describe("authentication UI", () => {
  it("starts Entra sign-in with the backend default scope and account selection", async () => {
    render(<App />);
    fireEvent.click(screen.getByRole("button", { name: "Sign in" }));
    await waitFor(() => expect(msal.instance.loginRedirect).toHaveBeenCalledWith(loginRequest));
    expect(msal.instance.loginRedirect).toHaveBeenCalledWith({
      scopes: ["api://814aef2b-ad5d-4b93-b8b5-559c3dec14cb/.default"],
      prompt: "select_account",
    });
  });

  it("greets the active account and displays the oid claim, not localAccountId", () => {
    msal.instance.getActiveAccount.mockReturnValue(account);
    render(<App />);
    expect(screen.getByRole("heading", { level: 1 }).textContent).toBe("Hello Test User");
    expect(screen.getByText(account.idTokenClaims!.oid!)).toBeDefined();
    expect(screen.queryByText(account.localAccountId)).toBeNull();
  });

  it("uses the active account username when no display name is available", () => {
    msal.instance.getActiveAccount.mockReturnValue({ ...account, name: undefined });
    render(<App />);
    expect(screen.getByRole("heading", { level: 1 }).textContent).toBe("Hello test@example.com");
  });

  it("reports a missing object ID instead of inventing one", () => {
    msal.instance.getActiveAccount.mockReturnValue({ ...account, idTokenClaims: {} });
    render(<App />);
    expect(screen.getByRole("alert").textContent).toContain("does not contain an object ID");
  });

  it("disables sign-in while MSAL is processing authentication", () => {
    msal.inProgress = InteractionStatus.HandleRedirect;
    render(<App />);
    expect(screen.getByRole("button").hasAttribute("disabled")).toBe(true);
    expect(screen.getByRole("status")).toBeDefined();
  });

  it("shows sign-in failures and allows retry", async () => {
    msal.instance.loginRedirect.mockRejectedValue(new Error("Sign-in failed"));
    render(<App />);
    fireEvent.click(screen.getByRole("button"));
    expect((await screen.findByRole("alert")).textContent).toBe("Sign-in failed");
    expect(screen.getByRole("button").hasAttribute("disabled")).toBe(false);
  });

  it("signs out the displayed account and reports failures", async () => {
    msal.instance.getActiveAccount.mockReturnValue(account);
    msal.instance.logoutRedirect.mockRejectedValue(new Error("Sign-out failed"));
    render(<App />);
    fireEvent.click(screen.getByRole("button", { name: "Sign out" }));
    expect((await screen.findByRole("alert")).textContent).toBe("Sign-out failed");
    expect(msal.instance.logoutRedirect).toHaveBeenCalledWith({ account });
  });
});

describe("Entra configuration", () => {
  it("uses a tenant-specific authority and the application's origin", () => {
    const config = createAuthConfig(account.idTokenClaims!.oid!, account.tenantId);
    expect(config.auth.authority).toBe(`https://login.microsoftonline.com/${account.tenantId}`);
    expect(config.auth.redirectUri).toBe(window.location.origin);
    expect(config.auth.postLogoutRedirectUri).toBe(window.location.origin);
    expect(config.cache?.cacheLocation).toBe("sessionStorage");
  });

  it.each([["", ""], ["your-client-id", account.tenantId], [account.tenantId, "common"]])(
    "rejects missing or placeholder configuration (%s, %s)",
    (clientId, tenantId) => {
      expect(() => createAuthConfig(clientId, tenantId)).toThrow("VITE_ENTRA_CLIENT_ID");
    },
  );
});

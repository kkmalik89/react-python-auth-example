import { afterEach, expect, it, vi } from "vitest";
import { cleanup, render, screen } from "@testing-library/react";
import type { AccountInfo } from "@azure/msal-browser";
import { Profile } from "./Profile";

const account: AccountInfo = {
  homeAccountId: "test-home",
  localAccountId: "test-local",
  environment: "login.microsoftonline.com",
  tenantId: "signed-in-tenant",
  username: "test@example.com",
  name: "Test User",
  idTokenClaims: { oid: "test-object-id" },
};

afterEach(() => {
  cleanup();
  vi.unstubAllEnvs();
});

it("displays the signed-in tenant and configured frontend/backend details", () => {
  vi.stubEnv("VITE_ENTRA_CLIENT_ID", "frontend-client-id");
  vi.stubEnv("VITE_API_BASE_URL", "http://127.0.0.1:8000");
  vi.stubEnv("VITE_API_SCOPE", "api://backend-client-id/my-api-scope");
  render(<Profile account={account} />);
  for (const value of [
    "signed-in-tenant",
    "frontend-client-id",
    "http://127.0.0.1:8000",
    "api://backend-client-id/my-api-scope",
    "test-object-id",
  ]) {
    expect(screen.getByText(value)).toBeDefined();
  }
  expect(screen.getByRole("heading").textContent).toBe("Hello Test User");
});

it("explicitly reports missing application configuration", () => {
  vi.stubEnv("VITE_ENTRA_CLIENT_ID", "");
  vi.stubEnv("VITE_API_BASE_URL", "");
  vi.stubEnv("VITE_API_SCOPE", "");
  render(<Profile account={account} />);
  expect(screen.getAllByRole("alert")).toHaveLength(3);
  expect(screen.getByText("signed-in-tenant")).toBeDefined();
});

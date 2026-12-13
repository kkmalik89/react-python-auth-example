import { afterEach, beforeEach, expect, it, vi } from "vitest";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import type { AccountInfo } from "@azure/msal-browser";
import { AccessTokenViewer } from "./AccessTokenViewer";

const mocks = vi.hoisted(() => ({
  instance: {},
  getApiAccessToken: vi.fn(),
}));
vi.mock("@azure/msal-react", () => ({
  useMsal: () => ({ instance: mocks.instance }),
}));
vi.mock("./auth", () => ({ getApiAccessToken: mocks.getApiAccessToken }));

const account: AccountInfo = {
  homeAccountId: "test-home",
  localAccountId: "test-local",
  environment: "login.microsoftonline.com",
  tenantId: "test-tenant",
  username: "test@example.com",
};

beforeEach(() => vi.resetAllMocks());
afterEach(cleanup);

it("acquires only on click for the supplied account, and hides the token", async () => {
  mocks.getApiAccessToken.mockResolvedValue("fake-api-token");
  render(<AccessTokenViewer account={account} busy={false} />);
  expect(mocks.getApiAccessToken).not.toHaveBeenCalled();
  fireEvent.click(screen.getByRole("button", { name: "Show access token" }));
  expect(await screen.findByText("fake-api-token")).toBeDefined();
  expect(mocks.getApiAccessToken).toHaveBeenCalledWith(mocks.instance, account);
  fireEvent.click(screen.getByRole("button", { name: "Hide access token" }));
  expect(screen.queryByText("fake-api-token")).toBeNull();
});

it("shows errors and allows retry", async () => {
  mocks.getApiAccessToken.mockRejectedValue(new Error("Token acquisition failed"));
  render(<AccessTokenViewer account={account} busy={false} />);
  fireEvent.click(screen.getByRole("button"));
  expect((await screen.findByRole("alert")).textContent).toBe("Token acquisition failed");
  expect(screen.getByRole("button").hasAttribute("disabled")).toBe(false);
});

it("handles an authentication redirect without displaying a token", async () => {
  mocks.getApiAccessToken.mockResolvedValue(null);
  render(<AccessTokenViewer account={account} busy={false} />);
  fireEvent.click(screen.getByRole("button"));
  await waitFor(() => expect(screen.queryByRole("status")).toBeNull());
  expect(screen.queryByRole("alert")).toBeNull();
  expect(screen.queryByRole("button", { name: "Hide access token" })).toBeNull();
});

it("disables acquisition during authentication and clears a previously shown token", async () => {
  mocks.getApiAccessToken.mockResolvedValue("fake-api-token");
  const { rerender } = render(<AccessTokenViewer account={account} busy={false} />);
  fireEvent.click(screen.getByRole("button"));
  await screen.findByText("fake-api-token");
  rerender(<AccessTokenViewer account={account} busy />);
  expect(screen.queryByText("fake-api-token")).toBeNull();
  expect(screen.getByRole("button").hasAttribute("disabled")).toBe(true);
  rerender(<AccessTokenViewer account={account} busy={false} />);
  expect(screen.queryByText("fake-api-token")).toBeNull();
});

it("reports an empty token rather than showing a successful result", async () => {
  mocks.getApiAccessToken.mockResolvedValue("");
  render(<AccessTokenViewer account={account} busy={false} />);
  fireEvent.click(screen.getByRole("button"));
  expect((await screen.findByRole("alert")).textContent).toContain("empty access token");
});

it("copies the displayed token only after the copy button is clicked", async () => {
  const writeText = vi.fn().mockResolvedValue(undefined);
  const descriptor = Object.getOwnPropertyDescriptor(navigator, "clipboard");
  Object.defineProperty(navigator, "clipboard", {
    configurable: true,
    value: { writeText },
  });
  try {
    mocks.getApiAccessToken.mockResolvedValue("fake-api-token");
    render(<AccessTokenViewer account={account} busy={false} />);
    expect(screen.queryByRole("button", { name: "Copy access token" })).toBeNull();
    fireEvent.click(screen.getByRole("button", { name: "Show access token" }));
    await screen.findByText("fake-api-token");
    expect(writeText).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole("button", { name: "Copy access token" }));
    expect(await screen.findByText("Access token copied.")).toBeDefined();
    expect(writeText).toHaveBeenCalledWith("fake-api-token");
    fireEvent.click(screen.getByRole("button", { name: "Hide access token" }));
    expect(screen.queryByText("Access token copied.")).toBeNull();
  } finally {
    if (descriptor) Object.defineProperty(navigator, "clipboard", descriptor);
    else Reflect.deleteProperty(navigator, "clipboard");
  }
});

it("reports clipboard failures without claiming the token was copied", async () => {
  const descriptor = Object.getOwnPropertyDescriptor(navigator, "clipboard");
  Object.defineProperty(navigator, "clipboard", {
    configurable: true,
    value: { writeText: vi.fn().mockRejectedValue(new Error("Clipboard denied")) },
  });
  try {
    mocks.getApiAccessToken.mockResolvedValue("fake-api-token");
    render(<AccessTokenViewer account={account} busy={false} />);
    fireEvent.click(screen.getByRole("button", { name: "Show access token" }));
    await screen.findByText("fake-api-token");
    fireEvent.click(screen.getByRole("button", { name: "Copy access token" }));
    expect((await screen.findByRole("alert")).textContent).toBe("Clipboard denied");
    expect(screen.queryByText("Access token copied.")).toBeNull();
  } finally {
    if (descriptor) Object.defineProperty(navigator, "clipboard", descriptor);
    else Reflect.deleteProperty(navigator, "clipboard");
  }
});

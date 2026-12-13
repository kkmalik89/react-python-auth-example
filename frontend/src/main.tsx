import { StrictMode } from "react";
import { createRoot } from "react-dom/client";
import { MsalProvider } from "@azure/msal-react";
import { App } from "./App";
import { createAuthClient } from "./auth";
import "./styles.css";

const container = document.getElementById("root");
if (!container) throw new Error("Missing application root.");
const root = createRoot(container);
root.render(<main aria-live="polite">Starting...</main>);

async function start() {
  try {
    const instance = createAuthClient();
    await instance.initialize();
    const response = await instance.handleRedirectPromise();
    // First account default removal - Preserve the chosen account on reload
    //instance.setActiveAccount(response?.account ?? instance.getAllAccounts()[0] ?? null);
    if (response?.account) {
      instance.setActiveAccount(response.account);
    }

    root.render(
      <StrictMode>
        <MsalProvider instance={instance}>
          <App />
        </MsalProvider>
      </StrictMode>,
    );
  } catch (error) {
    root.render(
      <main>
        <h1>Unable to start authentication</h1>
        <p role="alert">{error instanceof Error ? error.message : String(error)}</p>
      </main>,
    );
  }
}

void start();

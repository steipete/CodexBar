---
summary: "Manus provider: browser session_id cookie auth for credit balance, monthly credits, and daily refresh tracking."
read_when:
  - Adding or modifying the Manus provider
  - Debugging Manus cookie imports or API responses
  - Adjusting Manus usage display or credit formatting
---

# Manus Provider

The Manus provider tracks credit usage on [manus.im](https://manus.im) via browser `session_id` cookie authentication.

## Features

- **Monthly credit gauge**: Shows Pro monthly credits used vs. plan total (`proMonthlyCredits` − `periodicCredits`).
- **Daily refresh gauge**: Shows daily refresh credits used vs. max refresh allotment, with reset timing.
- **Balance display**: Total credits available, shown as Balance in Settings and available to the menu bar Balance element.
- **Cookie auth**: Automatic browser cookie import (Safari, Chrome, Firefox) or manual cookie header.
- **Env var support**: `MANUS_SESSION_TOKEN` (raw token) or `MANUS_COOKIE` (full cookie header) for CLI/headless usage.

Monthly and daily credit counts remain visible as details in menus and CLI output. Only a supplied daily reset date
produces a reset clock; monthly renewal dates remain unavailable.

## Setup

1. Open **Settings → Providers**
2. Enable **Manus**
3. Log in to [manus.im](https://manus.im) in your browser
4. Cookie import happens automatically on the next refresh

### Manual cookie mode

1. In **Settings → Providers → Manus**, set Cookie source to **Manual**
2. Open your browser DevTools on `manus.im`, copy the `Cookie:` header from any API request (must contain `session_id=...`)
3. Paste the header into the cookie field in CodexBar

### Environment variables (CLI / headless)

- `MANUS_SESSION_TOKEN`: the raw `session_id` value.
- `MANUS_COOKIE`: a full cookie header; the provider extracts `session_id` from it.

On Linux, Auto and Web work with an environment session, a manual cookie or a selected cookie account.
Selecting an account clears ambient Manus credentials for that fetch. Off disables all three sources.

## How it works

A single API endpoint is fetched with a bearer token derived from the `session_id` cookie value:

- `POST https://api.manus.im/user.v1.UserService/GetAvailableCredits` — returns credit fields including `totalCredits`, `freeCredits`, `periodicCredits`, `proMonthlyCredits`, `refreshCredits`, `maxRefreshCredits`, `nextRefreshTime`, and `refreshInterval`.

Cookie domain: `manus.im`. The shared cookie broker reuses cached sessions, then visits browser profiles in order.
An HTTP 200 HTML login page rejects the current session just like HTTP 401 or 403. Rate limits (429) and server
errors (5xx) stop the refresh without discarding the session. Rejected sessions advance to the next candidate in the same refresh, followed by the environment token. Manual
mode uses only the supplied cookie or bare token; Off disables all sources, including the environment fallback.

The bundled plugin runs on QuickJS and JavaScriptCore and tolerates both a direct object and common envelope shapes (`data` / `result` / `response` / `availableCredits`). The selected credits object must contain at least one credit field; empty, error-only, and timing-only objects are rejected rather than surfacing a misleading zero-credit snapshot. Sparse responses and explicit zero balances remain valid.

## Token accounts

Manus supports multiple accounts via the standard token-account mechanism. Add entries to `~/.codexbar/config.json` (`tokenAccounts`) with the full `Cookie:` header (containing `session_id=...`), then switch between accounts from the menu.

## CLI

```bash
codexbar usage --provider manus --verbose
```

## Troubleshooting

### "No Manus session token provided"

Log in to [manus.im](https://manus.im) in a supported browser (Safari, Chrome, Firefox), then refresh CodexBar. Alternatively, set `MANUS_SESSION_TOKEN` or `MANUS_COOKIE`, or paste a cookie header in manual mode.

### "Invalid Manus session token"

Your session has expired or been revoked. Log out and back in to Manus, or paste a fresh `Cookie:` header in manual mode.

### "Response missing expected credits fields"

The API returned a 200 response that doesn't look like a credits payload (often an error object). Re-login to Manus; if it persists, the upstream response schema may have changed.

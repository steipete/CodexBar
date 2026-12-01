---
summary: "Raycast provider: OAuth sign-in for monthly AI credits, with a browser session as the fallback."
read_when:
  - Configuring Raycast AI credit tracking
  - Debugging Raycast OAuth sign-in, session cookies, or credits parsing
  - Explaining how CodexBar signs in to Raycast
---

# Raycast Provider

[Raycast](https://www.raycast.com) plans can include a monthly AI credit allowance. CodexBar uses the amounts reported for the current account. The in-app **Settings → Account** card shows remaining credits and the next renewal date.

Sign in with Raycast to read those credits. A browser session is the fallback when you are not signed in.

## Authentication

### Usage source

**Settings → Providers → Raycast → Usage source** chooses where credits come from:

- **Auto** (default): uses the signed-in Raycast account, and browser cookies when you are not signed in.
- **Raycast account:** uses only the sign-in. Without one, the fetch fails with `Raycast is not signed in. Sign in with Raycast in Settings → Providers → Raycast, or use browser cookies.`
- **Browser cookies:** uses only the browser session below, even when you are signed in.

The choice is stored as the provider's `source` in the CodexBar config file, so the app and the CLI share it. `codexbar config set-source --provider raycast --source oauth|web|auto` writes the same value, and `codexbar usage --provider raycast` follows it. `--source` on a single `codexbar usage` run overrides it.

### Sign in with Raycast

In **Settings → Providers → Raycast**, choose **Sign in with Raycast**. CodexBar opens the Raycast authorization page with PKCE and a loopback redirect on `127.0.0.1`. The same redirect URI, with no trailing slash, is used for the token exchange.

Tokens are stored in `~/.codexbar/raycast/oauth_creds.json` with mode `0600`. CodexBar does not put them in the Keychain. The app and the CLI share that file. Set `CODEXBAR_RAYCAST_OAUTH_CREDENTIALS_PATH` to use a different file.

Credits are read with:

```text
GET https://backend.raycast.com/api/v1/ai/credits
Authorization: Bearer …
```

Access tokens last 30 days. CodexBar refreshes one automatically a day before expiry. A refresh rotates the access token and the refresh token, and the next read uses the new pair. Auto tries the signed-in account first and falls back to the browser session only when the sign-in is missing or expired; rate limits, service errors, and malformed payloads are reported without falling back.

**Sign in again** replaces the saved account. **Sign out** deletes the file.

### Browser session

The cookie controls (**Cookie source**, its **Refresh** button, and **Cookie header**) appear only when a fetch can use cookies: with **Browser cookies**, or with **Auto** while you are not signed in. Choose a cookie source:

- **Automatic:** sign in to `www.raycast.com` in a supported browser. CodexBar follows the shared browser order and imports the host-only `__raycast_session` from Account settings, preferring it over a same-name `.raycast.com` cookie. Sibling hosts such as `backend.raycast.com` are excluded.
- **Manual:** paste a Cookie header into **Cookie header**. It stays pinned to that account with no browser fallback. CSRF is optional for this GET; labeled session-token accounts are unsupported.
- **Off:** disables cookie access. A signed-in Raycast account still works.

The cookie request is:

```text
GET https://www.raycast.com/frontend_api/current_user/ai_credits
Cookie: __raycast_session=…; csrf_token=…
```

Automatic mode tries the next session when a candidate lacks `__raycast_session` or returns HTTP 401. Permission failures, rate limits, service errors, and malformed payloads stop retries without rejecting the session. Do not send website cookies to `backend.raycast.com/api/v1/ai/credits`; that route expects the OAuth bearer token.

## Request contract

The OAuth source sends the bearer request above. The cookie fallback plugin uses `ctx.browser.sessions("www.raycast.com")`, keeping only `__raycast_session` and optional `csrf_token`. The host owns browser import and the domain-scoped cache; the plugin owns candidate rejection and the GET, including site `Origin` / `Referer` headers. A positive total maps to one primary meter with the remaining balance in `resetDescription`.

Settings omits the Version row because this provider does not detect the desktop app version.

## Data shown

| Field | Display |
| --- | --- |
| `remaining_balance_credits`, `total_balance_credits` | One **Credits** meter when the total is above zero. The title keeps the percent (`Credits 67% left`, or `33% used` when usage bars show used). The line under the bar is the remaining balance, `337.38 / 500 credits left`. |
| `next_credits_at` | The meter's standard reset line (`Resets in 25d 4h`, or an absolute `Resets …`). When there is no meter, the same date is the card note `Renews: …`. |
| `funding_subscription.tier` | Header plan label (`pro` → Pro, `pro_plus` → Pro+, `max` → Max) |

The meter requires both amounts and a positive total. Rollover balances can exceed the grant: `750 / 500 credits left` remains visible at 0% used, using the reported total as denominator. **Left** and **Total** rows appear only when there is no meter, including a zero total.

Top-up packages and the Show details breakdown (`GET /api/v1/ai/credits/details`) are not fetched yet.

## Limitations

- The website credits route is unofficial and can change without notice.
- BYOK, Bring Your Own Subscription, and local models do not count against these credits and are not shown here.

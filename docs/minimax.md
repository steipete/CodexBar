---
summary: "MiniMax provider data sources: Coding Plan tokens, browser cookies, and web-session parsing."
read_when:
  - Debugging MiniMax usage parsing
  - Updating MiniMax cookie handling or coding plan scraping
  - Adjusting MiniMax provider UI/menu behavior
---

# MiniMax provider

MiniMax supports Coding Plan API tokens or web sessions. Web-session mode uses MiniMax browser/session state and
falls back across the provider's supported web requests when needed.

## Data sources

1) **Coding Plan API token**
   - Set in Preferences → Providers → MiniMax (stored in `~/.codexbar/config.json`), `MINIMAX_CODING_API_KEY`,
     or `MINIMAX_API_KEY`.
   - A saved API key takes precedence over both environment variables. Without a saved key,
     `MINIMAX_CODING_API_KEY` wins over `MINIMAX_API_KEY` so a standard key cannot mask a coding-plan key.
   - Standard `sk-api-` keys cannot read Coding Plan quota. Settings keeps cookie controls available
     for these keys. A selected cookie account uses its own web session even when a Coding Plan key is set.
     Switch Cookie source to Automatic to use the key again without deleting the account.
   - Auto mode can fall back to the web/cookie path when API-token credentials are rejected or the global endpoint
     returns 404. Cancelling the China mainland retry stops the refresh instead.

2) **Cached/imported browser session** (automatic web path)
   - Uses CodexBar's standard cookie cache and browser import flow.
   - Automatic app refreshes can reimport a browser session after cached credentials expire. The shared browser gate
     permits only prompt-free background reads; manual refresh retains its single interactive-read allowance and denial cooldown.
   - Manual and Off never fall through to cached or automatically imported browser sessions. The CLI does not import browsers automatically.

3) **Browser cookie import** (automatic)
   - Uses provider metadata for browser order and MiniMax domain filters.
   - Chromium browser storage can supplement imported cookies with access-token context when available. Discovery
     follows the shared Chromium catalog, including Comet and Yandex, and only visits browsers with profile data.
     It tries localStorage first, then sessionStorage, then MiniMax-origin IndexedDB when earlier stores yield no
     tokens. Group IDs come from explicit ID fields, including `GroupID` in local storage and JWT claims.
     Group names and boolean flags are ignored. These raw-storage reads do not decrypt cookies or request Keychain access.

4) **Manual session cookie header** (optional web-path override)
   - Stored in `~/.codexbar/config.json` via Preferences → Providers → MiniMax (Cookie source → Manual).
   - Accepts a raw `Cookie:` header or a full "Copy as cURL" string.
   - In Auto, the app and CLI use `MINIMAX_COOKIE` or `MINIMAX_COOKIE_HEADER` before the browser cache.
     An expired environment cookie must be updated or unset to resume browser recovery. Manual uses only the saved
     header and Off ignores both variables. Supplied cookies also work on Linux without a browser.

## Requests
- Web sessions use the global host or China mainland host. China session discovery includes both `minimax.cn` and legacy `minimaxi.com` browser data; the current quota endpoint is tried before legacy endpoints. Cookie queries match the listed provider hosts exactly before Safe Storage access, excluding lookalike domains. Browser-storage diagnostics omit raw keys and values.
- Region picker in Providers settings toggles the host; environment overrides:
  - `MINIMAX_HOST=platform.minimaxi.com`
  - `MINIMAX_CODING_PLAN_URL=...` (full URL override)
  - `MINIMAX_REMAINS_URL=...` (full URL override)
- Security policy: endpoint overrides are only accepted when they use `https://`, omit userinfo, and do not contain encoded host delimiters. Custom HTTPS proxy/test domains continue to work for compatibility, but `http://` endpoints are rejected so cookies and authorization headers are not sent in cleartext.
- Strict provider-host mode: set `MINIMAX_REQUIRE_PROVIDER_ENDPOINT_OVERRIDES=true` to additionally reject custom proxy/test domains and only accept MiniMax-owned hosts under `minimax.io`, `minimaxi.com`, or `minimax.cn`.

Transport failures retain their URL error codes and MiniMax diagnostic descriptions, so offline, DNS, and connection
failures preserve existing usage and qualify for the normal startup retry policy regardless of system language.
Endpoint fallback, rejected-credential handling, and optional billing enrichment keep their existing behavior.

## Cookie capture (optional override)
- Open the Coding Plan page and DevTools → Network.
- Select the current China request to `/backend/account/token_plan/remains_percent`, or the legacy request to
  `/v1/api/openplatform/coding_plan/remains`.
- Copy the `Cookie` request header (or use “Copy as cURL” and paste the whole line).
- Paste into Preferences → Providers → MiniMax only if automatic import fails.

Raw cookie values containing text such as `-b` remain intact when a captured or cached header is normalized again.

The current China console reports used and total percentages for five-hour and weekly windows. CodexBar divides
used by total, including boosted totals above 100%, and retains the console's unlimited status. This mapping follows
the public client served by [the China usage console](https://platform.minimax.cn/console/usage); token API requests
and their region endpoints remain unchanged. An unlimited five-hour text window stays visible whether or not
the console supplies its start and end times.

## Snapshot mapping
- Primary usage, reset timing, and plan/tier are derived from Coding Plan response fields or page text.
- HTML clock-time resets retain the reported local hour when rolling into the next day after a daylight-saving gap.
- Unrepresentable integer fields and page durations are ignored without discarding otherwise usable usage percentages.
- Web-session billing history, when available, is mapped into the shared inline usage dashboard:
  - 30-day token trend.
  - Top model and top method breakdowns.
  - Summary rows for recent billing-history totals.

Billing history uses a positive creation timestamp, then the record date or consumption time. A short page alone
does not end pagination. If 200 pages (20,000 records) cannot establish the 30-day total, only quota is shown.

If the billing-history endpoint is unavailable but normal Coding Plan quota data is present, CodexBar still shows the
quota card and omits the chart instead of treating the whole provider as failed.

## Key files
- `Sources/CodexBarCore/Providers/MiniMax/MiniMaxUsageFetcher.swift`
- `Sources/CodexBarCore/Providers/MiniMax/MiniMaxProviderDescriptor.swift`
- `Sources/CodexBar/Providers/MiniMax/MiniMaxProviderImplementation.swift`

## CLI diagnose command

The generic `diagnose` command performs a real provider diagnostic invocation and emits a safe, redacted JSON export
for issue reporting and verification. MiniMax adds a provider-specific `details` block with safe usage metadata.

### Usage
```
codexbar diagnose --provider minimax --format json --pretty
```

### Output
- Structural diagnostic JSON with provider, source/source mode, auth summary, usage summary, fetch attempts, and error categories.
- Per-service quota percentages, used values, limits, remaining values, reset metadata, and unlimited state. These are
  the same non-secret values shown in the menu and help diagnose boosted quota denominators.
- All sensitive fields (API tokens, cookies, emails, auth headers) are redacted via `LogRedactor`.
- Errors are mapped to safe categories (`network`, `auth`, `api`, `parse`) with user-friendly descriptions.
- No raw API responses, raw error messages, tokens, cookies, emails, account IDs, org IDs, or billing history.

### What is excluded from output
- Raw API tokens (`sk-cp-*`, `sk-api-*`) and authorization headers
- Cookie header values
- Email addresses
- Account IDs, org IDs
- Raw error messages (replaced with safe category-based descriptions)
- Raw HTTP responses or request bodies
- Billing history details

### Exit codes
- `0`: Diagnostic completed successfully (even if provider auth is not configured)
- `1`: Unknown error or invalid arguments

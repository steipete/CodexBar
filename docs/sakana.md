---
summary: "Sakana AI provider: Sakana Code CLI/API-key authentication, 5-hour/weekly quota windows, and optional legacy Cookie support."
read_when:
  - Adding or modifying the Sakana AI provider
  - Debugging Sakana AI cookie import or quota parsing
  - Adjusting Sakana AI menu labels or reset window display
  - Debugging Sakana pay-as-you-go credit balance or usage-total parsing
---

# Sakana AI

[Sakana AI](https://sakana.ai) exposes the same quota endpoint used by Sakana Code's `/usage` command. CodexBar
can use it without browser cookies and shows 5-hour and weekly subscription usage, reset times, and the optional
pay-as-you-go credit balance.

## Setup without cookies

Run `sakana login` on Linux or an unsigned macOS Sakana Code build. CodexBar reads the API key from
`$SAKANA_HOME/credentials.json` (default `~/.sakana/credentials.json`) without modifying or copying it. `sakana login`
can use the browser or a pasted key (`sakana login --manual`); the resulting credential is an API key, not OAuth.

On signed macOS builds, Sakana Code stores its login in its own Keychain. When no API key or credential file is
available, CodexBar runs the installed `sakana` CLI in a bounded pseudo-terminal, sends `/usage`, and parses the
rendered quota panel. The CLI reads its own Keychain item; CodexBar never reads that item directly. The probe uses
a temporary `SAKANA_HOME` and working directory, disables auto-update, strips inherited `SAKANA_*` overrides
(including `SAKANA_API_KEY` and endpoint overrides such as `SAKANA_BASE_URL`), pins the official API base URL, and
does not create sessions in the user's Sakana data. Set `SAKANA_CLI_PATH` to override executable discovery.

Alternatively, get a key from [Sakana AI API Keys](https://console.sakana.ai/api-keys) and set `SAKANA_API_KEY` or
enter it in **Settings → Providers → Sakana AI → API key**. The field is optional when Sakana Code is signed in.

## Data sources

- **Auto** tries the configured API key (`api`), then the Sakana Code credential file (`cli`), then the CLI's own
  `/usage` panel when needed (`cli`), and finally a configured manual Cookie header (`web`). Missing or rejected
  credentials can fall through; other fetch errors are reported.
- **API** uses the key in CodexBar settings or `SAKANA_API_KEY`. **CLI** uses the key saved by `sakana login` or
  invokes the installed CLI for Keychain-backed logins. The direct API calls `GET https://api.sakana.ai/v1/usage`
  with bearer auth; neither path sends a browser cookie or starts a model conversation.
- **Web** uses a manual `Cookie:` header from `console.sakana.ai` to read `https://console.sakana.ai/billing`.
  It is a compatibility fallback. To use it, get the header from a signed-in billing-page request and paste it into
  **Settings → Providers → Sakana AI → Cookie header**, or set `SAKANA_COOKIE`. No browser import is performed.
- Stored source selection is honored by both the CLI and the macOS app. Use
  `codexbar config set-source --provider sakana --source web` (or `api`, `cli`, `auto`) to pin a source; with
  `web` pinned, a configured API key or CLI login does not run and the Cookie path is used alone.

API keys and Cookie headers entered in CodexBar settings are stored in the
[resolved config file](configuration.md#location), which CodexBar writes with `0600` permissions on macOS and Linux.

## Usage details

- The primary row shows the **5-hour quota** (300 minutes), and the secondary row shows the **weekly quota** (seven days).
  Each uses the reported percent and reset timestamp when present. The API shows these windows for subscription plans.
- The API reports a billing mode (e.g. `Subscription` or `Pay-as-you-go`). The legacy Web source parses the plan
  name and price label (e.g. `Standard $20/mo`) and the server-rendered reset dates in UTC.
- Token cost tracking (`supportsTokenCost: false`): unavailable. The quota API reports current limits, not historical usage or costs.
- Shared credits row (`supportsCredits: false`): unavailable; that path renders only `creditsHint` for Sakana. PAYG balance appears in **Extra usage** instead.
- Widget support: not currently available for Sakana AI.

## Pay-as-you-go credits

Prepaid PAYG credit is separate from subscription quotas. Enable **Settings → Advanced → Show optional credits and
extra usage** to show the balance from `/v1/usage`, when available. It is reported in micro-USD and displayed in USD.

The Web source fetches `GET https://console.sakana.ai/billing?tab=payAsYouGo` alongside the subscription request with
the same cookie. The default `/billing` HTML omits this tab. Turning the setting off skips the optional Web request
and immediately hides cached PAYG values in menu cards, without a refetch.

- **Credit balance**: parsed from the `<h2>Credit balance</h2>` card's adjacent `tabular-nums` amount.
- **Recent usage total**: parsed from the `Usage` chart header's `Total: $…` text, covering whatever date range is
  currently selected on the console (defaults to the last 30 days). React renders this text with `<!-- -->`
  hydration-boundary comments splitting the label from the amount; the parser strips those before reading the value.
- **Date range label**: the raw text of the "Usage date range" picker button (e.g. `Jun 02, 2026 - Jul 01, 2026`),
  kept only as context — CodexBar does not currently interpret it as start/end dates.

PAYG failures (network, non-200, wrong origin, empty body, or missing markup) omit those fields without failing subscription usage. Accounts with no purchased credit still return `$0.00`; absence generally indicates a failed request.

The `sakana.js` plugin uses `ctx.http.getWithOptional` on QuickJS and JavaScriptCore, with host-owned concurrency and cancellation on macOS/Linux. PAYG has a five-second request limit and no retry. Collection has a shared 200 ms budget from primary request start: slow primaries take only completed PAYG data; fast primaries can wait the remainder. Unfinished PAYG work is cancelled on collection, primary failure, or caller cancellation. Primary timeouts are clamped to 1–90 seconds within a sufficient overall fetch budget.

The **Extra usage** card shows `Balance: $X.XX` and optional `Usage: $X.XX` alongside quotas. PAYG is menu-only; menu-bar text uses quota windows, with **secondary metric** selecting weekly usage.

## CLI usage

```
codexbar usage --provider sakana
codexbar usage --provider sakana --source cli --format json   # saved Sakana Code key
codexbar usage --provider sakana --source api --format json   # configured API key / SAKANA_API_KEY
codexbar usage --provider sakana --source web                 # optional legacy Cookie header
```

`sakana-ai` is an alias for `sakana`. To store an API key for the CLI and app, pipe it privately into
`codexbar config set-api-key --provider sakana --stdin`.

## Errors

| Error | Meaning |
|-------|---------|
| No available fetch strategy | No configured credential is available for the selected source. |
| `authentication-expired` | The bearer key was rejected, or the legacy web session expired. API-source errors point at CodexBar Settings/`SAKANA_API_KEY`; CLI-source errors point at `sakana login`. |
| `api-failure` | The usage endpoint or billing page returned a non-`200` status not otherwise classified. |
| `parse-failure` | The usage response could not be parsed. |

## Related files

- `Sources/CodexBarCore/Providers/Sakana/`
  - `SakanaProviderDescriptor.swift` — provider metadata, fetch plan, CLI config
  - `SakanaSettingsReader.swift` — API key, CLI credential file, and Cookie header resolution
- `Sources/CodexBarCore/Resources/Plugins/sakana.js` — quota API and legacy billing parsing into generic usage/details
- `Sources/CodexBarCore/Plugins/ProviderPluginHTTPResponse.swift` — bounded optional GET collection
- `Sources/CodexBar/Providers/Shared/PluginCookieProviderImplementation.swift` — shared cookie field and availability
- `Sources/CodexBar/Menu/MenuCardView+Costs.swift` — live menu-card balance and usage section
- Dashboard: `https://console.sakana.ai/billing` (subscription tab), `https://console.sakana.ai/billing?tab=payAsYouGo`
  (pay-as-you-go tab)

---
summary: "Sakana AI provider: Sakana Code usage via API key, 5-hour/weekly quota windows, and optional legacy Cookie support."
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

Enable **Sakana AI** in Settings → Providers. Get a key from [Sakana AI API Keys](https://console.sakana.ai/api-keys)
and set `CODEXBAR_SAKANA_API_KEY` or paste it into **Sakana AI → API key**.

CodexBar never launches Sakana Code or reads its login file, Keychain item, or `SAKANA_API_KEY`.
Sakana Code can [save a custom provider’s key in the same slot](https://github.com/sakanaai/sakanacode/blob/40bd341bf70123ab376785fd4d17ac3bad3cbf61/core/src/login.rs#L88-L110).
Use a separate Sakana AI key in CodexBar even if you use a different provider in Sakana Code.

## Data sources

- **Auto** keeps an existing manual Cookie on Web. Without a Cookie, it uses the configured API key.
  A rejected credential stops the refresh to avoid switching accounts.
- **API** uses only the configured key. It calls `GET https://api.sakana.ai/v1/usage` with bearer auth, matching
  [Sakana Code's quota request](https://github.com/sakanaai/sakanacode/blob/40bd341bf70123ab376785fd4d17ac3bad3cbf61/core/src/providers.rs#L706-L727).
- **Web** uses a manual `Cookie:` header from `console.sakana.ai` to read `https://console.sakana.ai/billing`.
  Copy the header from a signed-in billing request into **Settings → Providers → Sakana AI → Cookie header**,
  or set `SAKANA_COOKIE`. There is no automatic browser import.

To pin a source for both the CLI and app, run `codexbar config set-source --provider sakana --source web`
(or use `api` or `auto`).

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
codexbar usage --provider sakana --source api --format json   # configured API key / CODEXBAR_SAKANA_API_KEY
codexbar usage --provider sakana --source web                 # optional legacy Cookie header
```

`sakana-ai` is an alias for `sakana`. To store an API key for the CLI and app, pipe it privately into
`codexbar config set-api-key --provider sakana --stdin`.

## Errors

| Error | Meaning |
|-------|---------|
| Check the usage source and sign-in details for Sakana AI. | Add an API key for API access or a Cookie header for Web. |
| `authentication-expired` | The bearer key was rejected, or the legacy web session expired. API-source errors point at CodexBar Settings/`CODEXBAR_SAKANA_API_KEY`. |
| `api-failure` | The usage endpoint or billing page returned a non-`200` status not otherwise classified. |
| `parse-failure` | The usage response could not be parsed. |

## Related files

- `Sources/CodexBarCore/Providers/Sakana/`
  - `SakanaProviderDescriptor.swift` — provider metadata, fetch plan, CLI config
  - `SakanaSettingsReader.swift` — API key and Cookie header resolution
- `Sources/CodexBarCore/Resources/Plugins/sakana-api.js` — Sakana Code quota API parsing
- `Sources/CodexBarCore/Resources/Plugins/sakana.js` — Web billing and PAYG parsing
- `Sources/CodexBarCore/Plugins/ProviderPluginHTTPResponse.swift` — bounded optional GET collection
- `Sources/CodexBar/Providers/Shared/PluginCookieProviderImplementation.swift` — shared cookie field and availability
- `Sources/CodexBar/Menu/MenuCardView+Costs.swift` — live menu-card balance and usage section
- Dashboard: `https://console.sakana.ai/billing` (subscription tab), `https://console.sakana.ai/billing?tab=payAsYouGo`
  (pay-as-you-go tab)

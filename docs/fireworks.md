---
summary: "Fireworks account discovery, personal Nexus quotas, and platform billing summaries."
read_when:
  - Adding or tweaking Fireworks spend parsing
  - Updating Fireworks API key or account slug handling
  - Documenting Fireworks provider behavior
---

# Fireworks provider

Use a [Nexus](https://nexus.fireworks.ai/home) key to track personal plan limits, or a
[Fireworks platform](https://app.fireworks.ai) key to track the last 30 days of rated spend.
The two products have [separate accounts and keys](https://docs.fireworks.ai/nexus/plans).

## Data sources

1. **API key** stored in `~/.codexbar/config.json` or supplied via `FIREWORKS_API_KEY` (legacy alias: `FIREWORKS_KEY`).
2. **Optional account slug** stored in `~/.codexbar/config.json` or supplied via `FIREWORKS_ACCOUNT_SLUG`.

CodexBar calls `GET https://api.fireworks.ai/v1/accounts` to list the accounts visible to the key. A single
account is selected automatically. CodexBar saves the slug for platform billing. When several accounts are visible, the
user must choose one in the app.fireworks.ai home account switcher or obtain it from `firectl whoami`, then enter
it in Settings. A configured slug remains useful for selecting among multiple accounts.

## Personal Nexus plans

Leave the account slug blank for automatic detection. For a coding-only account (`productivityOnly`),
CodexBar reads `GET /v1/accounts/{account}/nexusPlans` and selects a personal plan in the `ACTIVE` or
`CANCELING` state. It checks the current level (Pro, Max, or Ultra) and marks a Nexus Pass as a trial
only while `passEndTime` is in the future. The current period end is an expiry for a canceling plan
and a renewal for an active one. An explicitly saved slug keeps the platform billing fast path.
An empty billing summary also triggers Nexus detection for that slug.

For a personal plan, the provider requires a single unambiguous user from `GET /v1/accounts/{account}/users`.
It reads that seat's `nexusPlanUsage` resource and displays the five-hour session and trial or monthly
percentages with their reported reset dates. Outside a session only the longer window appears.
The [Fireworks API schema](https://docs.fireworks.ai/gateway.openapi.yaml) describes the
`gatewayNexusPlanUsage` windows. Their percentages don't specify a dollar balance.
Team and Enterprise accounts keep the billing path.

## Platform spend endpoint

- `GET https://api.fireworks.ai/v1/accounts/{account_slug}/billing/summary?startTime=...&endTime=...`
- Request headers: `Authorization: Bearer <api key>`, `Accept: application/json`
- The 30-day window is sent explicitly (`startTime`/`endTime` as ISO 8601); `granularity` is not requested.
- Response contains `lineItems` with rated `totalCost` entries (`currencyCode`, `units`, `nanos`).
- CodexBar sums `units + nanos / 1e9` across line items, using the first rated currency as the display currency
  and skipping rows in other currencies.

## Usage details

- The menu card shows the 30-day spend, e.g. `$0.53` under an "API spend" label, even when the optional
  local Cost summary setting is off.
- The platform billing summary only reports spend. It has no session or weekly quota.
- HTTP 401/403 surfaces an invalid-key message, 429 a rate-limit message.
- A 404 for a configured slug retries account discovery. An empty billing response is accepted only when the
  slug is present in the account listing, so a guessed or stale slug cannot look like a successful refresh.
- There is no balance display; the Fireworks web console (app.fireworks.ai → Settings/Billing) is the
  authoritative balance source.

## Plugin implementation

The bundled `fireworks.js` plugin is authoritative on QuickJS and JavaScriptCore. A listed platform account with no rated
line items returns `empty: true`, without inventing a quota or identity. Platform discovery returns the account-specific source
label and requests an `ACCOUNT_SLUG` update. The descriptor allows that plain setting only; secrets and other providers'
settings cannot be written through this result contract.

The app and CLI own saving the discovered slug. They check that the provider settings still match the fetch inputs,
preserve unrelated settings, and report the actual save outcome. If saving fails or the fetch is stale, successful
usage remains available with a diagnostic and the discovered slug is not installed in app state.

## Key files

- `Sources/CodexBarCore/Providers/Fireworks/FireworksProviderDescriptor.swift` (descriptor + fetch strategy)
- `Sources/CodexBarCore/Resources/Plugins/fireworks.js` (HTTP requests, discovery, Nexus quotas, and billing parser)
- `Sources/CodexBarCore/Providers/Fireworks/FireworksSettingsReader.swift` (env var resolution)
- `Sources/CodexBar/Providers/Fireworks/FireworksProviderImplementation.swift` (settings fields)
- `Sources/CodexBar/Providers/Fireworks/FireworksSettingsStore.swift` (SettingsStore extension)

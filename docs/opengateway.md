---
summary: "OpenGateway balance, model credits, key limits, and today's spend from the documented credits endpoint."
provider_id: opengateway
provider_name: OpenGateway
provider_source: API key balance, model credits, key status, spending limits, and today's spend from GET /v1/credits.
plugin_scope: Fixed-origin bearer GET for credits on both engines; estimated today spend from persisted balance changes when no daily limit is set.
read_when:
  - Configuring OpenGateway
  - Debugging OpenGateway usage or today's estimated spend
---

# OpenGateway

Enable **OpenGateway** in Settings → Providers and enter an OpenGateway API key, or set `OPENGATEWAY_API_KEY`
for the CLI. The key is saved in CodexBar's local config file; a configured key takes precedence over the
environment. CodexBar sends the key only to `https://apis.opengateway.ai` as `Authorization: Bearer …` and makes a
single read-only GET request.

Create or copy a key at [opengateway.ai/api-keys](https://opengateway.ai/api-keys). The credits endpoint bills
nothing and does not appear in usage or logs. A key suspended because the team ran out of balance still receives
HTTP 200 with `key.status` `suspended`; a disabled, deleted, or unknown key returns HTTP 401.

## Data source

The bundled [plugin](plugins.md) calls `GET https://apis.opengateway.ai/v1/credits` with
`retryPolicy: "transientIdempotent"`. The response is the team balance that owns the key:

- `balance` is the general balance, `credit_limit` is the postpaid credit line (`0` for prepaid teams), and
  `available_balance` is `balance + credit_limit`. OpenGateway documents `balance` and `available_balance` as
  negative while postpaid credit is in use, so CodexBar accepts those negative values; non-finite numbers and
  negative amounts in other fields fail parsing.
- `model_credits` lists unexpired model-specific credits soonest expiry first, with `models`, `remaining`, and
  `expires_at`; an empty array is valid.
- `key.status` is `active` or `suspended`, with an optional `suspension_reason`. `key.spending_limit` is `null` or
  an object with `enforcement` (`hard`, `soft`, or `none`), optional UTC `daily`, `weekly` (starting Monday), and
  `monthly` windows, and `as_of`. A window has `limit`, `spent`, `remaining`s optional and `resets_at`. CodexBar
  accepts only the object, currency `USD`, and the documented fields; any other shape fails parsing.

## Menu card

**Balance** section:

- **Balance** shows `available_balance`, the value used by the menu bar **Balance** token and its "Balance" label.
- **General balance** appears when `balance` differs from `available_balance`.
- **Credit line** appears when `credit_limit` is positive.
- **Model credits** appends one row per credit with its remaining USD amount and expiry date, and lists the covered
  models as the secondary value. Rows are capped so the card stays within CodexBar's 24-row detail limit.
- **Key status** shows `active` or `suspended`; **Suspension reason** appears when OpenGateway supplies one.

**Spend** section:

- **Spent today**, or **Estimated spend today** when there is no positive daily limit, shows today's USD value.
- **Daily limit**, **Weekly limit**, and **Monthly limit** appear for each window with a positive `limit` and show
  `spent of limit` with a progress bar. The same windows populate the primary daily, secondary weekly, and tertiary
  monthly quota bars using `ctx.pct` and the API's `resets_at` when present. Windows without a positive limit are
  skipped rather than shown as 0%.
- When the daily window has a positive limit, its budget is reported as the provider cost with period "Daily limit"
  and is available to menu bar **Spend** layout items and conditions through the **Extra usage** metric. Its reset
  falls back to the next UTC midnight only when the response omits `resets_at`.

## Today's spend

OpenGateway has no usage-history API. When the key has a positive daily spending limit, CodexBar uses that
window's `spent` as the exact today cost.

Without a positive daily limit, CodexBar estimates today's spend from `available_balance` changes kept in plugin
storage under `opengateway.today` as `{day, estimate, lastAvailable}`:

- The day key uses the host's local calendar date. A new day, missing state, or corrupt state resets the estimate to
  `0` with `lastAvailable = available_balance`.
- On the same day, a lower `available_balance` adds `lastAvailable - available_balance` to the estimate. A top-up
  raises `lastAvailable` without producing negative spend, and later spend is counted from the new balance. Every
  refresh stores the new `lastAvailable`.
- Storage read or write failures do not fail the provider; the in-memory estimate is still reported.

The estimated path emits `costUsage` with `estimatedCost` equal to `cost`, so CodexBar's **Cost today** shows
`Estimated: $…` and provenance is list-price estimate. The exact daily-limit path omits `estimatedCost` and
provenance is vendor-metered. Only today is emitted (`historyDays: 1`); the balance itself is always exact.

## Errors

HTTP 401 is reported as an expired key, 403 as permission denied, 429 as rate limited (the host's
`transientIdempotent` retry already honors `Retry-After`; no second retry hint is added), 5xx as a temporary
provider outage, and any other non-200 status as an API failure. Invalid JSON, another object or currency, or
unusable numbers, timestamps, key status, or model-credit fields fail parsing instead of reporting zero.

```sh
codexbar usage --provider opengateway --source api --json
```

Sources checked December 24, 2026:
- [Credits endpoint reference](https://opengateway.ai/docs/reference/endpoints/credits)
- [OpenGateway API keys](https://opengateway.ai/api-keys)

The monochrome icon follows the official [OpenGateway favicon](https://opengateway.ai/favicon.svg). Tests use the
documented credits schema with synthetic responses on QuickJS and JavaScriptCore; no authenticated OpenGateway
account was probed during implementation.

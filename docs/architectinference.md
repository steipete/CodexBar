---
summary: "Architect Inference account balance and today's settled receipt spend from the exchange API."
provider_id: architectinference
provider_name: Architect Inference
provider_source: Read-scope API key balance from the exchange balance endpoint and today's settled receipts from the receipts endpoint.
plugin_scope: Fixed-origin bearer GETs for balance and cursor-paged receipts on both engines; scans today's receipts only, with no storage watermarks.
read_when:
  - Configuring Architect Inference
  - Debugging Architect Inference balance or today's receipt spend
---

# Architect Inference

Enable **Architect Inference** in Settings → Providers and enter an Architect Inference API key, or set
`ARCHITECT_INFERENCE_API_KEY` (the alias `ARCHITECT_API_KEY` also works) for the CLI. The key is saved in CodexBar's
local config file; a configured key takes precedence over the environment. CodexBar sends the key only to
`https://router.inference.ai.exchange` as `Authorization: Bearer …` and makes read-only GET requests.

Create a read-scope key at [inference.ai.exchange/keys](https://inference.ai.exchange/keys). The provider is
balance-only: it shows the balance plus today's spend, and its menu bar metric is **Automatic** only.

## Data source

The bundled [plugin](plugins.md) calls two endpoints with `retryPolicy: "transientIdempotent"`:

- `GET /v1/exchange/balance` returns `available` (required) and optional `held`, `deposited`, `credited`, `spent`,
  and `withdrawn` balances. All present values must be finite numbers.
- `GET /v1/exchange/receipts?limit=500` returns `receipts`, `next_cursor`, `limit`, and `as_of`, newest first.
  Further pages pass `cursor=` with the URL-encoded `next_cursor` and keep `limit=500`.

A receipt has `created_at`, `settlement_status`, `buyer_charge_usd`, optional `reasoning_tokens`, and optional
`meters` (`uncached_input`, `cache_read`, `cache_write_short`, `cache_write_long`, `generation`). Timestamps carry
nine fractional digits; CodexBar truncates the fraction to milliseconds before parsing. Missing meters count as
zero. Unknown settlement statuses and malformed or negative charges, meters, or token counts fail parsing.

## Menu card

**Balance** section starts with **Balance** showing `available`, the value used by the menu bar **Balance** token
and its "Balance" label. **Held**, **Deposited**, **Credited**, **Spent**, and **Withdrawn** rows appear when the
response includes them. Since the provider is balance-only, the automatic menu bar metric shows the balance.

**Spend** section covers the host's local calendar day, from local midnight:

- Paid receipts are `settled` and `credited`; their `buyer_charge_usd` values add up to **Spent today**.
- **Receipts today** counts paid receipts plus final `released` receipts. `released` receipts contribute `$0`.
- `reserved` and `pending` receipts are not final: they are excluded from **Receipts today** and today's spend and
  are counted in **Pending receipts** when any exist.
- Scanning stops at the first receipt older than local midnight or when `next_cursor` is empty. At most 10 pages
  are read to stay inside the fetch deadline; if the page cap is reached before local midnight, **Receipt scan**
  shows `Partial (page limit)` so a lower total is not presented as complete.

Receipt history is scanned for today only (`historyDays: 1`); CodexBar does not backfill earlier days. No storage
watermark is kept, so pending receipts are picked up once they settle.

## Tokens and cost

`costUsage` always emits today's entry, even at `$0.00`, so **Cost today** shows a value instead of unavailable.
Token counts come from paid receipts only: `inputTokens` is the sum of `uncached_input`, `cache_read`,
`cache_write_short`, and `cache_write_long`; `cacheReadTokens` is `cache_read`; `cacheWriteTokens` is
`cache_write_short + cache_write_long`; `outputTokens` is `generation`; `reasoningTokens` is summed separately and
is not added to output tokens. `requests` is the count of paid receipts. Today's cost is exact vendor-metered
spend with no estimated cost.

## Errors

For either request, HTTP 401 is reported as an expired key, 403 as permission denied, 429 as rate limited (the
host's `transientIdempotent` retry already honors `Retry-After`; no second retry hint is added), 5xx as a temporary
provider outage, and any other non-200 status as an API failure. Invalid JSON or unusable receipt data fails parsing
instead of reporting a partial total as final.

```sh
codexbar usage --provider architectinference --source api --json
```

Sources checked December 24, 2026:
- [Architect](https://architect.co)
- [Architect Inference API keys](https://inference.ai.exchange/keys)

The monochrome icon follows the official [Architect favicon](https://architect.co/favicon/favicon.svg). Response
shapes were checked against live read-only balances and receipts, and tests use synthetic receipts covering
pagination, timestamp truncation, status filtering, and partial scans on QuickJS and JavaScriptCore.

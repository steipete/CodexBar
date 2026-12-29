---
summary: "RouterPlus API key prepaid balance, credited total, cumulative spend, and RouterPlus Pass usage."
provider_id: routerplus
provider_name: RouterPlus
provider_source: API key for the default-workspace USD balance, credited total, cumulative spend, and RouterPlus Pass usage.
plugin_scope: Fixed-origin GET of the default-workspace balance and spend, monthly Pass ledger or console Pass allowance, and recent Pass draws, on both engines.
read_when:
  - Configuring RouterPlus usage
  - Debugging RouterPlus usage responses
---

# RouterPlus

[RouterPlus](https://routerplus.com) is an LLM gateway and inference marketplace at `https://api.routerplus.com/v1`.
Enable RouterPlus in **Settings → Providers** and save an API key from
[API keys](https://app.routerplus.com/console/keys), or set `ROUTERPLUS_API_KEY` for the CLI. The provider is disabled
by default. The key uses CodexBar's existing local provider configuration.

```sh
export ROUTERPLUS_API_KEY='your RouterPlus API key'
codexbar usage --provider routerplus
```

The bundled plugin authenticates with `x-api-key` and sends one read-only request per refresh for the balance:

```text
GET https://api.routerplus.com/v1/usage
```

When a Pass source is configured, the plugin may add up to two read-only requests (the management-key activity
ledger and, if that fails, the console Pass page).

The [documented response](https://app.routerplus.com/docs/api-usage) reports the organization's USD ledger for a key in
the default workspace and default principal: `balance_usd`, `credited_usd`, and `spent_usd`. CodexBar shows
**Balance**, **Spent**, and **Credited** rows. It shows no meter: both totals cover the account's lifetime, so their
ratio is not a quota and must not trigger low-quota or depletion alerts.
`balance_usd` is the API's value (`credited_usd − spent_usd`), shown without recomputation. A key bound to an explicit
workspace or principal receives `null` for all three fields and fails with guidance to use a key from the default
workspace, unless Pass usage is available. The Pass meter uses `windowMinutes` 43,200 as the monthly window label and
the next renewal date as its reset.

### RouterPlus Pass

RouterPlus Pass bills allowed DeepSeek requests to a monthly allowance instead of prepaid credit. CodexBar reads
the Pass ledger in this order and shows a monthly **RouterPlus Pass** meter with **Usage**, **Limit**,
**Remaining**, and **Plan** rows:

1. **Management API key:** a read-scope key from
   [API keys](https://app.routerplus.com/console/keys) calls
   `GET https://api.routerplus.com/v1/activity?group_by=day&from=<period-start>&to=<today>&model=deepseek%2Fdeepseek-v4.1-flash-1214`.
   CodexBar prices `input_tokens`, `cached_input_tokens`, and `output_tokens` at the published Pass rates ($0.30
   input, $0.006 cached input, $1.20 output per 1M tokens) and sums the current Pass period. The key is stored in
   Settings or provided through `ROUTERPLUS_MANAGEMENT_KEY`.
2. **Console session cookie:** with a signed-in
   [RouterPlus console](https://app.routerplus.com/console/pass) Cookie header, CodexBar reads the exact Pass plan,
   allowance, usage, and renewal date from the server-rendered Billing page. The cookie is stored in Settings or
   provided through `ROUTERPLUS_SESSION_COOKIE`.
3. **Recent attempts fallback:** when neither source is configured or succeeds, CodexBar sums `inference_cost_usd`
   from Pass attempts in the 20 most recent attempts (`inference_cost_usd` with `cost_usd` at `0`; a Pass price
   snapshot id starts with `pass:`). The fallback is labelled **RouterPlus Pass (last 20)** with **Usage** and
   **Attempts** rows and has no monthly meter.

The Pass plan comes from the console page when available, otherwise from Settings or `ROUTERPLUS_PASS_PLAN`
(`pass` = $125, `plus` = $260, `max` = $1,500; defaults to `pass`). `ROUTERPLUS_PASS_ALLOWANCE_USD` overrides the
allowance for carried-over credit, and `ROUTERPLUS_PASS_RENEWAL_DAY` (1–31 UTC, default 1) sets the monthly period and
reset date. Settings changes apply on the next refresh.

The management-key activity endpoint is currently enabled only for US-served organizations, and its daily token totals
cannot separate credit-billed traffic on the same model (batch requests, paid tools, credit-only keys, routing policies,
or pay-as-you-go overflow), so it can overcount Pass usage in those cases. Prefer the console cookie when available or
set the Pass plan explicitly. The console Pass parser reads monthly usage, allowance, and the renewal or ending date; it
does not surface the first-24-hour 20% cap notice.

CodexBar does not infer reset dates, monthly allowances, or pace from the recent attempts. Only
`api.routerplus.com` serves API requests; `app.routerplus.com` is read only for the console Pass page. CodexBar
never calls completion endpoints.

This integration was checked against the documented response shapes, a live read of `GET /v1/usage` and
`GET /v1/activity`, and synthetic fixtures on both plugin engines; the signed-in console page parser has only been
fixture-tested.

Missing, non-numeric, negative (for credited or spent), or nonfinite amounts fail instead of appearing as zero. A
partial null response also fails. HTTP failures are classified without displaying the response body. Only
`api.routerplus.com` serves API requests and `app.routerplus.com` serves the console Pass page. CodexBar never calls
completion endpoints.

The monochrome icon uses the mark from RouterPlus's
[official wordmark](https://cdn.ploy.ai/a8b36ce4-92a1-4fb9-8c39-f876dcdbc872/user/2a21010b-routerplus-wordmark.svg);
the favicon accent is `#315CDA`, and the site palette also uses `#C4B5FD`.

## Regions and refused keys

Only organizations served by `api.routerplus.com` are supported. RouterPlus answers `403` with `wrong_region` for an
organization served elsewhere, for example by `api-in.routerplus.com`. CodexBar reports that limit and does not send
the key to a host named in an error. Any other `403`, such as an IP allowlist, an unverified email, or restricted usage,
points to the key and account restrictions in the RouterPlus console. See
[RouterPlus errors](https://app.routerplus.com/docs/errors).

## Operator

RouterPlus is operated by EVO HQ Inc, a Delaware corporation, and is in Y Combinator's Fall 2026 batch, per its
[about page](https://routerplus.com/about) and [YC profile](https://www.ycombinator.com/companies/routerplus). The
organization publishes [API usage docs](https://app.routerplus.com/docs/api-usage), an [error contract](https://app.routerplus.com/docs/errors),
a [data policy](https://app.routerplus.com/docs/data-policy), and a [security page](https://routerplus.com/security/).
Its [marketplace description](https://routerplus.com/about) says providers list models at their own prices and that it
does not resell shared or unauthorized accounts. That resale-authorization statement is the operator's own; no
independent authorization document was found. See [hosted relay eligibility](provider.md#hosted-relay-eligibility).

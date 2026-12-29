---
summary: "RouterPlus API key prepaid balance, credited total, cumulative spend, and recent RouterPlus Pass draws."
provider_id: routerplus
provider_name: RouterPlus
provider_source: API key for the default-workspace USD balance, credited total, and cumulative spend, plus recent RouterPlus Pass draws.
plugin_scope: Fixed-origin bearer GET of the default-workspace balance, spend, and recent Pass draws, without inferred quotas or reset dates, on both engines.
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

The bundled plugin sends one read-only bearer-authenticated request per refresh:

```text
GET https://api.routerplus.com/v1/usage
```

The [documented response](https://app.routerplus.com/docs/api-usage) reports the organization's USD ledger for a key in
the default workspace and default principal: `balance_usd`, `credited_usd`, and `spent_usd`. CodexBar shows
**Balance**, **Spent**, and **Credited** rows. It shows no meter: both totals cover the account's lifetime, so their
ratio is not a quota and must not trigger low-quota or depletion alerts.
`balance_usd` is the API's value (`credited_usd − spent_usd`), shown without recomputation. A key bound to an explicit
workspace or principal receives `null` for all three fields and fails with guidance to use a key from the default
workspace, unless recent Pass attempts are available.

### RouterPlus Pass

RouterPlus Pass bills allowed DeepSeek requests to a monthly allowance instead of prepaid credit. `GET /v1/usage`
returns only the 20 most recent attempts, and its Pass rows carry the allowance draw in
`inference_cost_usd` with `cost_usd` at `0`; a Pass price snapshot id starts with `pass:`. CodexBar sums those draws
and counts them in a **RouterPlus Pass (last 20)** section with **Usage** and **Attempts** rows. The section appears
when the response has Pass attempts.

RouterPlus documents no endpoint for the Pass tier, allowance balance, or renewal date; those remain in
[RouterPlus Billing](https://app.routerplus.com/console/billing). CodexBar therefore does not show a monthly meter,
remaining allowance, or reset date, and the total covers only the returned attempts, not the full billing month.
CodexBar does not infer reset dates, monthly allowances, or pace.

Missing, non-numeric, negative (for credited or spent), or nonfinite amounts fail instead of appearing as zero. A
partial null response also fails. HTTP failures are classified without displaying the response body. Only
`api.routerplus.com` is authorized for API requests. CodexBar never calls completion endpoints.

This integration was checked against the documented response shape and synthetic fixtures on both plugin engines; it
has not been verified against a live RouterPlus account.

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

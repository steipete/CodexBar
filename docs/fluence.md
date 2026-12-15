---
summary: "Fluence API plan allowance, key spending cap, prepaid balance, and 30-day UTC activity."
read_when:
  - Configuring Fluence API monitoring
  - Debugging Fluence scopes or usage diagnostics
provider_id: fluence
provider_name: Fluence
provider_source: API key → balance, plan meter and 30-day usage
provider_auth: apiKey
plugin_scope: Bearer GET /v1/key, /v1/account, and /v1/usage/summary on the hosted or configured HTTPS API; independent source diagnostics.
---

# Fluence

Enable **Fluence** in Settings → Providers and enter your API key, or set `FLUENCE_API_KEY` for the CLI.
Multiple labeled API keys are supported. One bearer key supplies all three sources; no management key or browser
cookies are needed. The dashboard opens [Fluence usage](https://inference.fluence.cloud/app/usage).

`FLUENCE_API_URL` optionally overrides the default `https://api.fluence.cloud/v1` base with an HTTPS URL or bare host.
The selected key is sent to that configured API origin. Include the API base path when your deployment needs it.

CodexBar makes only these read-only requests, each bounded by a four-second request timeout:

- `GET /v1/key` requires `inference`. It supplies the monthly plan allowance meter when a plan exists; otherwise
  a configured positive API-key spend cap supplies the meter. The plan's percentage is already a whole percent.
  Key limits and remaining amounts are USD, independent of the prepaid balance.
- `GET /v1/account` requires `account:read`. It supplies available prepaid balance and reported plan, bonus, and
  paid buckets. Monetary nano-USD fields are divided by one billion. Balance is shown only when reported.
- `GET /v1/usage/summary` requires `usage:read`. Its default last-30-day window includes the current UTC day.
  CodexBar shows input plus output tokens, requests, distinct reported models, cache savings, average TTFT,
  daily spend history, and available Today / This week / This month spend. Weeks begin Monday in UTC.
  Reasoning tokens are retained separately and are not added again to token totals. Per-model spend rows are
  omitted because the API does not supply per-model input/output splits.

Without an allowance or key-cap meter, available current-month activity supplies a pay-as-you-go spend summary
labeled **This month (Fluence)**. A rolling window cannot establish a full month on the 31st, so that monthly
summary is omitted when the beginning of the month is outside the source window.

Each source fails independently. Missing account scope shows **Requires account:read** beside unavailable balance;
missing usage scope shows **Requires usage:read** beside unavailable history. HTTP errors retain their status,
timeouts show **Request timed out**, transport errors show **Request failed**, and malformed payloads show
**Response was invalid**. Successful sources stay visible; unavailable data never becomes invented zero spend or
balance. If all three sources fail, the refresh reports an API failure. No status page is polled.

```bash
codexbar --provider fluence
codexbar -p fl
```

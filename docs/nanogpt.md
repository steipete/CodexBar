---
summary: "NanoGPT subscription input-token and image quotas plus pay-as-you-go credit balance."
provider_id: nanogpt
provider_name: NanoGPT
provider_source: Management token or inference API key for subscription quota windows; inference key additionally reads the pay-as-you-go balance.
plugin_scope: Fixed-origin bearer GET for subscription usage and best-effort POST for balance, with no inferred allowances or spend estimates.
read_when:
  - Configuring NanoGPT subscription limits or balance
  - Debugging NanoGPT usage responses
---

# NanoGPT

[NanoGPT](https://nano-gpt.com) is disabled by default. Add a management token or inference API key in
Settings → Providers → NanoGPT, or set `NANOGPT_API_KEY`. Only `https://nano-gpt.com` and
`https://api.nano-gpt.com` are authorized for API requests.

The bundled `nanogpt.ts` plugin reads subscription quotas with one rate-window model shared by both credential kinds:

- **Management token** (`sk-nano-mgmt-…`, Usage-only scope): sends `GET https://nano-gpt.com/api/management/v1/subscription/usage`.
  It cannot read the cash balance or call models.
- **Inference API key**: sends `GET https://api.nano-gpt.com/api/subscription/v1/usage` for the same quota shape plus
  subscription routing metadata, then a best-effort `POST https://api.nano-gpt.com/api/check-balance` for the USD and NANO
  balance. A failed balance request omits that section without discarding the quota result.

The response reports up to three configured quotas: `dailyInputTokens` (daily window), `weeklyInputTokens` (weekly window)
and `dailyImages` (daily window as an extra window). `percentUsed` is a fraction and is shown as a percentage; overage is
preserved. Null quotas are not invented. Each quota carries its own `resetAt`; `period.currentPeriodEnd` is shown as the
renewal date while the subscription is active or in its grace period. The subscription state (`active`, `grace`,
`inactive`) is shown as a detail row.

A quota object with `degraded: true` means the counters are temporarily unavailable; it is shown as an unavailable detail
row, its rate window is omitted, and it is never presented as zero usage. HTTP 401, 403, 429, 5xx and other non-200 responses are classified and never echo the response body.
A 403 with `insufficient_scope` explains that the management token needs the `usage:read` scope. Inference keys can
spend account balance; prefer a Usage-only management token where only quota monitoring is needed.

```sh
codexbar usage --provider nanogpt --source api --json
```

Sources checked December 15, 2026:
- [Management API reference](https://docs.nano-gpt.com/api-reference/management-api) — usage:read scope, subscription usage endpoint, error codes.
- [Subscription usage API](https://docs.nano-gpt.com/api-reference/endpoint/subscription-usage) — quota window fields, state, degraded semantics, resetAt.
- [Checking API key balance](https://docs.nano-gpt.com/api-reference/endpoint/check-balance) — `x-api-key` possessive balance response.

Quota parsing and failure classification were exercised through synthetic fixtures on both plugin engines, and the fetch
path was verified against a live subscription account with an inference API key. The balance request is optional and only runs when enough of
the host's 20-second fetch budget remains (up to 4 s); otherwise quota data is returned without the Balance section.

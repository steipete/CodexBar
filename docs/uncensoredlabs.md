---
summary: "UncensoredLabs prepaid credit balance, API key spend, and optional spend limit."
provider_id: uncensoredlabs
provider_name: UncensoredLabs
provider_source: API key for prepaid USD balance, in-flight reservations, and key spend or limit.
plugin_scope: Fixed-origin bearer GET of the current key's nanodollar credit balance, spend, and optional limit, without inferred quotas or reset dates, on both engines.
read_when:
  - Configuring UncensoredLabs usage
  - Debugging UncensoredLabs credit or key responses
---

# UncensoredLabs

[UncensoredLabs](https://uncensoredlabs.dev) provides an OpenAI-compatible inference API at
`https://uncensoredlabs.dev/v1` (see the [API documentation](https://uncensoredlabs.dev/docs)). Enable UncensoredLabs
in Settings → Providers and save an API key from [API keys](https://uncensoredlabs.dev/dashboard/keys), or set
`UNCENSOREDLABS_API_KEY` for the CLI. Manage prepaid credits on
[Billing](https://uncensoredlabs.dev/dashboard/billing). The provider is disabled by default and stores the key in
CodexBar's existing local provider configuration.

The bundled plugin sends one read-only bearer-authenticated request per refresh:

```text
GET https://uncensoredlabs.dev/v1/key
```

The endpoint returns both the account wallet balance and the current key's spend counters using exact integer
nanodollar strings (`1 USD = 1,000,000,000`) alongside floating-point `*_usd` display copies. CodexBar reads
`balance_nano`, `available_nano`, `reserved_nano`, `spent_nano`, `spend_limit_nano`, and `remaining_spend_limit_nano`.

- **Credits** shows **Balance** from `available_nano`, which already excludes in-flight reservations; CodexBar does not
  subtract `reserved_nano` a second time. When `reserved_nano` is non-zero, **Reserved** is shown beneath **Balance**.
- **API key** shows **Total usage** from `spent_nano`. When the key has a spend limit, **Remaining** and **Limit** are
  shown from `remaining_spend_limit_nano` and `spend_limit_nano` (`remaining_spend_limit_nano` already accounts for
  in-flight key holds), and a positive limit adds a **Limit** bar without an inferred reset date or monthly pace. An
  explicit zero-dollar limit stays visible as `$0.00` without a percentage bar; `null` indicates no spend cap.

Missing, malformed, negative, fractional, non-string, or out-of-range nanodollar values fail closed instead of
rendering as zero. A spend limit without a remaining amount, or the reverse, also fails. HTTP failures are classified
without displaying the response body. Only `https://uncensoredlabs.dev` is authorized for API requests, and CodexBar
never imports cookies or calls completion endpoints.

The monochrome icon uses the curly-braces mark from the UncensoredLabs
[site favicon](https://uncensoredlabs.dev/favicon.svg?v=braces-1) (Lucide `braces`, ISC license) in a `24×24` viewBox
with `currentColor` stroke; the source ink is `#080808` on `#F0EFEB`.

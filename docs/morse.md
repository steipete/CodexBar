---
summary: "Morse API key balance, spend limit, and remaining spend."
provider_id: morse
provider_name: Morse
provider_source: API key for the account's credit balance, or a limited key's remaining spend and limit.
plugin_scope: Fixed-origin bearer GET of the current key's micro-dollar balance or spend limit, without inferred quotas, on both engines.
read_when:
  - Configuring Morse usage
  - Debugging Morse key responses
---

# Morse

[Morse](https://trymorse.ai/inference) is a private, OpenAI-compatible inference API at
`https://inference.trymorse.ai/v1`. Enable Morse in Settings → Providers and save an API key from
[API keys](https://console.trymorse.ai/keys), or set `MORSE_API_KEY` for the CLI. The provider is disabled by
default. The key uses CodexBar's existing local provider configuration.

```sh
export MORSE_API_KEY='your Morse API key'
codexbar usage --provider morse
```

The bundled plugin sends one read-only bearer-authenticated request per refresh:

```text
GET https://inference.trymorse.ai/v1/key
```

The [documented response](https://trymorse.ai/inference/docs/api/key) describes the calling key. Money fields are
integer micro-dollars (1 USD = 1,000,000); the `*_credits` fields are display copies (1 credit = $0.01) and are not
read. The call is free and does not count toward the inference request rate; key reads have a separate account limit.

- A key without a spend limit returns `"spend_limit": null` and the account's prepaid balance as
  `account.balance_micros`. CodexBar shows it as **Balance**, retaining a negative amount when the account owes credits.
- A key with a spend limit does not read the account balance. It returns `spend_limit.limit_micros`,
  `spend_limit.spent_micros` for the current window, and `spend_remaining.micros`. The bar shows the spent share
  of the limit as `$spent / $limit`, with **Remaining** and **Limit** rows. When the limit resets daily, weekly, or
  monthly, `spend_limit.resets_at` is shown as the reset time; a limit that never resets shows none.

Missing, malformed, fractional, or nonfinite micro-dollar amounts fail instead of appearing as zero, as do negative
limit/spend/remaining amounts and responses with neither a balance nor a spend limit. A limited key must report
`spend_remaining.micros`; CodexBar does not infer a missing remaining amount. A zero-dollar limit keeps its Limit and Remaining amounts
without a percentage. HTTP failures are classified without displaying the response body. Only
`inference.trymorse.ai` is authorized for API requests. CodexBar never calls completion endpoints.

The plugin tests use synthetic fixtures of the documented response on both plugin engines; no live account is queried.

The monochrome icon uses the two-part mark from Morse's [site logo](https://trymorse.ai/brand/mark.svg); the brand
accent is `#44566B`.

## Operator

Morse is operated by Watermark Labs, Inc.

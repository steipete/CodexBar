---
summary: "Meshy API credit balance."
provider_id: meshy
provider_name: Meshy
provider_source: API key for available account or shared team credits from the official balance endpoint.
plugin_scope: Fixed-origin bearer GET for spendable credits, without inferred quotas or dollar conversions, on both engines.
read_when:
  - Configuring Meshy credits
  - Debugging Meshy account balance responses
---

# Meshy

[Meshy](https://www.meshy.ai) generates 3D assets. Enable Meshy in Settings → Providers and save a key from
[API keys](https://www.meshy.ai/developers/keys), or set `MESHY_API_KEY` and run `codexbar usage --provider meshy`.
The provider is disabled by default and uses CodexBar's existing local provider configuration.

Each refresh makes one free, read-only bearer-authenticated request:

```text
GET https://api.meshy.ai/openapi/v2/balance
```

The [official balance endpoint](https://docs.meshy.ai/en/api/v2/balance) returns the spendable integer credit balance
for the account or shared team pool associated with the API key. CodexBar displays only **Balance** and ignores
other fields, including the monthly and permanent credit breakdowns and reset timestamp. It does not infer a quota,
convert credits to money, or submit generation tasks. Missing or invalid balances fail rather than appearing as zero.

The v2 endpoint preserves the v1 balance response and avoids the [announced v1 retirement](https://docs.meshy.ai/en/api/migrate-to-v2)
on March 15, 2027.

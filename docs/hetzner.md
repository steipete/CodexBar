---
summary: "Month-to-date Hetzner inference spend for all listed tokens in a project."
provider_id: hetzner
provider_name: Hetzner
provider_source: Read-only project API token for total inference spend in the current UTC month.
plugin_scope: Fixed-origin bearer GETs for the project billing currency and all pages of inference token spending.
read_when:
  - Setting up Hetzner inference spend monitoring
  - Debugging Hetzner token consumption, currency, or pagination
---

# Hetzner

Enable **Hetzner** in **Settings → Providers**. In the Hetzner Console project that contains your
inference tokens, open **Security → API tokens** and generate a token with **Read** permission. Enter it in the
provider’s **Project API token** field. For the CLI, set `HETZNER_PROJECT_API_TOKEN` and run
`codexbar usage --provider hetzner`. Use the separate token from the Inference page to make inference requests.

CodexBar sums `usage.net` from all pages of
[`GET /inference_tokens`](https://docs.hetzner.cloud/reference/hetzner#tag/inference-tokens/list_inference_tokens)
at `api.hetzner.com`. It reads `pricing.currency` from
[`GET /pricing`](https://docs.hetzner.cloud/reference/cloud#tag/pricing/get_pricing) at `api.hetzner.cloud`
using the same project token.

The card shows month-to-date spend in the billing account’s currency, excluding VAT, for the current UTC
calendar month. The total covers all listed tokens. Tokens deleted during the month can still appear on the
invoice. The provider shows reported metered usage and requires a complete response before it publishes a total.

The monochrome icon uses the H from the [Hetzner mark in Simple Icons](https://simpleicons.org/?q=hetzner).

[Hetzner billing guide](https://docs.hetzner.com/ai/inference-api/billing/) ·
[Project API token setup](https://docs.hetzner.com/cloud/api/getting-started/generating-api-token/)

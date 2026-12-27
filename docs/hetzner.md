---
summary: "Estimated Hetzner inference invoice, combined API key caps, and current-month consumption."
provider_id: hetzner
provider_name: Hetzner
provider_source: Read-only project API token for a reconstructed inference invoice estimate and per-token caps.
plugin_scope: Fixed-origin bearer GETs for billing currency, inference token spend and caps, per-model usage, and a local estimate ledger.
read_when:
  - Setting up Hetzner inference spend monitoring
  - Debugging Hetzner token consumption, currency, pagination, or estimated invoice totals
---

# Hetzner

Enable **Hetzner** in **Settings → Providers**. In the Hetzner Console project that contains your
inference tokens, open **Security → API tokens** and generate a token with **Read** permission. Enter it in the
provider’s **Project API token** field. For the CLI, set `HETZNER_PROJECT_API_TOKEN` and run
`codexbar usage --provider hetzner`. Use the separate token from the Inference page to make inference requests.

CodexBar reads `pricing.currency` from
[`GET /pricing`](https://docs.hetzner.cloud/reference/cloud#tag/pricing/get_pricing) at `api.hetzner.cloud`,
then lists every page of
[`GET /inference_tokens`](https://docs.hetzner.cloud/reference/hetzner#tag/inference-tokens/list_inference_tokens)
at `api.hetzner.com` with the same project token. Each token contributes `usage.net` and an optional
`cost_cap.net`. When any listed token has a positive cap, the menu bar meter and Primary metric show
combined capped spend against the sum of those caps.

CodexBar also pages
[`GET /inference_tokens/{id}/models`](https://docs.hetzner.cloud/reference/hetzner#tag/inference-tokens/list_inference_token_models)
for every listed token, including tokens whose `usage.net` is zero. Hetzner rounds each invoice line
item (token × model × input, cached input, output, or hours) up to €0.01 / $0.01 excluding VAT. The
plugin applies that ceiling, then takes the higher of the rounded model total and the token’s metered
`usage.net` so subscription or model-less charges stay covered.

The card’s estimated invoice total is that rounded current-month inference amount plus any unbilled
inference carryover CodexBar has already stored. This is a locally reconstructed **project estimate**,
not Hetzner’s account invoice. Hetzner’s own invoice covers the whole account, not inference alone:
the billing system holds a bill until the account total exceeds €10 / $10, or until three months stay
at or under that minimum. Other products on the same account can already have triggered a bill, so
CodexBar cannot confirm actual invoice status. It reconstructs only inference spend for the configured
project token, treats €10.00 / $10.00 as meeting that reconstructed minimum, and cannot see unbilled
months from before the first successful refresh. Amounts exclude VAT. Tokens deleted during the month
can still appear on the invoice. Token-list failures still abort the refresh. If a later `/models`
request fails, CodexBar publishes the metered current-month spend and caps from the token list and
withholds the rounded invoice estimate.

The Automatic menu-bar metric shows the estimated invoice amount, while API key limit shows combined
cap usage as a percentage. The Balance menu-bar element stays unavailable because Hetzner reports
spend, not a remaining prepaid balance. If the local invoice ledger cannot be read or written,
CodexBar still publishes current-month spend and caps and marks carryover and estimate timing
unavailable. An installed user plugin whose ID is `hetzner` keeps that ID after upgrade.

Each project token stores its invoice ledger under its own hashed storage key so concurrent refreshes
for different projects cannot overwrite each other. The bundled provider keeps its ledger in
`plugin-storage/bundled-hetzner.json`, separate from an installed user plugin's `plugin-storage/hetzner.json`.

The monochrome icon uses the H from the [Hetzner mark in Simple Icons](https://simpleicons.org/?q=hetzner).

[Hetzner billing guide](https://docs.hetzner.com/ai/inference-api/billing/) ·
[Project API token setup](https://docs.hetzner.com/cloud/api/getting-started/generating-api-token/)

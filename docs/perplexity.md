---
summary: "Perplexity provider: browser cookie setup, credits API, recurring/bonus/purchased credit display."
read_when:
  - Configuring Perplexity usage
  - Debugging Perplexity browser cookie import or manual session tokens
  - Adjusting Perplexity credit display
---

# Perplexity Provider

CodexBar reads Perplexity account credit data with a Perplexity web session cookie. It does not use a Perplexity API
key and does not support token-cost history.

## Setup

1. Open **Settings -> Providers**.
2. Enable **Perplexity**.
3. Sign in to [perplexity.ai](https://www.perplexity.ai/) in a supported browser.
4. Leave Cookie source on **Automatic**, or switch to **Manual** and paste a full `Cookie:` header or a bare
   Perplexity session-token value.

Manual mode accepts these session cookie names:

- `__Secure-authjs.session-token`
- `authjs.session-token`
- `__Secure-next-auth.session-token`
- `next-auth.session-token`

You can also provide credentials through the environment:

```bash
export PERPLEXITY_SESSION_TOKEN="..."
export PERPLEXITY_COOKIE="__Secure-next-auth.session-token=..."
```

## Data Source

CodexBar requests:

- `GET https://www.perplexity.ai/rest/billing/credits?version=2.18&source=default`
- After a successful consumer response, `GET https://www.perplexity.ai/rest/billing/quota/transparent-allowances?version=2.18&source=default`
  (optional, at most five seconds within the refresh budget).

The request sends the resolved Perplexity session cookie, `Origin: https://www.perplexity.ai`, and
`Referer: https://www.perplexity.ai/account/usage`.

For API-platform accounts without consumer usage-based billing, `/rest/billing/credits` returns HTTP 404 with
`detail.error_code = "no_ubb_customer"`. On that structured response, CodexBar resolves console-origin cookies for
`console.perplexity.ai` (including applicable `.perplexity.ai` parent-domain cookies, while excluding sibling
host-only cookies, legacy consumer caches, and pinned manual headers) and requests:

- `GET https://console.perplexity.ai/rest/pplx-api/v2/groups?version=2.18&source=default`
- `GET https://console.perplexity.ai/rest/pplx-api/v2/groups/{api_org_id}?version=2.18&source=default`

Each API organization's `customerInfo.balance` is shown separately as a USD balance under **API balance** (default
organization first, never summed across organizations). Pending amounts and total spend remain omitted until their
semantics and period are confirmed. Manual cookie headers remain scoped to `www.perplexity.ai`, so reading API
Console balances requires **Automatic** browser cookie mode where supported. A refresh supports up to 24 organizations
within a 60-second budget; a larger list reports an error rather than displaying incomplete balances.

Automatic mode tries any cached Perplexity cookie first, then imports browser cookies, then falls back to environment
variables. Browser-imported cookies are cached and invalid cached cookies are cleared after a rejected request.
The bundled JavaScript provider owns fetching and credit parsing on QuickJS and JavaScriptCore. It retries the four
supported cookie names for a bare token, assembles numbered session-cookie chunks, and advances through browser
profiles after rejected credentials. Manual mode stays exclusive and never falls back to an environment token.

## Display

- **Credits**: recurring account credits when Perplexity reports them.
- **Bonus credits**: promotional or bonus credits.
- **Purchased**: on-demand purchased credits.
- **Perplexity for Engineering**: free usage (`used_cents` / `limit_cents` for `perplexity_for_eng`),
  separate from paid credits. Missing or invalid allowances do not affect the other balances.
- **Organization**: organization pool credits, shown when the API reports `org_pool_draws_cents` or
  `org_user_cap_cents`. Used is `org_pool_draws_cents`; available is the part of `balance_cents` not covered by the
  member's own credits, or zero when `is_org_pool_depleted` is true. The member's cap is not counted as available.
- **Renewal**: recurring credits use the renewal timestamp when the API returns one.

The menu-bar percent picker can explicitly show **Credits** or **Bonus credits**, including when the API reports no duration. These choices use the actual credit pools without inventing a session or weekly cadence. Automatic keeps the existing recurring → purchased → bonus consumption order, then falls back to org credits.

When an org pool is reported, **Organization** is also available as a named percent window. With window labels enabled,
Auto identifies that pool as **Organization**.

Purchased, bonus, and org credits do not reset, so their balances remain details in menus and CLI output. Layout reset-time tokens require an actual reset date for credit-detail windows; amounts never stand in for a reset clock.

Large finite credit counts retain their whole-number descriptions; nonfinite aggregate counts omit the description.

## CLI Usage

```bash
codexbar usage --provider perplexity --verbose
```

On Linux, configure a manual Cookie header with `codexbar config set-cookie --provider perplexity --stdin`,
or supply `PERPLEXITY_COOKIE` or `PERPLEXITY_SESSION_TOKEN`. Both `usage` and `serve` use these sessions
without browser import. Cookie source **Off** continues to disable cookie fetching.

## Troubleshooting

### "Perplexity session token is missing"

Sign in to [perplexity.ai](https://www.perplexity.ai/) and refresh CodexBar, or paste a fresh cookie/session token in
manual mode.

### "Perplexity session token is invalid or expired"

Log out and back in to Perplexity. If manual mode is enabled, paste a new `Cookie:` header or session-token value.

### Credits do not appear

Open [Perplexity account usage](https://www.perplexity.ai/account/usage) in the same browser profile and confirm the
account has visible credit data.

## Related Files

- `Sources/CodexBarCore/Providers/Perplexity/PerplexityProviderDescriptor.swift`
- `Sources/CodexBarCore/Resources/Plugins/perplexity.js`
- `Sources/CodexBarCore/Plugins/ProviderPluginCookieBroker.swift`
- `Sources/CodexBarCore/Providers/Perplexity/PerplexityCookieHeader.swift`
- `Sources/CodexBar/Providers/Shared/PluginCookieProviderImplementation.swift`

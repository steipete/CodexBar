---
summary: "Proton Lumo remaining API credit balance from the Lumo Code file login or a manual AUTH cookie."
provider_id: lumo
provider_name: Proton Lumo
provider_auth: cli
provider_source: Remaining Lumo API credit balance from the read-only Lumo Code file login or a manual AUTH cookie.
read_when:
  - Setting up Proton Lumo
  - Checking a missing or rejected Lumo session
---

# Proton Lumo

Proton Lumo shows the remaining **Lumo API credit** balance, the same balance as the Lumo API dashboard.
Enable **Proton Lumo** in Settings → Providers, or run `codexbar usage --provider lumo`. The provider is off by
default. The aliases `proton-lumo` and `lumo-code` also work.

Lumo reports only the remaining balance. CodexBar does not infer a credit limit, percentage, or reset date, and it
never uses the auto top-up spending limit as a denominator.

## Credentials

CodexBar uses one of two sessions, in this order:

1. **Manual cookie.** Copy the single `AUTH-<UID>=<value>` cookie from `lumo.proton.me` and set it as the Lumo
   `cookieHeader` in the CodexBar config (or `LUMO_COOKIE` in the environment). Only that single cookie is accepted;
   general Cookie headers and refresh cookies are rejected. An invalid manual cookie fails the refresh instead of
   falling back to the file login.
2. **Lumo Code file login.** When Lumo Code stores its login in files, CodexBar reads `$LUMO_HOME` (an absolute path)
   or `~/.lumo/`. It requires `account.json` with `store: "file"`, `api_url: "https://lumo.proton.me/api"`, and
   `client_id` of `linux-lumo-cli` or `macos-lumo-cli`, then reads only `tokens.uid` and `tokens.access_token` from
   `credentials.json`.

The file read is local and read-only. CodexBar never reads or stores the machine API key, the refresh token, or the
conversation encryption key, never starts a login flow, and never copies the session into its config. If the session
expires, sign in to Lumo Code again or paste a current cookie.

## Request

CodexBar sends one `GET https://lumo.proton.me/api/payments/v5/products/lumo-credit` with
`Accept: application/vnd.protonmail.v1+json` and `x-pm-uid`. The Lumo Code login adds
`Authorization: Bearer <access token>` and `x-pm-appversion: <client_id>@0.6.7`; the cookie adds
`Cookie: AUTH-<UID>=<value>` and `x-pm-appversion: web-lumo@2.1.2.0`. Redirects are refused. A 401, 403, redirect, or
redirect to another URL asks you to reconnect; 429 reports rate limiting with `Retry-After`. The response must be at
most 64 KiB with `Code` 1000 and a numeric string `Balance`.

## Implementation

- `Sources/CodexBarCore/Providers/Lumo/LumoSession.swift` resolves and validates the session.
- `Sources/CodexBarCore/Providers/Lumo/LumoUsageFetcher.swift` sends the request and maps the balance.
- `Sources/CodexBarCore/Providers/Lumo/LumoProviderDescriptor.swift` owns metadata and source selection.

The session validation and balance client are ported from [L-K-M/LLimit](https://github.com/L-K-M/LLimit), which is
released under the Unlicense.

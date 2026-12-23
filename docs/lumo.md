---
summary: "Proton Lumo remaining API credit balance from the Lumo Code file login or a manual AUTH cookie."
provider_id: lumo
provider_name: Proton Lumo
provider_auth: cli
provider_source: Remaining Lumo API credit balance from the read-only Lumo Code file login or a manual AUTH cookie.
plugin_scope: One dashboard GET with a Lumo Code file session or a single manual AUTH cookie. Lumo Code owns renewal.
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

Both `auto` and `web` use direct HTTPS on macOS and Linux. No browser import or Keychain access is required.

1. **Manual cookie.** Supply just the `AUTH-<UID>=<value>` cookie from `lumo.proton.me` via `LUMO_COOKIE` or the
   Lumo provider's `cookieHeader`. To save it, pipe the single cookie privately into
   `codexbar config set-cookie --provider lumo --stdin`. This stores it in your CodexBar config. Treat it as a password.
   A malformed override or a header containing other cookies stops the refresh. Remove it to use a file login.
2. **Lumo Code file login.** Without an override, CodexBar checks the absolute `LUMO_HOME` directory or
   `~/.lumo`. [Lumo Code](https://developer.proton.me/lumo-code/guides/sign-in-and-plans) normally uses files on
   Linux and Keychain on macOS. For a Keychain login, use the manual cookie. An inference API key cannot substitute
   for either session.

The file reader requires `account.json` to specify the file store, the production Lumo API and a supported macOS
or Linux client. It decodes only `tokens.uid` and `tokens.access_token` from `credentials.json`. CodexBar never
writes the CLI files, saves the file login, runs the CLI, or uses its refresh token, API key or encryption key.

## Troubleshooting

- **Expired session (401).** Run `lumo keys` to let Lumo Code renew its session, or `lumo login` if sign-in is
  required. For a manual session, replace the cookie. The CLI [renews proactively](https://github.com/ProtonLumo/lumo-code/blob/ad85b8c867f985b957845558e43a86e49087967b/crates/lumo-cli/src/account.rs#L22-L49)
  after 20 minutes at startup and after five minutes for key commands. The saved tokens have no fixed expiry field.
- **Access denied (403).** Check whether the account can view the API balance in Lumo. An organization may manage billing.
- **Client version rejected (Proton code 5003 or HTTP 505).** Update CodexBar. The dashboard can retire a client
  version independently of your login. CodexBar sends the file's client ID with version `0.6.8` or
  `web-lumo@2.1.2.4` for a cookie. The CLI login files do not include the installed version.
- **Rate limited (429).** CodexBar retries once for a requested delay of up to ten seconds. For longer waits it
  shows the delay and skips the immediate retry.

## Data source

The bundled [plugin](plugins.md) requests
`GET https://lumo.proton.me/api/payments/v5/products/lumo-credit` with the session UID and either a bearer
token or the single cookie. Redirects are blocked and the response is limited to 64 KiB.

Proton's [web client](https://github.com/ProtonMail/WebClients/blob/5a3351530e61bd90be28f9da744ed2ebea77c5d8/packages/payments/core/api/lumoCredit.ts)
and [fixture](https://github.com/ProtonMail/WebClients/blob/5a3351530e61bd90be28f9da744ed2ebea77c5d8/packages/payments/testing/lumo-credit.ts)
confirm a numeric-string `Balance` and success code `1000`. This dashboard endpoint is absent from the
[public API reference](https://developer.proton.me/lumo-api/reference) and may change. Verification used
public client code and synthetic responses only.

Session validation and balance handling are adapted from [L-K-M/LLimit](https://github.com/L-K-M/LLimit)
under the [Unlicense](https://github.com/L-K-M/LLimit/blob/a3cad91737c1666d81da34a80c853379c7417f6e/LICENSE).

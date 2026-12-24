---
summary: "Doubao provider notes: arkcli plan usage, API-key auth, and Volcengine Ark request limits."
read_when:
  - Adding or modifying the Doubao provider
  - Debugging Doubao API-key setup
  - Explaining Doubao usage display
---

# Doubao Provider

Doubao reads Coding Plan and Agent Plan quota windows from the official `arkcli` CLI. Existing Volcengine AK/SK credentials and Ark API-key request-limit probes remain supported.

## Setup
1. Enable **Doubao** in Settings → Providers.
2. Install `arkcli`, then run `arkcli auth login`.
3. Refresh provider usage. CodexBar resolves `arkcli` through `ARKCLI_PATH`, the login-shell/host `PATH`, and standard install locations.

To keep using API credentials instead, paste an API key or AK/SK pair in provider settings. Environment variables `ARK_API_KEY`, `VOLCENGINE_API_KEY`, and `DOUBAO_API_KEY` remain supported.

Keep the Volcengine access key and secret together. If you previously split the pair between settings and
environment variables, save both in settings or clear both fields and set both variables together. With only
one saved half, Auto and API stop before contacting Ark or starting an ambient arkcli session.

### Multiple Ark API keys

Use **Doubao API-key accounts** in Settings → Providers → Doubao to save labeled Ark API keys. The shared account
switcher selects the active account, and the account view can show each saved key's usage. Each saved account uses
the API route; CLI account selection also overrides a saved CLI source preference. Removing all saved accounts
restores the existing single-account behavior without changing stored source preferences or provider-wide credentials.

For CLI usage, select a saved account with `codexbar usage --provider doubao --account <label>` or fetch all saved
keys with `codexbar usage --provider doubao --all-accounts`. Selected keys are isolated from provider-wide and
environment API keys, AK/SK pairs, and the ambient arkcli session; a failed key never falls back to another account.

These entries accept Ark API keys only. Multiple AK/SK pairs and arkcli SSO profiles are not supported by this
account editor. API keys expose the existing Coding Plan request-limit probe, not the richer arkcli/AK-SK plan
windows; valid keys without reliable request-limit headers still show limits as unavailable.

## Behavior
- The app and CLI use the same saved `source` setting (`auto`, `cli`, or `api`) unless a saved account takes priority.
- Auto mode honors configured API credentials first so an ambient arkcli SSO session cannot silently switch accounts. Without configured credentials, it uses `arkcli usage plan --format json`.
- Expired Ark SSO sessions show login guidance. Run `arkcli auth login volc-sso` for Volcengine SSO, then refresh. Usage polls set `ARKCLI_NO_UPDATE_NOTIFIER=1`.
- CLI mode uses only `arkcli`; API mode uses only configured AK/SK or Ark API-key credentials.
- `arkcli` output provides distinct personal and team Coding Plan and Agent Plan 5-hour, weekly, and monthly windows when those subscriptions are present.
- When no personal Coding Plan windows are present, menu bar percentages, saved quota lanes and Burn Down
  widgets use personal Agent Plan windows. Highest usage keeps Doubao eligible until all those windows
  are exhausted. Team quotas stay separate.
- The menu bar icon uses personal Agent Plan 5-hour and weekly quotas when the corresponding Coding Plan lanes are absent. Coding Plan lanes keep priority; named Agent Plan windows remain separate in the card.
- Volcengine AK/SK mode checks Coding Plan and Agent Plan independently, so accounts subscribed to both show both sets of windows. When a configured pair fails, CodexBar reports that error without trying an Ark API key from the environment.
- Ark API-key endpoint: `POST https://ark.cn-beijing.volces.com/api/coding/v3/chat/completions`
- Probe model: `ark-code-latest`, the [Coding Plan model alias](https://www.volcengine.com/docs/82379/1925114) that follows the model selected in the Volcengine console. Retired individual model IDs are not retried.
- Reads `x-ratelimit-remaining-requests`, `x-ratelimit-limit-requests`, and `x-ratelimit-reset-requests` when returned. Reset durations can include milliseconds and fractional seconds.
- If the key is valid but rate-limit headers are missing, CodexBar shows the key as active and links to the dashboard for details.
- Agent Plan bearer keys for `/api/plan/v3/chat/completions` are not part of the arkcli usage path; see issue #1835.

## Community balance plugin

For account balances, @dreameta maintains the MIT-licensed [codexbar-volc-plugin](https://github.com/dreameta/codexbar-volc-plugin)
as a separately installed user plugin. It reads Agent Plan windows with `GetAFPUsage` and available, cash, and arrears
balances with Billing Center's `QueryBalanceAcct`. The project documents testing with a personal Agent Plan in
`cn-beijing` and requires separate billing and Ark read permissions (`BillingCenterReadOnlyAccess` and
`ArkReadOnlyAccess`, or narrower policies for those actions).

The community plugin owns its JavaScript AK/SK signing implementation and financial-field parsing. It is not bundled
with CodexBar; the built-in provider continues to track plan usage through arkcli or its existing signed AK/SK route.

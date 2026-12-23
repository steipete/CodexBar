---
summary: "Muse Code authentication, subscription windows, and local token history."
read_when:
  - Configuring Muse Code in CodexBar
  - Debugging Muse Code login or subscription usage errors
---

# Muse Code

CodexBar shows Muse Code subscription usage and estimates the API-equivalent spend of model turns recorded in the Muse CLI session logs. It prices known models using [Meta's rates](https://dev.meta.ai/docs/pricing-rate-limits) and keeps unpriced requests in the token totals.

Published token rates cover Wonder 1.0, Spark 1.1–1.3, the explicit Spark 1.2 and 1.3 Contributor IDs,
and Ember 1.0 and 1.1. Ember 1.0 uses long-context pricing for the entire turn above 200,000 input tokens,
including cache hits. Cached input is charged once. These estimates exclude separate tool and media fees.

Use the existing [custom-pricing.json overlay](model-pricing.md) to override rates or price an otherwise
unknown model, for example with a scoped `muse/muse-custom-model` key. A bare-model override takes
precedence over a provider-scoped one. No additional pricing editor or provider request is needed.
The next local-history refresh recalculates cached turns using the current overlay. An explicit
`cacheWrite` rate prices recorded writes separately; otherwise they use the standard input rate.

These are standard API list-price estimates, not subscription charges or a billing receipt. Temporary
promotions are excluded (including Meta's Ember 1.1 free-use promotion for December 8–15, 2026).
Unknown models retain token totals without inventing a dollar amount; mixed history shows a partial estimate.
Menu-bar cost tokens use `Est.` and mark a period with missing prices or a partial scan with `≥`.

## Authentication

Sign in with the Muse CLI:

```bash
muse login
```

**Auto** keeps using OAuth when the current login is silently readable, including the optional
browser team lookup. If CodexBar no longer has access to a Keychain login, it tries
`muse usage --json` (Muse CLI 1.4.13 or later). While the login Keychain is locked it waits for the
next refresh instead, because starting Muse could show an unlock dialog.
CodexBar checks that `muse --help` lists the command before running it. It remembers the result until
the executable changes or CodexBar quits. Point `MUSE_CLI_PATH` at the binary or a symlink to it.
If a wrapper switches versions without changing its own file, restart CodexBar to recheck support.
Both commands share a 15-second timeout with automatic updates and interactive sign-in disabled.
Muse reads its own login and reports the subscription allowance without starting a model turn.
The CLI can replace the signing-team permissions on `ai.meta.dev.credentials` during token renewal,
so granting CodexBar **Always Allow** on that item may only help until the next renewal.

- `codexbar usage --provider muse --source cli` queries only the CLI. CodexBar searches the login and process
  paths, `~/.local/bin` and Homebrew locations. Set `MUSE_CLI_PATH` to an absolute executable path to override it.
- Auto uses the existing OAuth plugin for an inline `providers.meta.access_token`.
  An explicit `MUSE_AUTH_PATH` always wins. CodexBar preserves an existing `.config/muse/auth.json`
  in the original user home across upgrades, even if `XDG_CONFIG_HOME` or `HOME` changes.
  On a fresh setup it checks `$XDG_CONFIG_HOME/muse/auth.json` and then `$HOME/.config/muse/auth.json`.
  The CLI receives the selected path. CodexBar doesn't copy or rewrite the login.
- Auto never asks for a grant to the Muse login. A missing CLI leaves the silent login error visible.
  A CLI timeout, unexpected response or missing allowance stops the lookup. In particular, Muse may
  report `no_allowance` without any percentages. CodexBar does not turn this into zero usage or infer
  the status of your subscription. Explicit OAuth remains available for recovery.
- `--source oauth` selects the existing plugin directly. It uses the CLI's device-code login to request
  subscription data from `api.meta.ai`. **Disable Keychain access** blocks both the owner CLI and direct
  Keychain reads. An inline login still works through OAuth.

For manual recovery with a missing or older CLI, open **Settings → Providers → Muse Code → Usage source**,
select **OAuth**, and click **Refresh** in the menu. If a grant is needed, CodexBar explains the request
before macOS prompts. Background and settings refreshes stay silent. The normal one-read limit and
denial cooldown apply. Switch back to **Auto** to resume silent refreshes.

## Data shown

The CLI reports the tier and percentages used in the current and weekly windows. Reset times and
the observation time are in milliseconds. A missing window stays absent. The CLI does not report
an email address, so the CLI result leaves that field blank. CodexBar shows these live quotas without
reading or updating account-specific plan history or filling in reset dates from a previous login.
Account history is available again when OAuth identifies the account. Local token totals are independent.

The bundled `muse.ts` plugin handles the OAuth response on macOS and Linux. It discards the returned
inference key and payment metadata. Its subscription fields include the following.

- Plan name from `subs_tier_name` (for example Muse Code Power Usage).
- 5-hour window percent, duration, and `resets_at`.
- Weekly window percent and `resets_at`.

Reset timestamps outside the supported date range are omitted without discarding the window's usage percentage.

Pay-as-you-go accounts without `is_subs_active` are reported as having no subscription rather than a fake 0% bar. Accounts that still need a payment method are reported as billing-incomplete.

An active subscription whose mint response omits `subs_usage` or returns it as `null` keeps its plan and identity. Meta omits `subs_usage` while the 5-hour window is idle, even when the weekly limit has usage.

## Browser team quota

When `subs_usage` is missing, CodexBar can read the subscription quota of one `dev.meta.ai` team that you choose, using your browser session for `dev.meta.ai` (the `llama_dev_sess` cookie). A session can see more than one team, and nothing in the responses links a team to the CLI login, so CodexBar never picks a team for you.

1. `GET https://dev.meta.ai/api/auth/me`. The session email must match the CLI login email, or CodexBar ignores the browser session. If `email` is blank, CodexBar needs the session's `userId` and checks step 3 instead.
2. `GET https://dev.meta.ai/api/portal/teams`. The selected **Browser team** must be in this list, or no quota is read.
3. Only when the session email is blank: `GET https://dev.meta.ai/api/portal/teams/{team_id}/members` for the selected team, or for the first listed team when no visible team is selected. The member whose `user_id` equals the session `userId` must have the CLI login email. Otherwise CodexBar ignores the browser session and lists no teams. A `403` on this list also ignores the session, but CodexBar keeps the stored cookie because the response does not mean the session expired.
4. `GET https://dev.meta.ai/api/portal/teams/{team_id}/subscription-quota` for the selected team only. Its `tier` must equal the plan in the login response (`subs_tier_name`), or the quota is ignored.

Usage is `used / limit` for the 5-hour and weekly weighted limits. An idle 5-hour window with zero reported usage, or one whose valid reset time has passed, shows 0% with no reset time. A malformed reset, or nonzero usage without a reset, withholds the browser reading rather than inventing an idle window. If the weekly reset time has passed, or a limit is zero or missing, CodexBar shows no browser-team reading at all. The menu shows the values in a **Browser team quota (dev.meta.ai)** section with the team name, the source label becomes `oauth+web`, and the snapshot confidence is `estimated`, because the link between the team and the CLI login is your choice, not something Meta reports. The device-code token is sent only to `api.meta.ai`; `dev.meta.ai` requests carry only the browser cookie.

Setup, in **Settings → Providers → Muse Code**:

1. Set **Cookie source**. It is **Off** by default, so CodexBar reads no browser data until you choose a source. **Automatic** imports the cookie in the shared supported-browser order; **Manual** uses a pasted Cookie header or cURL capture from `dev.meta.ai`.
2. Refresh Muse Code. When the login omits `subs_usage`, **Browser team** lists the teams the session can see, with their IDs. It starts at **Choose a team…** and never selects the first team automatically. The same list appears in the Muse menu.
3. Choose the team whose web quota you want to display, then refresh. A saved team that is no longer visible stays marked unavailable; CodexBar never switches to another team for you.

Automatic mode tries later browser sessions when the first session is expired or belongs to another account. Sessions with a blank email go last, after every session whose email matches the login, because their membership check costs one more request. The fallback makes at most five web requests per refresh; Manual uses only the pasted session. If membership is unavailable or no session can be verified within that budget, CodexBar keeps the login response and shows no browser-team quota.

In `~/.codexbar/config.json`, the team ID is the Muse entry's `workspaceID`:

```json
{ "id": "muse", "cookieSource": "auto", "workspaceID": "<DEV_META_AI_TEAM_ID>" }
```

If the source is off, there is no session, the session belongs to another account, the team is not selected or not visible, the plan differs, the request is rejected or times out, or the response has an unexpected shape, the card keeps **Quota: Not included in this login response** and no quota bars. Malformed mint quota objects still fail parsing; missing windows never become invented usage.

## Local token history

Enable local usage tracking to show today's tokens, recent daily history, and token comparisons below the subscription windows. The command `codexbar cost --provider muse` also reports tokens and available estimates. Local history requires no provider request, credential access, or pricing download.

The reader uses `$MUSE_SESSIONS_DIR`, or `$XDG_DATA_HOME/muse/sessions` (default `~/.local/share/muse/sessions`). It reads `YYYY/MM/DD/session/session.jsonl` files and buckets turns by their recorded timestamp in the local calendar, including turns written after a session's directory date. This is machine-local history across the selected session tree, not an account billing statement or a quota estimate.

Only `model_completed` and `automated_review_completed` inference records count. Tokens total input plus output; cached and reasoning counters are subsets, so they are not added again. CPU telemetry, child rollups, and goal attribution do not duplicate usage. Unknown models keep their recorded token totals and remain unpriced.

Scans are bounded to 30 seconds and 2 GiB of newly read data per refresh, with per-file and per-line bounds. Newly parsed events within the requested dates have a separate 16 MiB conservative size budget, and caches have a 64 MiB limit checked before JSON encoding.

After reading a stable file to the end, CodexBar can reuse its recognized turns even if other records made coverage partial. A cache hit preserves that partial status. The file identity and timestamps must still match, and the cached turns must cover the requested dates. For example, a full-history scan can serve a 30-day refresh. Interrupted reads retry on the next refresh. Changing the sessions root, calendar, or time zone invalidates the cache.

Corrupt records, unsupported usage shapes, unreadable files, and exhausted budgets produce explicitly partial or unavailable history, preserving valid recorded subtotals. An unavailable day is never presented as a measured zero.

## Privacy

The mint response can include a card brand/last-four `payment_method` field. CodexBar does not display it. Email and plan from OAuth stay on the Muse identity card.

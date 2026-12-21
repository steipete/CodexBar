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

CodexBar reads the same Keychain item the CLI stores (`ai.meta.dev.credentials` / `meta`) and sends only the device-code `dca:` access token to `POST https://api.meta.ai/muse-code/key`. Meta dashboard `LLM_` keys and Muse-minted `LLM|` inference keys cannot read this quota (they 401 on that mint endpoint).

Credential precedence: when `providers.meta.access_token` is present inline in the CLI metadata file `~/.config/muse/auth.json`, that token selects the account queried and takes precedence over Keychain. Otherwise CodexBar reads the device-code token from the CLI's Keychain item. An `auth.json` with `"mechanism": "oauth"` but no inline token still counts as a login; the token then comes from Keychain. Override the file path with `MUSE_AUTH_PATH` if needed.

The Keychain item belongs to the Muse CLI. CodexBar checks both its application access list and its separate signing-team partition list without requesting the token. Background refreshes, settings refreshes, and the `codexbar` CLI never prompt: if access would require a prompt or the check cannot complete, they stop before reading the token. Detecting whether a Muse login exists never requests its secret.

An explicit **Refresh** in the app is the one exception. When a grant is missing, CodexBar first explains the request, then lets macOS ask for the item. This shares the manual action's single interactive Keychain allowance with browser cookie imports. Denying the prompt suppresses further manual prompts for six hours. An inconclusive access check (for example a locked Keychain) does not authorize an interactive read; unlock the login Keychain and refresh again.

**A Keychain-backed `muse login` cannot reliably be read unattended by CodexBar.** The Muse CLI rewrites `ai.meta.dev.credentials` during token refresh and resets its partition list to Meta's signing team. An **Always Allow** grant or an application added in Keychain Access does not prevent that reset. Keychain Access may also fail to save an application grant while that partition restriction is present. CodexBar does not modify the CLI's access controls, and repeating those edits is not a lasting fix.

If CodexBar reports that it is not allowed to read the credentials, use a file-backed Muse login for unattended refresh if your CLI version supports the file credential backend:

```bash
TBH_CREDENTIAL_BACKEND=file muse login
```

The file-backend override is discussed in the [Muse CLI's upstream credential-storage issue](https://github.com/meta-models/muse-code-sdk/issues/38). It stores the login token on disk rather than in Keychain; protect `~/.config/muse/auth.json` as a credential file. CodexBar reads an inline `providers.meta.access_token` from that file without Keychain access. Keep the same backend override when running Muse commands that refresh the login. If the file still says `"storage": "keychain"` and has no inline token, it is still a Keychain-backed login. Do not copy the token into an issue or log.

Alternatively, Muse CLI 1.4.13 and later provides `muse usage --json`, which reads its own login and reports allowance without a model turn. You can use that command directly; CodexBar does not currently consume its output as a provider source. Disable Muse Code in CodexBar if you retain a Keychain-backed login and do not want to authorize manual reads.

When CLI metadata points to Keychain and access is disabled, the diagnostic names **Disable Keychain access** in **Settings → Advanced**. Inline CLI tokens still work with Keychain access disabled.

## Data shown

The bundled `muse.ts` plugin owns the JSON request and subscription parsing on macOS and Linux. Native code only
reads the CLI-owned credential and registers the provider. The returned inference key and payment metadata are
discarded; CodexBar never writes them to the CLI's credential store.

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

The mint response can include a card brand/last-four `payment_method` field. CodexBar does not display it. Email and plan stay on the Muse identity card.

---
summary: "Antigravity provider notes: OAuth usage, multi-account switching, local LSP probing, and quota parsing."
read_when:
  - Adding or modifying the Antigravity provider
  - Debugging Antigravity port detection or quota parsing
  - Adjusting Antigravity menu labels or model mapping
  - Working with Antigravity OAuth or account switching
---

# Antigravity provider

## Read the official CLI status line offline

Choose **Settings → Providers → Antigravity → Usage source → CLI statusLine (local snapshot)**.
In the [official Antigravity CLI status line](https://antigravity.google/docs/cli/statusline/),
configure the bundled CodexBar CLI as the capture command. For a standard macOS installation,
merge this field into `~/.gemini/antigravity-cli/settings.json`:

```json
{
  "statusLine": {
    "type": "command",
    "command": "/Applications/CodexBar.app/Contents/Helpers/CodexBarCLI antigravity-statusline",
    "enabled": true,
    "stack_with_default": true
  }
}
```

Open an interactive `agy` session. The capture command reads the event on stdin and prints nothing.
If you have your own renderer, pass it and the capture command the same stdin and keep the renderer's
normal stdout. A standalone CodexBar CLI installation can use its own absolute binary path.
To read the result from a terminal, run `codexbar usage --provider antigravity --source statusline`.

Only quota values, reset times and the capture timestamp are saved to
`~/.codexbar/antigravity/statusline.json` (owner-only). The most recent local session supplies the
snapshot. Saved Google accounts are inactive in this mode. Menu and timer refreshes read that file
even after agy exits. Source → Updated shows the captured event time; the snapshot's `updatedAt`
records the current fetch time. Empty events leave the last reading in place.
History uses the original capture time, so repeatedly reading a cached snapshot does not add new observations.
The callback and reader both honor `HOME` when locating the snapshot, including on Linux.
The source waits for its first quota-bearing event and has no network or CLI-probe fallback.
The macOS menu uses the shared idle-family rule; provider details retain every reported family.
Explicit CLI `--status` requests can still fetch the public service status.
Other providers keep their configured refresh cadence.

If capture fails, check the callback's error output, fix the reported input or storage problem, then retry it.
Re-enable the status line or restart `agy` if repeated failures disabled the callback for the session.

## Local and OAuth sources

The CLI launch lock lives in the user application-support directory under `CodexBar/antigravity/agy-session.lock` (`~/Library/Application Support` on macOS). Config-file overrides do not split this lock. Existing credential and session-record paths, and legacy lock files, are unchanged.

For Google individual, AI Pro, and Ultra accounts blocked by the June 2026 Gemini CLI OAuth
shutdown, Antigravity is the replacement path for Gemini quota tracking in CodexBar. Launch
the Antigravity app or run `agy`, sign in, then refresh. See `docs/gemini.md` for the Gemini
provider migration notes. CodexBar offers the handoff only after an observed Google migration
signal and never enables or falls back to Antigravity automatically.

To use the `agy` CLI source without keeping the desktop app open, install the CLI first
(`brew install --cask antigravity-cli`; use `ANTIGRAVITY_CLI_PATH` when it is not on PATH), then
run `agy` once and sign in. An explicit `ANTIGRAVITY_CLI_PATH` is authoritative: if it is empty,
points to a missing file, or is not executable, CodexBar skips the CLI source instead of discovering another `agy`
through PATH, installation directories, shell lookup, or aliases. Unset the variable to restore
automatic discovery. After existing CLI locations and shell lookups, CodexBar also checks the bundled `agy`
helper in `/Applications/Gemini.app` and `~/Applications/Gemini.app`. An installed CLI still takes precedence.
Other providers retain their existing override behavior.
CodexBar keeps the signed-in `agy` local HTTPS server alive briefly
after each refresh and stops it when idle, or reuses a signed-in `agy` you already have running
without taking ownership of that process.

Every CodexBar-owned `agy` child (version checks, ambient or account-scoped print reports, and managed PTY sessions)
receives `AGY_CLI_DISABLE_AUTO_UPDATE=true`, preventing passive quota probes from starting CLI auto-updates.
The lowercase literal `true` is required: upstream reports show that `1` is ignored
([updater behavior](https://github.com/google-antigravity/antigravity-cli/issues/942),
[macOS print-mode evidence](https://github.com/google-antigravity/antigravity-cli/issues/1046)).
This per-child override leaves user-launched terminal sessions and saved updater settings unchanged.

The menu bar also reuses an already-running, same-user `agy` that matches the resolved executable;
this does not require the desktop app or a saved Google account in CodexBar. Selected accounts still
require matching identity. CLI quota refresh and **Add Account...** are separate: starting a new OAuth
login still needs the app's OAuth client or the explicit client environment overrides described below.

`agy` 1.2.2 and later reject tokenless local requests with `401 missing CSRF token` on both ports and do not
expose the generated token (1.1.28, 1.2.0, and 1.2.1 answer the same request with `200`). When the selected
executable reports 1.2.2 or later, CodexBar still spends its bounded warm-reuse check but does not spawn a
managed session or wait for its readiness deadline. Unknown versions keep the managed spawn.
The legacy gate and ambient or account-scoped print fallback share one `agy --version` result per refresh,
including unknown versions and probe failures. A known version is also reused across refreshes in the same
CodexBar process while the resolved executable's path, size, modification time, and file identity are unchanged.
Only the most recently used executable is retained; no account or usage data is cached with it. Unknown versions
and failures are retried on the next refresh. Successful warm reuse needs no version subprocess. On the
CSRF-gated fallback, later refreshes launch only the usage report; a new CLI process still checks the version.

For `agy` 1.2.2 and later, a failed legacy HTTPS fetch can fall back to
`agy -p /usage --output-format json`. CodexBar checks that the same executable reports version 1.1.11
or later before using print mode; [Google introduced non-interactive usage reports in 1.1.11](https://antigravity.google/changelog).
It requires a successful `usage` command report with known,
enabled quota buckets, bounds the command to 90 seconds and its output to 1 MiB, and terminates the command
on cancellation. It runs in a private temporary directory and does not send a model prompt or parse TUI output.
When silent sign-in fails, `agy` print mode can exec `open` or `xdg-open` from `PATH` to start Google OAuth.
Each print probe puts failing launchers in its existing private directory, prepends that directory to `PATH`,
and points `BROWSER` at the failing launcher. If the launchers cannot be installed, the report does not start.
Automatic and manual usage refreshes can still retrieve quota with a working login, but cannot open browser
sign-in through these launchers. A failed login returns a sign-in or timeout error; run `agy` in a terminal
to sign in again. **Add Account...** keeps its explicit OAuth login flow. The launchers are removed with the
probe directory after subprocess cleanup, including failure and cancellation.
Each print probe receives a fresh `CODEXBAR_PROBE_OWNER` environment marker. On completion, timeout, or
cancellation, CodexBar stops its process group and reaps same-user processes that still carry that exact marker,
including detached MCP servers. Ownership and process start identity are checked again before each signal;
unreadable environments are skipped. Cleanup never selects a process by name, executable, or working directory.
Children that deliberately discard the inherited environment cannot be identified by this safety net. The installed
`agy` 1.2.11 `--help` offers MCP configuration commands but no per-probe switch to disable MCP startup.
The report contains no account or plan identity: explicit CLI mode remains authoritative, while Auto uses
the ambient print fallback only without a selected token account or explicitly injected OAuth credentials. Successful
HTTPS results retain their verified identity. Failed command diagnostics do not include raw stderr.

On macOS, Auto can also run the print command for a selected or injected Google account. CodexBar writes
its credentials into a temporary `0700` home with a `0600` token file, then runs `agy` with only PATH,
locale, temporary-directory, and proxy settings inherited. `SSH_TTY` selects agy's file-token storage,
keeping the ambient CLI login and Keychain untouched. Credentials without an ID token are supported;
`agy` can silently refresh an expired grant in that temporary home; if that fails, the same browser-launch guard applies.

Before attributing usage, CodexBar checks the effective access token through Google's userinfo endpoint
and rejects a different or unverifiable account, including conflicting refreshed ID-token claims.
Only verified refreshed credentials reach the existing saved-account updater. The CLI compares and saves
under the shared config-file lock, advancing its comparison only after its own successful write. A concurrent
writer or externally changed credential skips the best-effort update.
The app retains its account-token and config-revision guards. The temporary home is removed on success,
failure, and cancellation. Scoped failures allow account-scoped OAuth fallback. A rejected Google bearer
reports the saved-account sign-in error, and other scoped failures retain the ambient diagnostic.
Cancellation stops the pipeline. Linux keeps its existing OAuth fallback.

Saved Google accounts fetched through OAuth or scoped CLI reports resolve their widget owner through
Google's userinfo endpoint using the same bearer as the quota fetch. A matching profile with a stable Google ID
can populate Account Usage and Accounts widgets. A missing ID leaves the quota usable without assigning a widget
owner; mismatched or rejected bearers are rejected. This widget-only identity leaves existing Cloud Sync and hook
account identifiers unchanged. A saved bearer rejected by Google directs the user to Antigravity login.

Scoped runs share the ambient runner's three-second version check, 90-second command limit, 1 MiB output
limit, and descendant cleanup. Identity verification has a 15-second request and resource deadline.
Checks with the full 15-second budget reuse a connection pool without cookie, credential, or response storage;
checks with less time remaining use a private session with that shorter resource deadline.
The existing menu account model caps a refresh at six accounts; CLI `--all-accounts` refreshes sequentially.
Grouped weekly-only Starter quotas use the same parser as the other sources.

If live sources fail and local conversation history is available, CodexBar labels the result as offline and
shows a safe explanation of the live failure in settings and CLI usage output. CLI failures distinguish sign-in,
eligibility, and network problems without exposing stderr, URLs, or account emails. Offline conversation counts
are history, not measured quota. A successful live fallback keeps its own diagnostic instead.

Provider settings show the last usage source (including CLI, OAuth, and offline) rather than reporting the entire
provider as undetected when no local language-server process is running. Antigravity does not display a Version
row because its local detector reports process presence, not a software version.

Antigravity supports four usage data sources:

1. The Antigravity 2.0 app's local `language_server` (preferred when the app is open).
2. The `agy` CLI's embedded HTTPS localhost server (preferred over the IDE because it exposes richer quota data).
3. The Antigravity IDE extension `language_server` (used after `agy` CLI because current IDE local payloads only expose session/model quota data).
4. Google OAuth-backed remote usage (explicit OAuth mode, and the account-scoped fallback used for multi-account switching). The OAuth path can store multiple Google accounts through the shared token-account switcher.

## When the Antigravity app is closed

OAuth Cloud Code requests use the fixed compatibility identity
`antigravity/hub/2.38.0 <darwin|linux>/<arm64|amd64>`. The shared request builder applies it to
account setup, quota summaries, and legacy model/quota fallbacks for shared and selected Google accounts,
including the OAuth fallback after a scoped `agy` run. The external `agy` process owns its own quota requests;
the scoped ephemeral HTTP session in CodexBar verifies identity through Google's userinfo endpoint.

The app-local `language_server` exists only while Antigravity.app is running. With the app closed,
CodexBar relies on the `agy` CLI HTTPS source or the Google OAuth fallback. Without a signed-in
`agy`, the OAuth fallback may only prove model availability. Unverified all-100% model responses
are not quota measurements: the menu shows `Limits not available` when quota access is denied.
A freshly spawned `agy` needs a few seconds for macOS
keyring authentication before its quota endpoints answer, so the first refresh after a cold start
can take a few extra seconds while CodexBar waits for readiness; later refreshes reuse the warmed session.

The local and CLI paths both prefer Antigravity's internal `RetrieveUserQuotaSummary` quota payload and may fall back to
`GetUserStatus`, then `GetCommandModelConfigs`; CodexBar never scrapes the desktop UI or the `agy` TUI.

The Antigravity app, `agy` CLI, and Google OAuth paths prefer quota summaries, using the same parser for
the two groups shown by Antigravity's Model Quota UI:

- `Gemini Models`: weekly limit and five-hour limit.
- `Claude and GPT models`: weekly limit and five-hour limit.

Starter accounts can supply only weekly limits. Both weekly groups remain visible when untouched, without
inventing five-hour allowances. OAuth first tries `retrieveUserQuotaSummary` with the selected account's
project and a two-second timeout cap. Unavailable, legacy model-bucket, or unmeasured summary responses fall
back to the existing model endpoints; authentication failures and cancellation still propagate. Grouped OAuth
quotas retain that account's existing email, without an additional identity request. OAuth prefers an explicit
paid tier over the generic Cloud Code tier. If no paid plan is identified, a measured, enabled five-hour
quota suppresses a contradictory `Free` label; weekly-only Starter quotas keep their existing plan label.

Older local payloads may only include raw Claude, GPT-OSS, Gemini tiers, account plan, and session reset timestamps.
Current Antigravity IDE local endpoints return `GetUserStatus`, `GetAvailableModels`, and `GetCascadeModelConfigData`
with five-hour/session reset data, but not the app/CLI `RetrieveUserQuotaSummary` weekly/session grouping. OAuth
payloads can be less complete and may only prove model availability. Treat `auto` as the authoritative user-facing mode:
it accepts the first account-matching source in Antigravity app -> `agy` CLI -> Antigravity IDE order, and adds OAuth
when CodexBar has a selected/injected Google account or an existing shared credentials file. An all-100%
`fetchAvailableModels` payload is only accepted after `retrieveUserQuota` echoes bucket fractions; this can be an
availability-style fallback rather than the full Antigravity quota summary.
When OAuth identifies the account but quota endpoints deny access, CodexBar shows `Limits not available` instead of an
empty quota card. Auto skips ambient `agy` reports without account identity when a Google account is selected or injected;
on macOS it can instead verify a private scoped run as described above.
To try the local app or `agy` account instead, select **Local API / agy CLI** (CLI: `--source cli`).
That source may use a different signed-in account from the Google account selected in CodexBar; it does not verify a match.
Saved Google accounts remain stored but inactive in this mode: they do not label local reports or trigger
per-account refreshes. CLI account selectors (`--account`, `--account-index`, `--all-accounts`) require
`--source auto` or `--source oauth`, not `--source cli`.
An identified account mismatch in Auto fails promptly; an initializing server with no identity may still
be polled within the readiness deadline.

## OAuth account switching

- OAuth refresh form-encodes credential values, preserving literal plus signs, separators, and percent escapes.
- Login still uses Antigravity's Google OAuth client, discovered from `Antigravity.app` or overridden with `ANTIGRAVITY_OAUTH_CLIENT_ID` and `ANTIGRAVITY_OAUTH_CLIENT_SECRET`.
- Discovery reads the ID and secret initialized together in the language server's OAuth configuration. Antigravity 2.19.1 on Apple Silicon and Intel stores two clients in separately pooled strings; their order does not identify a pair. Among recognized records, CodexBar prefers the client used by agy's consumer sign-in, then falls back to the first matched record. Apple Silicon discovery also supports the register allocation used by Antigravity 2.38.0. Older artifacts with a single pair remain supported; ambiguous artifacts without a recognized record are rejected.
- Accounts previously signed in with the other client may receive `GOOGLE_TOS_NOT_SUPPORTED_BY_CLIENT` with no current tier or project. Without a saved project, CodexBar asks you to sign in again instead of displaying placeholder 100% quotas. Refresh tokens remain bound to their original client; discovery does not migrate an existing grant. The Hub request User-Agent is independent of this OAuth client selection.
- If discovery fails or Google rejects the client with `invalid_client`, update Antigravity or set both overrides to a matching client ID and secret before retrying. These failures do not add or replace a saved account.
- A successful login writes the latest shared credentials to `~/.codexbar/antigravity/oauth_creds.json` and upserts a token-account entry for the Google account.
- Each token-account entry stores serialized `AntigravityOAuthCredentials` and is injected into remote fetches through `ANTIGRAVITY_OAUTH_CREDENTIALS_JSON`.
- When a token account is selected, the OAuth fetcher uses that account before falling back to the shared credentials file.
  In `auto` mode the ambient Antigravity app, `agy` CLI, and IDE probes still run first, but a snapshot whose account
  does not match the selected account is rejected. The CLI strategy can try a private scoped run on macOS before
  the pipeline falls through to the account-scoped OAuth fetch (see
  `AntigravitySelectedAccountGuard`). If no account is selected/injected, `auto` includes OAuth only when the legacy
  shared credentials file already exists. Explicit `cli`/`oauth` source modes stay authoritative and are not re-checked.
- Removing the last saved token account that matches `~/.codexbar/antigravity/oauth_creds.json` deletes that shared file,
  so a removed CodexBar account does not silently continue refreshing through the legacy shared cache.
- The menu action is labeled `Add Account...`; switching between saved accounts scopes Google OAuth fetches.

## Remote OAuth data sources

- `POST https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist`
- `POST https://cloudcode-pa.googleapis.com/v1internal:onboardUser`
- `POST https://cloudcode-pa.googleapis.com/v1internal:fetchAvailableModels`
- `POST https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuota`
- `POST https://daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary` (preferred when it returns measured
  groups; older model-bucket responses use the model-endpoint fallback)

OAuth uses the shared compatibility identity `antigravity/hub/2.38.0 <platform>/<architecture>`, matching
the product and version supplied by Google's official Hub 2.38.0 launcher. Setup, onboarding, and quota
requests use the same identity; OAuth client selection remains separate. All returned quota groups are
preserved, including versioned Gemini groups. Missing groups are not inferred from model availability.

## Data sources + fallback order

### 1) Antigravity app local probe

When the Antigravity 2.0 app is running:

1. **Process detection**
   - macOS uses kernel process enumeration; other platforms use `ps -ax -o pid=,command=`.
   - The app local strategy scopes detection to the **Antigravity app** language server only
     (`AntigravityStatusProbe(processScope: .appOnly)`). It deliberately does **not**
     attach to an IDE or `agy` CLI process: a lower-information IDE payload should not mask
     `agy`'s richer quota summary, and a stale or still-initializing `agy` can accept the
     connection before it is ready. `agy` is owned exclusively by the CLI HTTPS source below,
     which waits for real API readiness. The probe still classifies all kinds
     (`processInfo(scope: .ideAndCLI)` is used by `isRunning()` for status reporting):
     - the **Antigravity app** language server: process names such as `language_server`, `language_server_macos`,
       `language_server_macos_arm`, or `language-server` plus
       Antigravity markers (`--app_data_dir antigravity`, an Antigravity app bundle path,
       or a path containing `/antigravity/`); or
     - the **IDE** language server: the Antigravity IDE extension language server, usually under
       `Antigravity IDE.app/.../extensions/antigravity/bin/` with `--app_data_dir antigravity-ide`; or
     - the **CLI**: an `antigravity-cli` / `antigravity_cli` path segment, or the
       `agy` binary (path-anchored so unrelated arguments/binaries do not match).
   - CodexBar collects all valid local app language-server candidates and probes each reachable one. If multiple
     app processes are open, it prefers the richer quota-summary snapshot over the legacy `GetUserStatus`
     two-pool fallback.
   - Extract CLI flags:
     - `--csrf_token <token>`. Requirement depends on the match kind:
       - **App** matches on macOS can also obtain the token from the same-user language server's
         `ANTIGRAVITY_SERVER_CSRF_TOKEN` environment variable. Google's signed Hub 2.34.0 and 2.38.0
         launchers pass the CSRF token there instead of in argv. CodexBar selects only that variable,
         rechecks process identity, and uses the existing `X-Codeium-Csrf-Token` header without saving
         the token. The separate host-bridge token passed through stdin is not used for quota requests.
       - **IDE** matches still require the argv token. App/IDE candidates without an obtainable token
         are skipped so a later valid server can be found; otherwise `missingCSRFToken` is reported.
       - **CLI** matches accept an empty token, because the CLI's language server
         exposes no `--csrf_token` flag and requires none.
     - `--extension_server_port <port>` (HTTP fallback; app/IDE only).
     - `--extension_server_csrf_token <token>` (preferred HTTP fallback token when present).

2. **Port discovery**
   - macOS uses kernel process-socket enumeration.
   - Linux tries `lsof -nP -iTCP -sTCP:LISTEN -a -p <pid>`, then process-scoped `/proc` discovery if
     `lsof` is missing, fails to launch or exits unsuccessfully, or reports no listeners. Namespace warnings from
     `lsof` therefore do not prevent discovery when `/proc` remains readable. Cancellation and hard subprocess limits
     still propagate. If neither source finds a listener, CLI readiness polling continues within its existing deadline
     and retains the last discovery diagnostic if startup never succeeds. An endpoint readiness failure takes
     precedence once a listener has been reached.
   - `/proc/<pid>/fd` socket inodes are matched only against the same process's `net/tcp` and `net/tcp6` tables.
   - All listening ports are probed.

3. **Connect port probe (HTTPS)**
   - `POST https://127.0.0.1:<port>/exa.language_server_pb.LanguageServerService/GetUnleashData`
   - Headers:
     - `X-Codeium-Csrf-Token: <token>`
     - `Connect-Protocol-Version: 1`
   - First 200 OK response selects the connect port.

4. **Quota fetch**
   - Primary:
     - `POST https://127.0.0.1:<connectPort>/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary`
   - Fallback 1:
     - `POST https://127.0.0.1:<connectPort>/exa.language_server_pb.LanguageServerService/GetUserStatus`
   - Fallback 2:
     - `POST https://127.0.0.1:<connectPort>/exa.language_server_pb.LanguageServerService/GetCommandModelConfigs`
   - If HTTPS fails, retry over HTTP on `extension_server_port`.

### 2) `agy` CLI HTTPS source

When source mode is `auto` or `cli` and the desktop local probe fails, CodexBar resolves `agy` via:

- `ANTIGRAVITY_CLI_PATH`
- `PATH` / login-shell path lookup
- Well-known paths:
  - `~/.local/bin/agy`
  - `/opt/homebrew/bin/agy`
  - `/usr/local/bin/agy`

CodexBar launches `agy` in a PTY because the CLI exposes its quota server only while the interactive process is alive.
The implementation still does **not** scrape terminal output; it only keeps the process alive, drains discarded PTY
rendering, uses the same platform-specific port discovery described above, and probes the local HTTPS server:

- First: `POST https://127.0.0.1:<port>/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary`
- Fallback 1: `POST https://127.0.0.1:<port>/exa.language_server_pb.LanguageServerService/GetUserStatus`
- Fallback 2: `POST https://127.0.0.1:<port>/exa.language_server_pb.LanguageServerService/GetCommandModelConfigs`

The fallback can return quota without the account email or plan fields from `GetUserStatus`.

Differences from the desktop local probe:

- Before `agy` 1.2.2, the CLI HTTPS endpoint does **not** require `X-Codeium-Csrf-Token`; 1.2.2 and later
  require a token that CodexBar cannot obtain.
- Before launching `agy`, both menu-bar refreshes and one-shot CLI invocations spend at most six seconds looking for
  an already-running, same-user `agy` at the selected binary path and reuse its tokenless local HTTPS endpoint when it
  returns parseable usage for the selected account, preferring a full `RetrieveUserQuotaSummary` snapshot over a
  degraded legacy `GetUserStatus` fallback when multiple warm processes exist. CodexBar-owned pids are excluded from
  external reuse so managed probe/idle lifecycle accounting stays balanced; if no eligible external server answers,
  CodexBar uses its managed session as before.
- On macOS, external reuse matches the selected binary against the kernel executable path, not the spelling of
  `argv[0]`; a bare `agy` command can match, but a conflicting executable cannot. Platforms without that identity
  retain the absolute command-path check. User/account and managed-process exclusions are unchanged.
- An unavailable or tokenless fallback preserves an earlier attempted-source failure, including CLI sign-in guidance, API errors, timeouts, and transport errors. A newly detected tokenless source can still replace an earlier not-running result. Successful fallbacks supply usage, and more specific later errors retain their normal precedence.
- The same error-selection policy applies when the final source stops fallback, including when local data disappears between availability checking and fetching. Per-source diagnostics still describe each original failure.
- On failure, `codexbar usage --provider antigravity` prints each auto strategy's outcome. Debug logs record one per-source line for both exhausted chains and terminal failures, using safe error categories. `codexbar diagnose --provider antigravity --format json --pretty` exports per-attempt strategy IDs, outcomes (`succeeded`/`skipped`/`failed`), and safe error categories. Legacy exports without the added fields remain readable.
- Readiness is endpoint-based: CodexBar retries until one of the quota endpoints parses, because fresh `agy`
  processes can bind a port before the quota service is initialized.
- App runtime uses a bounded warm session: `agy` is kept alive briefly after a refresh, then stopped on idle. CLI runtime
  tears it down immediately after the one-shot fetch.
- Repeated endpoint failures force a relaunch instead of reusing a wedged process forever.
- CodexBar records the launched pid + executable identity and conservatively reaps only its own matching stale `agy`
  process on the next launch. It never blind-kills a user-launched `agy`.

### 3) Antigravity IDE local probe

When the Antigravity 2.0 app and `agy` CLI are unavailable, CodexBar probes Antigravity IDE language servers with
`AntigravityStatusProbe(processScope: .ideOnly)`. Current observed IDE payloads return model-level/session quota data
through `GetUserStatus`, `GetAvailableModels`, and `GetCascadeModelConfigData`; `RetrieveUserQuotaSummary` returns 404
from the IDE local server. This means the IDE fallback can show session bars, but should not be expected to provide the
weekly limit shown by Antigravity 2.0.

### 4) OAuth remote fallback

When source mode is `auto`, OAuth is used after app, `agy` CLI, and IDE paths fail if CodexBar has a selected/injected
Google account or an existing shared credentials file. The app, `agy` CLI, and IDE probes still run first, but in
`auto` mode their snapshots are accepted only when the reported account matches the selected account; otherwise the
pipeline falls through to this account-scoped OAuth fetch. When source mode is `oauth`, only OAuth is used and the
shared OAuth file can still be used as a fallback credential source.

## Request body (summary)
- Minimal metadata payload:
  - `ideName: antigravity`
  - `extensionName: antigravity`
  - `locale: en`
  - `ideVersion: unknown`

## Parsing and model mapping

Versioned Gemini quota groups retain the name supplied by the usage response. For example, a separate
Gemini 4 Argon group is shown as **Gemini 4 Argon weekly**, alongside the ordinary **Gemini weekly** quota.
Quota values, account ownership, and family selection remain unchanged.

- Preferred source fields:
  - `response.groups[].displayName`
  - `response.groups[].buckets[].bucketId`
  - `response.groups[].buckets[].displayName`
  - `response.groups[].buckets[].remaining.remainingFraction`
  - `response.groups[].buckets[].description`
- Legacy source fields:
  - `userStatus.cascadeModelConfigData.clientModelConfigs[].quotaInfo.remainingFraction`
  - `userStatus.cascadeModelConfigData.clientModelConfigs[].quotaInfo.resetTime`
- Preferred quota summary UI:
  - Render `Gemini Session`, `Gemini Weekly`, `Claude + GPT Session`, and `Claude + GPT Weekly` as named windows.
  - Keep Antigravity's bucket description as reset prose; use its explicit `window` cadence, falling back to the
    bucket ID/display name only when the cadence is absent.
  - Use the most constrained known bucket as the compact/menu-bar metric.
- Legacy user-facing quota groups:
  - `Gemini` groups Gemini Pro and Gemini Flash text models (falling back to unclassified selectable Gemini text models only when no Pro/Flash models exist and all share one exact balance and concrete reset timestamp).
  - `Claude + GPT` groups Claude text models and GPT/GPT-OSS text models.
  - An ordinary Gemini row with unknown usage keeps its unavailable reset context. An unnamed Gemini allowance is compared only with the Gemini pool, even if its balance and reset happen to match Claude/GPT.
- Representative selection:
  - Quota summaries prefer measured ordinary Gemini buckets (`gemini-5h` and `gemini-weekly`, including supported
    cadence aliases) over model-specific Gemini allowances. Stable bucket IDs determine this preference independently
    of display labels. Model-specific quotas remain the fallback when ordinary quota is absent, unknown, or disabled.
    Every returned bucket retains its percentage and reset metadata in `extraRateWindows`.
  - Hidden model rows such as Lite, autocomplete, and image variants do not drive summary bars.
  - For each group, CodexBar uses the lowest remaining known candidate and preserves that row's reset metadata.
  - Rows with reset metadata but no remaining fraction stay visible as unavailable reset context only when their group
    has no known usage row.
- `resetTime` parsing:
  - ISO-8601 preferred; numeric epoch seconds as fallback.
- Identity:
  - Local HTTPS merges email and plan from the same server's `GetUserStatus`; print reports supply neither.
  - OAuth retains the selected account's email claims and resolves the plan from `loadCodeAssist`, preferring
    `paidTier` over generic tier metadata. Measured five-hour quotas never carry a contradictory `Free` label.

## UI mapping
- Provider metadata:
  - Display: `Antigravity`
  - Labels: `Gemini` (primary), `Claude + GPT` (secondary)
- Status badge: Google Workspace incidents for the Gemini product.
- Antigravity exposes many model rows, but current local payloads show them collapsing into two real usage pools:
  Gemini and Claude/GPT. Detailed usage should not list every raw Gemini tier unless a future source exposes a genuinely
  distinct unknown or consumed quota window.
- Remote non-selectable variants are omitted only when their known remaining fraction and concrete reset timestamp exactly match the selected pool representative. Unclassified selectable text models (such as shared-pool versioned Gemini or orchestrator rows) are also omitted only when their known remaining fraction and concrete reset timestamp exactly match an already-represented usage pool, preserving independently metered versioned Gemini allowances without overwriting ordinary Gemini usage. Local non-selectable rows, unknown usage, differing fractions, and missing or different reset timestamps remain distinct. Extra rows retain canonical model IDs; equal display titles do not establish a shared quota identity. When one canonical model has both known and reset-only observations, known usage wins.
- Some Antigravity local/CLI model config entries include reset metadata but omit `remainingFraction`. Those windows stay
  in `extraRateWindows` for reset context and are marked with `usageKnown: false`; clients should not render their
  `usedPercent` as a real exhausted quota.
- Menu-bar layout Session and Weekly tokens independently select the most constrained known quota-summary row for
  each cadence across model families. They do not use the Gemini and Claude/GPT family representatives, which can
  represent different cadences. Unknown or missing summary cadences remain unavailable; snapshots without summary
  rows retain the standard cadence fallback. Automatic selection, its exhausted-quota option, and explicit family
  metrics retain their existing selection policies.
- The **Menu bar metric** picker calls its generic choices **Session** and **Weekly**, matching their cadence
  selection across families. Choosing one rewrites every top-level generic percentage; it does not select a family
  or change reset tokens. Use Layout for a mixed pair.
- To pin one family's quotas, open **Settings → Display → Menu Bar → Layout**, select **Antigravity**, and add
  **Gemini 5-hour %** plus **Gemini weekly %**, or the corresponding **Claude/GPT** choices from Usage. Add a
  **Line break** for a stacked display. In English, Gemini five-hour uses `5h`; the weekly chips use `G W` and `C/G W`.
  Labels are localized and VoiceOver keeps the full titles. These choices appear when the corresponding known
  quota-summary windows are available. A saved token shows a dash for a missing or unknown family allowance,
  without borrowing another cadence or family. The generic **Weekly %** still shows the most constrained family.
  When usage ties, session and weekly chips, reset times, and pace follow Gemini; higher usage still takes priority.
  Reset tokens remain independent: plain **Resets in** follows Auto, and **Weekly: Resets in** follows the generic
  weekly cadence. Family-pinned reset tokens are not available.
- Antigravity reports every model family the plan covers, so an account that only uses Gemini still receives a
  Claude/GPT pair pinned at 0%. Widgets and menus using the local-probe or OAuth sources hide a family once every lane in it reports known zero usage.
  A family with unknown usage stays visible, and every family remains visible when all are untouched, for example
  right after a weekly reset. Provider details is the diagnostic surface and always lists every family, the same
  principle it already applies to cost data. The filter is display-only: the snapshot, raw CLI JSON, and menu-bar
  ranking still see every window, and menu-bar selection ranks by highest used, so an untouched family never wins.
- The dashboard-v1 payload keeps every family for its script clients and marks the lanes of an untouched family with
  `idle` instead. The `codexbar serve` web UI skips those rows, so the web card matches the menu without repeating
  the family rule in JavaScript. See `docs/dashboard-api.md`.
- CLI text and `cards` render quota-summary buckets once, using the same idle-family visibility rule. Missing or disabled quota stays unavailable, including in brief cards, while reset context remains visible. Raw JSON retains every bucket.
- Linux and Omarchy list each measured quota-summary bucket once with its family title. Each family's selected representative stays first for the tray meters; stable bucket IDs preserve row and notification identity when titles change or quota values match.

When a single model-family quota is selected in the menu-bar layout, the merged switcher uses that same
allowance. Missing, unknown, nonfinite, or placeholder readings stay unavailable instead of switching to
another family's quota. The existing percentage-window picker also offers reported Antigravity family
buckets and retains a saved family choice while its reading is unavailable; mixed multi-window layouts
remain under the layout editor's control.

## Quota observation history

Pool balances without a recognized session/weekly quota summary retain separate, account-scoped Gemini and
Claude/GPT observations. Each hour keeps the latest balance and its actual capture time, including replenishment
without changed or available reset metadata. Unknown/omitted summary cadences use the same observation path.
History adoption and persistence preserve these observations without inventing a duration or blank reset periods.
Unavailable responses show the most recently captured history format; structured windows win timestamp ties.

Structured session/weekly summaries retain separate Gemini and Claude/GPT series for known five-hour and weekly
windows, within the existing account-scoped history. The Usage History menu uses the shared quota burndown charts;
legacy weekly observations keep a neutral Weekly label rather than being reassigned to a model family.
Burndown curves preserve small usage corrections of up to 2.5 percentage points between observations with the
exact same known reset timestamp. Larger drops still start a new segment, and readings outside the current reset
window remain excluded. Missing or changed reset timestamps retain strict decrease handling, as do other providers.
Cadence-less pools remain observations and never produce a burndown curve. With a current weekly reading, the
utilization chart focuses on weekly history; the burndown picker includes every supported active cadence. Cached
history without a current snapshot retains all recorded series; more than three series use a compact menu picker
so every window stays reachable. Structured summaries keep peak-history and session-equivalent forecast behavior.
When a response includes a usable known session or weekly summary cadence, the chart continues to use structured history.
A pool reset timestamp alone does not establish a five-hour cycle: session pace forecasts require an explicit
five-hour duration.

## Quota warnings

Known quota-summary families have independent low-quota warnings labeled with the reported family and
allowance. They use the existing session/weekly warning preferences and thresholds; unknown readings do
not become low-quota warnings. The existing `quota_low` hooks follow those same family windows.
Switching between structured summaries and legacy quotas establishes a new warning baseline.
Warning history remains in memory and starts fresh when CodexBar restarts; no warning-history storage
is added.

## Local token history

Recognized Gemini 3.1 Pro product and effort aliases use the catalog’s preview-model rates while retaining their
recorded breakdown names. See [model pricing](model-pricing.md) for the supported aliases.

Local history reads only the existing recognized roots: `~/.gemini/antigravity-cli/conversations/*.db`,
`~/.gemini/antigravity-acp/conversations/*.db`, `~/.gemini/antigravity/*.db`, and `~/.gemini/antigravity/conversations/*.db`. `GEMINI_CLI_HOME` replaces
`~/.gemini` as the primary home. **Settings → Providers → Antigravity → Additional Gemini profile homes**
lets you opt in to other homes with a folder picker and remove them individually. Select each profile's
Gemini directory (usually its `.gemini` directory), not its parent HOME or its `conversations` directory.
For T3 Code, select the profile directory containing `antigravity-acp`.
The CLI reads the same `antigravityAdditionalProfileHomes` array from the Antigravity provider entry in
`~/.codexbar/config.json` (or `CODEXBAR_CONFIG`):

```json
{
  "version": 1,
  "providers": [{
    "id": "antigravity",
    "enabled": true,
    "antigravityAdditionalProfileHomes": ["/path/to/profile/home/.gemini"]
  }]
}
```

Use absolute paths or `~/…` relative to the refresh environment's HOME. An empty or omitted list keeps
single-home behavior. Each selected home contributes the same recognized directories; CodexBar never
discovers additional homes from running processes or by traversing unrelated directories. Duplicate paths
(including symlink aliases) are scanned once. Copied databases retaining their conversation filename are
deduplicated by conversation and row/request identity; distinct conversations remain separate. Conflicting
copies remain unpublishable rather than choosing an arbitrary token count. Empty and relative entries are ignored.
Missing homes contribute no history. Unreadable roots or roots that are files retain the existing partial-history
handling. The same scan budgets
apply across all homes. Changing the home set invalidates menu and dashboard history caches.

These homes affect local token/cost history only, not login, quota queries, or account attribution.
When SQLite discovery across all selected homes completes without any databases, the reader can use
`~/.config/tokscale/antigravity-cache/sessions/*.jsonl`; `TOKSCALE_CONFIG_DIR` replaces `~/.config/tokscale`.
Both overrides and `HOME` come from the same refresh environment. Declared roots and session files may be symlinks;
discovery still visits only the immediate entries of the recognized directories. This is machine-local token history,
not account attribution. Reading that history uses no language server, provider CLI, browser, credentials, or network.
Pricing it is a separate step: when a recorded model has no cached price, CodexBar requests the public models.dev
catalog over the network. That request carries no account identity and no usage data, and a failure leaves the
affected models unpriced rather than failing the scan.

Use `codexbar cost --provider antigravity --format json` to read this same local history from the CLI.
The cost endpoint and dashboard also include it when Antigravity is selected. Known models receive local token ×
public API-price estimates from the pricing catalog. Unknown models with tokens stay unpriced.
Requests with no model and zero tokens still count for the day but add no model row. With pricing enabled,
they count as estimated at $0; without pricing, their cost remains absent. Named zero-token rows are unchanged. A model-less zero-token day does not hide
named unpriced model rows from other days. These figures are not Antigravity
charges or credit deductions, and these entry points do not expand the supported timestamp layouts described below.
Local reads use cached or built-in prices first. Routine catalog updates run in the background; `codexbar cost --provider antigravity --refresh` may wait for a bounded pricing refresh when a recorded model has no known rate. Empty or absent history never starts a pricing download. Historical requests use prices applicable to their event timestamps.

Exact numeric overrides in [custom-pricing.json](model-pricing.md#custom-pricing-overlay) take precedence over
catalog and built-in estimates. Use the recorded model ID as a bare key or as `antigravity/<recorded-model>`.
Each priced history scan reloads the overlay. A matching row with a missing consumed token rate stays unpriced;
recorded model names and token counts remain unchanged.

SQLite is authoritative when present. An unreadable root, malformed database, unsupported event layout, or exhausted
budget never authorizes replacement by a smaller/stale JSONL cache. A database that describes its own tables and no
`gen_metadata` table is not Antigravity history: the reader skips it, counts it, and leaves coverage intact.
Antigravity 1.2.3 writes exactly such a file, `~/.gemini/antigravity/conversation_summaries.db`, into a declared root.
Unrelated databases alone leave history unavailable; a recognized empty history database still establishes complete
empty history alongside them. Undecodable schema names or types remain incomplete rather than proving a file foreign.
A `gen_metadata` table with unknown columns is schema drift rather than a foreign file, and still leaves the report
incomplete. Some SQLite builds, including the macOS system library, decline a read-only open of a WAL database whose
`-wal` and `-shm` sidecars are absent, which is what a cleanly closed conversation leaves behind. When that happens
and no `-wal` sidecar exists, the reader retries that one database with an `immutable=1` open of the main file; it
never creates sidecars. The retry counts only when the file and its sidecar state are unchanged afterwards. A database
with a `-wal` sidecar present stays unavailable, because a WAL connection may still hold it. Complete empty databases
and complete histories outside the selected window establish empty history; absent sources and partial scans do not.
Incomplete reads that return validated rows may publish those rows, with their totals explicitly marked a lower bound in
the menu, Usage & Spend, exported JSON, and the CLI; they never establish empty history. A partial refresh preserves any previously complete report for the same source and history scope, independently for the menu and dashboard. A pricing rescan also preserves a complete first scan if the files become partial meanwhile. Neither regular refresh nor the dashboard publishes unavailable results as confirmed
zero. Failed or retained-partial dashboard attempts do not acknowledge successful incorporation of a refresh trigger. Overflowed aggregate
totals remain unknown rather than becoming saturated or wrapping.
SQLite database-count, row-count, cumulative-byte, and duration limits bound each refresh batch. Validated conversations
are cached using the cost scanner's atomic fragment/manifest storage, so later refreshes resume unfinished work instead
of decoding the same prefix again. A batch that stops early publishes the validated conversations as partial history,
subject to the same lower-bound labeling and prior-complete-report rules. Coverage becomes complete only after
discovery and every conversation finish successfully. Database and WAL file identity, size, and nanosecond modification
time are checked before reuse and after reading; changes discard that conversation's cached result. SHM read marks do
not invalidate usage. Parser/cache-version changes start a fresh scan. The cache contains typed usage metadata,
not prompts or conversation text, and is stored under the refresh environment's HOME cache directory.
JSONL fallback retains its existing hard-exhaustion behavior.
Schema-budget exhaustion withholds only the database whose schema exceeded a limit. Validated rows from the other databases remain partial history, subject to the same lower-bound labeling and prior-complete-report rules.

The schema evidence is [Tokscale's pinned SQLite parser](https://github.com/junhoyeo/tokscale/blob/62ca1eb1677556972ba963fdfa3a41ab23c1eb4b/crates/tokscale-core/src/sessions/antigravity_cli.rs),
whose header records six databases and 140 turns and establishes the table layout below. SQLite usage
field 2 is input. Field 1 is the model enum ID (for example 1298 for `gemini-3.7-flash`), and CodexBar
does not count it. Field 5 is cache read. Field 9 is reasoning (thinking) output, and field 10 is text
(visible) output: reasoning and text are separate counts. CodexBar follows
[ccusage's Antigravity adapter](https://github.com/ccusage/ccusage/blob/d41bf3d48a911e9742793087142e323093ae6a4f/rust/adapters/antigravity/src/parser.rs)
for this field 1/9/10 reading, cross-checked against
[decoded local history](https://github.com/steipete/CodexBar/pull/4124). This reading differs from Tokscale's own reading
of fields 9/10.
Historical model IDs are retained; missing models stay unknown unless an unambiguous raw label maps to a
model within the same session.
Conflicting mappings remain unresolved. Every repeated known protobuf envelope is validated and merged.
Each daily entry records `modelsUsed` alongside sorted `modelBreakdowns`, and the report populates full summary token totals (input, output, cache read, cache creation, reasoning, and total tokens), hour-aligned `hourly` buckets, and exact event-time `quotaSlices` for reset-day splitting.
The supported database layout is an ordinary `gen_metadata` table with stored `idx` and `data` columns.
Extra ordinary columns and `WITHOUT ROWID` tables are supported; views, virtual tables, and generated/hidden columns
are rejected before querying payloads. Schema inspection and the payload scan share one read transaction.
Inspection uses `sqlite_master` and `table_xinfo`; SQLite builds without that pragma cannot establish coverage.

Supported SQLite event time is `chatModel.#9.#4` containing protobuf seconds/nanos. When it is absent, the reader can
recover the standard seconds/nanos timestamp from `steps.metadata.#1`, joining the generation's root step UUID (`#4`)
to `steps.metadata.#12`. A unique generation usage `bot_id` (`chatModel.#4.#7`) first selects the matching
`steps.metadata.#9.#7` within that UUID, so auxiliary or reordered steps do not shift a turn's date. A row with no
`steps.metadata.#12` (field 12 absent, or blank per the reader's whitespace-only-is-absent rule) supplies no UUID position:
it is skipped rather than invalidating the scan, since it belongs to no UUID's occurrence list and cannot supply or
shift positional evidence. While any such row is present, a single step timestamp no longer stands in for every reused
generation occurrence of its UUID; a UUID used by only one generation is unaffected. A bot ID on an unidentified row still makes that bot ambiguous for exact and positional recovery, even if another row supplies the same timestamp. Conflicting, cross-UUID, or
timestamp-less duplicate step IDs cannot supply exact or positional evidence. Embedded timestamps in a UUID needing
recovery must agree with available generation-unique exact matches; unrelated UUIDs retain their embedded timestamps.
Missing or malformed auxiliary IDs retain the guarded legacy positional fallback, as do repeated generation IDs:
ordered step timestamps must agree with embedded generation timestamps, and ambiguous positions are never removed or
compressed. Malformed auxiliary IDs do not discard otherwise valid embedded usage or relax token-counter and protobuf
framing validation. Session creation, file modification, and refresh time are never substitutes.
The opaque agy 1.1.18 timestamp layout remains unsupported: the pinned parser
explicitly labels its newer interpretation an inference. See [the session-start misattribution report](https://github.com/junhoyeo/tokscale/issues/1184).

SQLite session identity is the original database filename stem, with `gen_metadata.idx` identifying rows. Copies
retaining that session name deduplicate across recognized roots; ID-less rows at different indices remain distinct.
Response IDs deduplicate only within a session, after successful validation and aggregation. Conflicting copies mark
coverage partial. Arbitrarily renamed copies cannot be identified by this schema and are not supported as copies;
the reader never guesses identity from equal token payloads.

The [separate JSONL producer](https://github.com/junhoyeo/tokscale/blob/62ca1eb1677556972ba963fdfa3a41ab23c1eb4b/crates/tokscale-cli/src/antigravity.rs)
records `sessionId`, retry `outputTokens` as `output`, and `thinkingOutputTokens` as `reasoning`. These recorded buckets
do not establish whether output already includes thinking. JSONL with nonzero reasoning therefore remains unsupported
until that relationship is independently established; neither adding nor subtracting it is assumed. JSONL requires a session identity and a finite,
exact integer usage timestamp. Numeric lexemes are checked before Foundation decoding can round them: counters must
be exact nonnegative integers through `Int.max`, and timestamps must be positive integers through 253402300799999 ms.
Whole decimal/exponent equivalents and signed zero are accepted without floating-point conversion; fractional,
underflowing, overflowing, boolean, or quoted-number values are not. Top-level keys must be unique, including escaped
equivalents. Session metadata can supply a model, never a missing usage timestamp. The producer
prefers usage time but can fall back to session start, so its reported dates may be imprecise. The reader honors
explicit usage timestamps, including equality with session start: equality does not distinguish a legitimate first
generation from the producer's fallback. Identical session/line
copies deduplicate, while contradictory copies remain partial.

One cancellable job on `CostUsageScanExecutor` owns discovery, SQL, decoding, and fallback. Limits are 500 newly read files per batch,
10,000 directory entries, 10,000 rows per file, 100,000 rows overall, 16 MiB per record, 64 MiB per file,
512 MiB of attempted payload bytes overall, and a 30-second cooperative scan deadline. Rejected rows consume the budget;
unchanged cached conversations do not consume the SQL row/byte/file allowances. Discovery still inspects every immediate
directory entry (up to its safety limit) rather than filtering history by file mtime. JSONL is read in bounded chunks.
A single conversation must fit the per-file and per-batch safeguards; an oversized or malformed conversation remains
incomplete without preventing later conversations from being scanned.
Schema inspection bounds each catalogue walk to 128 entries and each table to 64 columns (one additional row detects
truncation), with a shared 64 KiB allowance per database for inspected schema text and the same cooperative deadline/cancellation.
An ordinary conversation database uses a few hundred bytes of that allowance. A job-wide allowance let a long history of
small schemas add up to it: about 240 databases exhausted 64 KiB, well below the 500-database cap.
SQLite values are capped at 64 KiB during
inspection (or the smaller payload limit plus record overhead). SQLite then uses one streaming payload SELECT over the
validated ordinary table. A length-based conditional projection checks the remaining
byte budget before SQLite selects each BLOB, and a SQLite length limit also bounds intermediate values. Rejected
payload lengths still count as attempted work. Before copying, the selected BLOB's own byte count must match the declared
length. There is no view or sorting step that can buffer payloads ahead of accounting;
the reader buffers only validated typed events.

Database access uses ordinary `SQLITE_OPEN_READONLY` and never an unsafe file copy. This does not mutate
database records, but SQLite's normal WAL access may create sidecars and coordinate through SHM read marks.
It is not a guarantee of literal SHM-byte preservation. The one exception is the `immutable=1` retry described
above for a sidecar-less WAL database that the platform SQLite declines. That connection neither locks nor detects
changes, so the reader records the file's size, modification time, file system number, and header before the
retry and accepts the result only when they and the sidecar state are unchanged afterwards. A writer that appears
and checkpoints during the retry leaves the database incomplete. Temporary fixture tests compare DB/WAL contents
without writer activity, coordinate subsequent writer activity against one read snapshot, cover a writer that
checkpoints during the immutable retry, and verify reader cleanup after cancellation. The fixtures are synthetic
and source-linked, not private captures or proof of live installation/UI behavior.

## Constraints
- Internal protocol; fields may change.
- Linux local/CLI port detection requires working `lsof` output or readable process-scoped `/proc` socket metadata;
  macOS uses kernel process-socket enumeration.
- Local HTTPS uses a self-signed cert; the probe allows insecure TLS only for loopback hosts.

## Key files
- `Sources/CodexBarCore/Providers/Antigravity/AntigravityCLISession.swift`
- `Sources/CodexBarCore/Providers/Antigravity/AntigravityProviderDescriptor.swift`
- `Sources/CodexBarCore/Providers/Antigravity/AntigravityStatusProbe.swift`
- `Sources/CodexBar/Providers/Antigravity/AntigravityProviderImplementation.swift`

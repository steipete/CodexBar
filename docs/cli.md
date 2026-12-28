---
summary: "CodexBar CLI for fetching usage from the command line."
read_when:
  - "You want to call CodexBar data from scripts or a terminal."
  - "Adding or modifying Commander-based CLI commands."
  - "Aligning menubar and CLI output/behavior."
---

# CodexBar CLI

A lightweight Commander-based CLI that mirrors the menu bar app’s provider fetchers and config file.
Use it when you need usage numbers in scripts, CI, or dashboards without UI.

Startup builds option metadata only for the selected command family. `--version` exits before command metadata and
provider descriptors are built; provider discovery and fetching retain their existing behavior for other commands.

## Install
- In the app: **Settings → Advanced → Install CLI** creates links in existing, writable `/usr/local/bin` and `/opt/homebrew/bin` directories. It preserves existing entries and reports each destination, including protected directories it cannot write. **CodexBar Help** below the result opens this guide.
- From the repo, after installing `CodexBar.app` in `/Applications`: `./bin/install-codexbar-cli.sh`. This separate installer requests macOS administrator approval and replaces both target entries.
- Manual, for a missing link in an existing directory: `ln -s "/Applications/CodexBar.app/Contents/Helpers/CodexBarCLI" /usr/local/bin/codexbar`. Use `sudo` in Terminal if that directory requires administrator access; preserve any unrelated existing entry.

One successfully installed link on your shell's `PATH` is enough to use `codexbar`. The in-app installer
uses your current account's write permissions and reports protected destinations alongside working links.

The bundled macOS CLI identifies its running executable and containing app through the operating system, even
when launched through these symlinks. Mutable external aliases are not added to new credential-cache trust lists.
Existing signature validation, disabled-access settings, and no-prompt rules still apply; standalone development
binaries do not gain access to the app's persistent cache.

The repo installer requires an executable `/Applications/CodexBar.app/Contents/Helpers/CodexBarCLI`; a missing
helper is an error. It starts the system POSIX shell with `-p` to ignore inherited functions and startup hooks
before helper validation or failure handling. This shell mode does not elevate privileges; macOS administrator
approval is still required. The installer uses absolute system tools, clears the inherited environment before
requesting approval, and stops on installation failure. The in-app installer is separate and uses Foundation symlinks.

### Release tarball install (macOS/Linux)
- Homebrew formula (Linux today): `brew install steipete/tap/codexbar`.
- Download release tarballs from GitHub Releases:
  - macOS: `CodexBarCLI-v<tag>-macos-arm64.tar.gz`, `CodexBarCLI-v<tag>-macos-x86_64.tar.gz`
  - Linux (glibc): `CodexBarCLI-v<tag>-linux-aarch64.tar.gz`, `CodexBarCLI-v<tag>-linux-x86_64.tar.gz`
  - Linux (static musl): `CodexBarCLI-v<tag>-linux-musl-aarch64.tar.gz`, `CodexBarCLI-v<tag>-linux-musl-x86_64.tar.gz`
- Extract and run `./codexbar` (symlink) or `./CodexBarCLI`.

```
tar -xzf CodexBarCLI-v0.17.0-macos-x86_64.tar.gz
./codexbar --version
./codexbar usage --format json --pretty
```

## Build
- `./Scripts/package_app.sh` (or `./Scripts/compile_and_run.sh`) bundles `CodexBarCLI` into `CodexBar.app/Contents/Helpers/CodexBarCLI`.
- Standalone: `swift build -c release --product CodexBarCLI` (binary at `./.build/release/CodexBarCLI`).
- Dependencies: Swift 6.2+, Commander package (`https://github.com/steipete/Commander`).

## Configuration
CodexBar reads the resolved config file for provider settings, secrets, and ordering. New installs use
`~/.config/codexbar/config.json`; absolute `XDG_CONFIG_HOME` paths and `CODEXBAR_CONFIG` are supported, and existing
`~/.codexbar/config.json` installs keep using the legacy file when no XDG config exists.
See [Configuration](configuration.md) for the schema and [Providers](providers.md) for every registered provider's
sources and setup guide. The [provider ID list](provider-ids.md) is generated from the registry;
`codexbar config providers` lists providers and their configured enablement without fetching usage.

With `--json`, built-in entries also include `authentication` metadata from their registered descriptors:
`sourceModes`, `supportsConfigAPIKey`, `supportsConfigCookieHeader`, and `environmentVariables` (the names of
config-projected variables, never their values). Optional `loginCommand` and `tokenAccounts` (`title`, `setupHint`)
describe existing setup routes; Copilot advertises `codexbar config login --provider copilot`.
These are supported inputs, not a complete required-setup checklist or a credential-health check. Source modes
describe fetching, not authentication methods, and cookie support can be optional enrichment. Environment aliases
not declared by the descriptor are not enumerated. User-plugin entries currently omit this metadata. Listing it
does not read credentials, launch login flows, import cookies, or contact providers; `enabled` keeps its existing meaning.

`setup` separately describes provider-owned setup routes. Copilot declares device login and token routes,
OpenAI API distinguishes Admin access from legacy balance access, and Azure OpenAI requires a key, endpoint,
and deployment. ElevenLabs declares an API-key route with `user_read` permission, including both environment
names and the selected saved-account alternative. Its stdin command saves a standalone key; a selected saved
account takes priority. DeepInfra also declares its existing API-key route with standalone config,
selected saved accounts, and both environment names. Other providers and user plugins report `status: "unknown"`,
which means guidance has not been declared, not that credentials are unnecessary or unsupported.
Existing `authentication` fields stay unchanged.

Routes are alternatives; all `requiredInputs` in one route are required together. Each input lists alternative
config fields and environment variable names, never values or precedence. Config paths are relative to a provider
entry; `tokenAccounts.accounts[].token` denotes a selected token account. `platforms` describes where the route
works and is not filtered by the machine printing the inventory. Optional `command` describes an existing action;
listing a route never executes it. An interactive route can obtain its credential during that action.

`optionalCapabilities` describes enrichment, not requirements for primary usage. Copilot budgets require an explicit
opt-in in the macOS app, a matching public GitHub browser account, and cookies; quota usage needs no cookies.
OpenAI organization usage needs an Admin API key, whereas ordinary keys provide only best-effort legacy balance;
configured project scoping suppresses that fallback. Azure refresh performs a potentially billable deployment
validation, not a usage-history query. Hints describe these constraints; they are not readiness checks.

For example, an undeclared provider returns:

```json
{"status":"unknown","routes":[],"optionalCapabilities":[]}
```

For Claude Platform setup or renewal, pipe a Console Cookie header containing `sessionKey` privately into
`codexbar config login --provider claudeplatform --stdin --json` (`claude-platform` also works). It validates the
candidate before replacing a saved cookie. See [validated session import](cli-configuration.md#claude-platform-session-import).

Arguments are parsed strictly: unknown options, missing option values, and extra positional arguments
fail before the command runs. For example, `codex-accounts promote` accepts one account identifier;
a second identifier is an error. For an option value beginning with a dash, use the equals form
(for example, `--output=-snapshot.json`).

## HTTP proxies

The CLI uses standard proxy environment variables independently of the macOS app setting.
`https_proxy`/`HTTPS_PROXY` selects the HTTPS proxy; `http_proxy` selects the HTTP proxy;
`all_proxy`/`ALL_PROXY` supplies the fallback. Lowercase forms take precedence.
`no_proxy`/`NO_PROXY` accepts comma-separated hosts, domain suffixes, IP addresses, CIDR ranges, or `*`.

On macOS, `HTTP_PROXY` also works outside CGI environments (`REQUEST_METHOD` unset). HTTP, HTTPS and
SOCKS5 endpoints are supported without authentication. Configured proxies fail closed for remote requests.
Localhost, loopback, link-local, and `.local` destinations connect directly. URLSession redirects that would change the
selected proxy or direct route are refused. See [network proxy settings](configuration.md#network-proxy).

The optional macOS WebKit dashboard source requires matching HTTP and HTTPS proxy routes. Use `ALL_PROXY`
or matching scheme-specific variables. Host exclusions also require an explicit matching proxy route; `NO_PROXY`
alone is rejected because WebKit cannot apply it over system proxy settings. Unset it to use system defaults.
Incompatible routes and `NO_PROXY=*` are rejected before any dashboard request because WebKit has no supported
match-all direct override. The URLSession path still honors `NO_PROXY=*`.

On Linux, FoundationNetworking delegates to the installed libcurl without modifying the environment.
In particular, libcurl ignores uppercase `HTTP_PROXY`; use lowercase `http_proxy`. Its native proxy
protocols, redirects, and `NO_PROXY` grammar apply; CIDR exclusions require libcurl 7.86 or newer.
Provider subprocesses retain the caller's environment on both platforms.

## Command
- `codexbar` defaults to the `usage` command.
  - Multi-provider usage fetches run up to three providers concurrently. Text, JSON, and diagnostics retain selection order; a failed provider does not prevent the others from finishing. Refreshed credentials share a command-scoped writer, while externally changed credentials remain protected.
  - `--format text|json|toon` (default: text).
  - Text output and full terminal cards include history already supplied by the selected provider, such as OpenRouter Activity spend or Grok CLI token and cost totals. They preserve the source period, currency, known zero values, and reported/estimated cost labels. This live history remains separate from the ordinary usage JSON schema and the `cost` command.
  - For uncapped Codex accounts, `credits.codexMonthlyCreditsUsed` and, when present, `openaiDashboard.codexMonthlyCreditsUsed` report this month's usage in credits. The optional number can be zero. It is independent of remaining balances, monthly limits and local USD cost estimates.
  - Codex usage JSON can supplement a fresh measurement with an ownership-compatible cached `openaiDashboard`.
    Cached dashboards are attached only when their `updatedAt` is no more than one hour old at attachment time,
    with a 60-second allowance for future timestamps due to clock skew. Older caches and caches more than 60 seconds
    in the future are omitted without deleting the shared cache. Live web dashboard results are unaffected.
  - Usage JSON includes optional `resetCredits` with `available` and `nextExpiresAt`, derived from the shared unexpired, available reset-credit inventory. This compact summary contains no credit identifiers; an absent inventory omits the summary.
  - Usage JSON includes optional `rateWindowLabels` for present windows from built-in providers. Consumers can use these display labels when a window omits its cadence; missing windows and unknown provider IDs do not gain invented labels.
  - JSON uses the generic `usage.details` array for provider-specific information. Each section contains an optional
    `title`, `rows` (`label`, `value`, and optional `secondaryValue`), and an optional `bars` or `line` chart. The same
    shape is returned by `GET /usage` from `codexbar serve`. Text and full cards keep section titles above the rows
    and chart points so reporting periods remain distinguishable.
  - Legacy provider-specific keys such as `openRouterUsage`, `clawRouterUsage`, and `sub2APIUsage` are not compatibility
    aliases; clients must read `usage.details`. Unknown legacy keys in cached or iCloud-synced snapshots are ignored
    when decoding.
  - `--format toon` emits the same payload as `--format json` (and implies `--json`'s credits/no-color behavior),
    rendered as [TOON](https://github.com/toon-format/spec) instead: uniform arrays of scalar-only objects (for
    example `usage.details[].rows`) collapse into a compact `rows[N]{label,value}:` table, everything else falls
    back to an indented list form. This is a presentation-only mapping of the existing JSON schema — no new fields,
    no denormalization — intended for agents that want a token-cheaper alternative to parsing JSON. `usage --format
    toon` is the only command that supports it; every other command still advertises and accepts only
    `--format text|json`, and treats `toon` like any other unrecognized value.
  - Since 0.78.0, Claude usage in Auto follows the active claude-swap slot when the integration is enabled,
    including a single configured slot regardless of `claudeSwapShowSingleAccount`. Earlier versions always used
    the ordinary CLI source order (Web → CLI on macOS), so a browser signed into another account could supply usage.
    The result remains one Claude payload: `source` names the adapter and `usage.accountEmail` / `usage.identity.accountID`
    identify the active slot. Measurement timestamps and any last-known usage diagnostic are preserved.
    For last-known readings, text shows the capture time and JSON includes `ageSeconds`. Windows past their reset
    are omitted. If no quota or spend remains, the command exits 1 and includes a provider `error` alongside the
    original `usage.updatedAt`, identity and diagnostic.
  - Explicit non-auto `--source` modes, a configured non-auto source, and `--account`, `--account-index`, or
    `--all-accounts` bypass this precedence. Without the integration, source selection is unchanged.
  - If the adapter fails, returns no active slot, or has no usable reading for that slot, the ordinary source order
    still applies. This includes legacy unavailable rows with no capture time and no verifiable open limit. The actual winning source gains ` (claude-swap fallback)` (or ` (tcr fallback)`) in text and JSON,
    and the identity remains that of the fallback account. Another swap slot is never substituted. Pooled tcr
    adapters normally report no active slot and therefore use the labeled fallback.
- `codexbar cost` prints token cost usage for Claude, Codex, Grok CLI, Grok Build, Antigravity, Muse Code, OpenCode Go, and Pi.
  - [Grok CLI](grok.md) (`--provider grok`) estimates public API costs from local `usage.json` token counts in `agent-host/sessions` and `sessions` under `$GROK_HOME` (default `~/.grok`). API equivalents exclude subscription fees and quota credits. Unpriced turns and legacy signals still contribute tokens.
  - Claude and Codex are scanned from local session logs without web/CLI access.
  - [Pi](pi.md) reads supported Pi/OMP local assistant history. Selecting Pi alongside Claude/Codex keeps those providers native-only so combined totals count each source once.
  - Muse Code reads bounded local session logs and reports token history with standard API list-price estimates for known models, without credentials or provider requests. Unknown models retain tokens without an invented price; the shared custom-pricing overlay can provide a rate. Partial and unavailable history remain distinct from measured zero (see [Muse Code](muse.md)).
  - Antigravity reads supported local token history without provider CLI or credential access. Known models receive API-price estimates from the pricing catalog, which may be refreshed from public models.dev data over the network; unknown models remain unpriced. These estimates are not Antigravity charges or credit deductions. Unsupported timestamps leave history unavailable. An incomplete scan still reports the rows it decoded, with every total marked a lower bound (see `docs/antigravity.md`). The same provider selection applies to `serve /cost` and dashboard cost collection.
    Text output labels priced results as local estimates and token-only results as token history, and distinguishes unavailable or lower-bound history from a complete period with no recorded usage.
  - On macOS, Grok Build queries the cursor.com dashboard. If the request fails in Auto mode, CodexBar can read the [local Tokscale cache](cursor.md#token-cost-dashboard-api). Manual requires a non-empty cookie header and never falls back to local history. Off fails explicitly.
  - `--format text|json` (default: text). `--json` includes the same cost concepts as Settings → Usage & Spend (token mix, `provenance`, coverage), but it is not the dashboard Export JSON schema. CLI places mix fields under each provider's `totals` and emits `provenance`/`coverage` on that provider object; Export JSON nests `tokenMix`, `provenance`, and `coverage` under `groups[]`.
  - OpenCodex appears as a separate `opencodex` payload only when **Include OpenCodex usage logs** is on in Settings. That payload does not invent `projects` (OpenCodex logs have no workspace path).
    It refreshes cached models.dev prices before estimating recorded provider/model usage. OpenRouter model namespaces
    remain scoped to OpenRouter, and missing usage or price fields remain unknown rather than zero. See [model pricing](model-pricing.md).
  - `--refresh` checks the logs again even right after another scan. Files that have not changed are not read again.
    For Codex it also reads previously unseen compressed rollouts within the selected period. `--period all` alone
    keeps the usual work limits and uses indexed archives. Host reports (`--remote`, `--summary-only`) keep the limits
    too, so index the archives of a remote host by running `codexbar cost --refresh` there.
  - `--breakdown` adds Claude-only daily and top-model details to text output. Both sections use the same last seven calendar days (or the shorter requested interval); when that interval has no rows, both explicitly label the latest recorded days. Incomplete attribution is marked partial. Ordinary text, other providers, and JSON output are unchanged.
  - `--group-by project` labels incomplete local history with the same notice as the default text report, including when no project rows are available.
  - `--group-by project|session` applies to Codex, Claude, and [Pi](pi.md) local history. Other providers are skipped in text output with a notice; JSON keeps every requested provider. Codex and Claude session grouping shows native conversations only and warns when Pi/OMP usage is omitted; selecting Pi includes those sessions separately.
  - `--provider-native-only` is experimental and excludes pi and OMP session mirrors from Claude and Codex history.
  - `--provider codex --remote <ssh-host>` produces one manual report with separate local and remote summaries. Histories are never added together, since sessions can overlap across machines. SSH uses the host's existing trusted configuration and noninteractive authentication, without agent or port forwarding. It requires an already trusted host key and a remote CLI supporting `--summary-only`.
    Each successful text report shows `Snapshot updated:` using that source summary's `updatedAt` as an absolute ISO 8601 timestamp in UTC (`Z`). This is the source snapshot time, not the last usage event, command execution time, or SSH receipt time. Day boundaries retain each host's own timezone.
  - `--provider codex --format json --summary-only` emits a one-element, versioned summary array with no account identity, project paths, model rows, or session content. Schema version 1 retains `updatedAt`, `bucketTimeZone`, `historyDays`, `currencyCode`, `historyCoverageIsEstablished`, and separate `today`/`history` totals with optional `totalTokens`/`costUSD`, incomplete-request counts, coverage categories, and provenance. Missing totals remain unavailable.
  - Host reports always scan native Codex history only. `--days` and `--refresh` apply on both hosts; each host retains its own calendar and pricing. Both modes reject `--group-by` and `--breakdown`; `--remote` and `--summary-only` cannot be combined. Ordinary `cost` output remains compatible.
  - Remote capture is bounded to 16 KiB per stream during execution, with a 60-second client process timeout. Unsupported versions, invalid totals, overflow, and unexpected output fail closed. Remote failure retains a successful local row and exits nonzero; JSON remains one document. Ctrl-C and termination signals cancel collection and await local SSH subprocess cleanup. The remote scanner follows its SSH server's disconnect behavior and may finish after the client exits.
- `codexbar cost --provider codex --identified-only --format json --days 30` exports an experimental,
  versioned native request ledger. Local-only output contains per-request rows, without `costUSD` or
  `unpricedRequestCount`. Repeat `--remote` to return source reports and a combined
  **identified-request subtotal** from this machine and every requested SSH host, for example:
  `codexbar cost --provider codex --identified-only --format json --remote build-a --remote build-b`.
  Every host needs a CLI supporting schema 2. `--identified-end <Unix milliseconds>` pins the inclusive end;
  the start is UTC midnight
  `days - 1` days earlier. Saved periods and time zones do not change this window.
  - Only owned native `token_usage_record` events with session/thread and response IDs contribute.
    Legacy token-count events and unidentified usage are excluded; this subtotal is not complete account usage.
  - Identical copies count once. Timestamp or token contradictions permanently exclude an identity,
    including after a later matching copy. Identities are length-framed SHA-256 hashes; exported rows contain
    timestamps, token categories, exact billing model identifier, pricing mode (`standard` / `priority` / null),
    and an `includedInPlan` Boolean, without conversation text, account identifiers, paths or raw session IDs.
    Model, mode or inclusion disagreements retain tokens but permanently clear pricing evidence, even after
    later clean copies or re-export. Copying rollout history without equivalent trace evidence can retain
    tokens while combined dollars remain unknown. Schema 1 sources are unavailable until their CLI is
    updated to schema 2; successful local sources survive with a nonzero exit status.
  - Combined `costUSD` is an API-equivalent estimate, calculated after deduplication using one collector
    catalog/custom-rate snapshot and each request's timestamp and token threshold. Source-computed dollars
    are never added. Unknown prices produce explicit `costUSD: null` and an `unpricedRequestCount`;
    an empty accepted set is $0. Price incompleteness alone does not set the coverage flag `partial`.
    Qualified Auto-review usage is included at $0 unless the collector supplies custom rates. Unknown native
    tiers, missing tier records and unsupported Priority rates stay unpriced; retained traces only add Priority.
    The last recorded tier is an estimate and can lag unmaterialized live `/fast` changes.
    Collection uses the existing one-shot SSH safeguards, with no persistent ledger. Exports are limited to
    50,000 records and conflict IDs and 32 MiB; exceeding a limit rejects the source rather than truncating usage.
    Sources are collected locally first, then sequentially in argument order, including repeated aliases.
    Each report has a `host`, a `source` origin (`local` or `ssh`), and either a ledger or a sanitized error.
    Successful reports have `collectedAt`, the collector's ISO 8601 scan/fetch completion time; failed
    reports omit it. It is not the source snapshot time or the time of its last request. An SSH alias
    named `local` still has `source: "ssh"`.
    An unavailable, invalid or overflowing source retains successful source data, marks the result partial,
    and exits nonzero. Collection continues with later hosts. When every source fails, `subtotal` is omitted.
    Available sources with exclusions or conflicts can be partial without a failure exit.
    Without `--remote`, successful output remains a bare ledger. Ordinary summaries accept only one host.
    Readable empty history is available; damaged or disappearing files mark the available data partial.
    Files are read and validated even for a short window; reducing `--days` does not skip older files.
  - Requires explicit `--provider codex` and JSON. Do not combine with `--summary-only`,
    `--period`, `--group-by` or `--breakdown`; the existing separate-host summary command is unchanged.
- `codexbar cards` prints a one-shot usage snapshot as a responsive terminal card grid.
  - Reuses the same provider, source, account, credits, and status flags as `codexbar usage`.
  - Cards become wider for long quota labels and token counts when the terminal has space left next to the grid. Text that still does not fit is clipped.
  - Account lines and plan badges are included in the card grid by default.
  - `--brief` renders a compact table (Provider / Usage / Reset) instead of the card grid.
  - Antigravity quota-summary text and full cards show each visible quota bucket, including weekly limits. Unknown usage is shown as unavailable without a percentage or bar; brief cards retain an unavailable first quota and its reset context. Idle-family filtering is display-only, and raw usage JSON retains every window. Legacy model-quota responses keep their family labels.
  - Stdout is always rendered text; `--json-output` only affects stderr logs (no JSON card payload).
  - Failed providers are summarized in a footer (not rendered as error cards).
  - When the opt-in Claude claude-swap integration returns two or more accounts—or one account with
    `claudeSwapShowSingleAccount` enabled—cards renders every account in active-first/slot order instead of the
    ambient or token-account Claude cards. This applies on macOS and Linux, including an explicit
    `--provider claude`; `--source auto` remains eligible.
  - `--account`, `--account-index`, `--all-accounts`, and explicit non-auto source flags preserve their requested
    ambient behavior and do not invoke claude-swap. Zero-account lists always retain ambient Claude output;
    one-account lists do so unless `claudeSwapShowSingleAccount` is enabled.
  - claude-swap sentinel accounts remain successful cards with their problem text and no fabricated usage metrics.
    A list adapter, parser, or timeout failure retains useful ambient Claude output, adds a distinct
    `Claude (claude-swap)` failure footer entry, and makes the command exit non-zero.
  - Cards expands swap accounts; `codexbar usage` returns only the active slot as described above.
    `codexbar serve` keeps its existing `/usage` behavior.
  - Honors `$COLUMNS` for layout; falls back to 80 columns. Use `--no-color` for plain output.
  - Kitty, Ghostty, WezTerm, and other truecolor terminals auto-enable enhanced gradients/outlines.
  - Force enhanced mode elsewhere with `CODEXBAR_CARDS_ENHANCED=1`.
  - Exit code is non-zero when any provider fetch fails.
- `codexbar dashboard` prints one dashboard-v1 JSON snapshot and exits.
  - `--all-accounts` uses the [live account expansion](dashboard-api.md#optional-live-multi-account-snapshots) from `serve --all-accounts`. It hides identity and uses numbered labels by default. Match rows by `id`, even after a rename or reorder. This runs live collection, including with `--no-cost`.
  - `--no-cost` skips cost collection entirely for quota-only consumers. Usage windows and account collection keep their normal behavior; cost fields remain unavailable. Without this flag, cost collection and the overall `--timeout` deadline are unchanged.
  - Honors enabled providers in stable order, carries configured display sort keys, and defaults to full account identity without `--all-accounts`; `--identity redacted` hides email local parts.
  - Provider failures remain row-level errors alongside healthy rows; a valid partial snapshot exits `0`.
  - Claude's unavailable per-model breakdown adds `providers[].warnings: ["model-breakdown-unavailable"]` while retaining session and all-model weekly quotas. This optional schema-v1 field carries fixed codes only, never provider notice text, in every identity mode. It is omitted after recovery and from shell rows; an account with no model-specific limit does not receive the warning.
  - Stdout contains only the snapshot document. Diagnostics and optional `--json-output` logs go to stderr.
  - `--pretty` formats the document. `--timeout <seconds>` accepts `0...86400`, defaults to `30`, and uses `0` to disable the command deadline.
  - `--output <path>` atomically writes the snapshot to a file (`0644`) instead of stdout — staged in the destination directory, fsync'd, then renamed over the target so readers never observe a partial document. The parent directory must already exist (it is not created), and stdout stays silent on success.
  - Starts no HTTP server and requires no dashboard bearer token. See `docs/dashboard-api.md` for the shared payload contract.
- `codexbar serve` starts a foreground HTTP server for usage and cost JSON, a token-gated dashboard snapshot, and a built-in web UI at `/`.
  - The listener waits for connections or a stop signal without polling. Provider refreshes are request-driven.
  - On Linux, exited Codex and Grok RPC children release their output pipes after each refresh, preventing descriptor accumulation during long-running server sessions. Child-tree cleanup also reads empty procfs child lists without retaining Foundation read buffers.
  - `--all-accounts` expands visible Codex profiles and configured token accounts in dashboard snapshots, with neutral numbered labels, no identity and generic errors by default. Explicit `--identity full` includes identifying details; `--identity redacted` exposes only masked emails/plan labels, not account aliases or raw errors. It is a startup opt-in, not a query parameter; `/usage` keeps its existing Codex enumeration and `/cost` is unchanged.
  - `GET /accounts` and `GET /accounts/<id>` discover saved provider token accounts and managed Codex accounts without fetching usage or exporting credentials. IDs are stable opaque lookup keys; `active` means the configured selection. Discovery includes saved accounts for disabled providers, excludes system/profile-home discovery, follows the same identity setting, and requires bearer authentication on non-loopback binds. See [account discovery](dashboard-api.md#account-discovery).
  - Web usage bars follow the app's **Usage bars fill** setting, read per request on macOS. Dashboard snapshots from
    both `serve` and `codexbar dashboard` expose it as `host.usageBarsShowUsed`. An absent setting defaults to remaining
    percentages, including on Linux; earlier web dashboards always showed used percentages. Quota values are unchanged.
  - Without `--all-accounts`, dashboard snapshot identity follows the app's "Hide personal information" setting when `--identity` is absent: the toggle on redacts email local parts, off keeps full emails. The setting is read per request, so a change applies without a serve restart. Pass `--identity redacted` or `--identity full` to pin the mode and ignore the app setting, especially when responses cross a network.
  - `--host <host>` accepts `localhost` or an IPv4 address and defaults to `127.0.0.1`; `localhost` is normalized to `127.0.0.1`. Binding a non-loopback host requires a dashboard token **and** `--allow-plain-http` (see `docs/dashboard-api.md` for the threat model).
  - `--port <port>` defaults to `8080`.
  - `--refresh-interval <seconds>` defaults to `60` and controls the in-memory response cache TTL.
  - The dashboard refreshes as soon as an overdue tab becomes visible, even if the browser delayed its timer.
  - `--request-timeout <seconds>` defaults to `30` and bounds each request before returning `504 Gateway Timeout`; use `0` to keep waiting indefinitely. Slow builds continue past the deadline, commit their finished result to the cache, and feed any same-config request already waiting so a 504 self-heals on retry.
  - `--dashboard-token <token>` sets the static bearer token for `GET /dashboard/v1/snapshot`. Prefer the `CODEXBAR_DASHBOARD_TOKEN` environment variable (it wins over the flag; a flag value leaks via `ps`). Empty or whitespace-only tokens are startup errors. Without a token the snapshot route fails closed with `401`.
  - On a **non-loopback** host the token gates **all data routes** — `/usage`, `/cost`, and `/dashboard/v1/snapshot` all require `Authorization: Bearer YOUR_TOKEN`, so account data is never exposed to the network unauthenticated. The static web UI at `/` and `/health` are always open. On the default loopback bind, `/usage` and `/cost` stay unauthenticated.
  - `--allow-plain-http` is the explicit acknowledgment that the bearer token crosses the network **in cleartext on every request** when serving on a non-loopback host. `serve` refuses to start on a non-loopback host without it.
  - Usage, cost and dashboard requests read the provider config file each time. When the bytes match, the server reuses the last decoded config and its cache key. Provider toggles and source changes apply without restarting `serve`.
  - Add `allAccounts=true` to `/usage` to collect all configured token accounts, matching `usage --all-accounts`. `1` and `yes` are also accepted, case-insensitively. Single-account and all-account responses use separate caches; omitting the query keeps the existing account selection.
  - Forced refreshes also prune expired response variants, so repeated configuration changes do not retain obsolete snapshots indefinitely.
  - Transient refresh failures fall back to the last good response for up to ten refresh intervals (minimum five minutes) so polling clients do not flicker between data and errors; disabled when `--refresh-interval 0`.
  - After a cached usage or cost response expires, `serve` returns the last-good response immediately while rebuilding it in the background. Dashboard snapshots wait for a rebuild after their normal refresh interval, including when returning to a previously cached used/remaining mode; request deadlines and last-good fallback on failure still apply. `--refresh-interval 0` keeps every request blocking.
  - Dashboard snapshots and `/cost` join an in-flight provider cost scan when configuration, reporting dates, time zone, and Pi accounting match. The dashboard's fixed 30-day window remains separate from a different saved `/cost` period.
  - Add `refresh=1` to `/usage` or a full `/dashboard/v1/snapshot` request to wait for a new usage measurement inside the cache interval. Concurrent requests join an active measurement, and forced usage measurements wait at least five seconds between starts for each provider, including across those two endpoints. Normal authentication, deadlines, and last-good fallback still apply; shell-only dashboard requests remain metadata-only.
  - On glibc Linux, `serve` periodically returns freed heap pages to the operating system (30-second maintenance interval). Allocator arena settings remain controlled by the environment. macOS and musl keep their normal allocator behavior.
  - The default loopback bind rejects non-loopback `Host` headers; a configured non-loopback `--host` additionally accepts its own name. No CORS, TLS, or daemon mode.
  - Endpoints: `GET /` (web UI), `GET /health`, `GET /usage`, `GET /usage?provider=<id|both|all>`, `GET /cost`, `GET /cost?provider=<id|both|all>`, `GET /dashboard/v1/snapshot` (plus `provider=<id>` and `detail=<full|shell>`).
  - `GET /dashboard/v1/snapshot` requires `Authorization: Bearer YOUR_TOKEN`; responses (and all `401`s) carry `Cache-Control: no-store`. The token is never accepted via query string. See `docs/dashboard-api.md` for the payload contract.
    - `--user-plugins redacted` includes enabled user plugins in authenticated dashboard snapshots, with generic labels and numerical details. `--user-plugins full` also shares the plugins' formatted labels and values with authorized clients. The option is off by default and independent of `--identity`. Only previously approved plugins can fetch usage, and browser-cookie plugins still require the Mac app.
  - `GET /health` returns `{"status":"ok"}` plus a `version` field with the running build (e.g. `"0.37.2"`) when resolvable; clients can compare it against `codexbar --version` to detect a `serve` process still running an older binary after an update.
  - Codex usage responses include every visible Codex account, matching the menu bar switcher.
- `codexbar cache clear` clears local CodexBar caches.
  - `--cookies` removes cached browser-cookie headers from the CodexBar Keychain cache.
  - `--cookies --provider <id>` removes browser-cookie cache entries for that provider, including managed Codex account scopes.
  - `--cost` removes local cost caches and the Codex usage database, including any remaining legacy copy.
    CodexBar can rebuild history from readable plain and compressed Codex rollouts. Clearing the ledger loses
    usage whose source is missing or unreadable and can require a long [archive backfill](codex.md).
    For a symlinked database, the command removes the link. A target outside CodexBar’s storage directories
    remains on disk and may still contain history.
  - `--all` clears cookies, cost caches and stored usage history. `--provider` is cookie-only and cannot be combined with `--cost` or `--all`.
- `codexbar cookie refresh` ignores the provider's current cookie caches while importing a replacement through its web strategy. A failed or interrupted import leaves existing cookies intact.
  - `cookie refresh --all` reports app-only browser imports (LongCat and MiniMax) as skipped before checking Keychain access. Naming either provider directly returns an argument error. Refresh in the app or supply a manual cookie for CLI usage.
  - Choose exactly one of `--provider <id>` or `--all`; provider support comes from shared browser-cookie metadata rather than a fixed CLI list.
  - Prompt-capable Chromium imports require `--allow-keychain-prompt`. Without it, the command fails before cache mutation with an interactive-retry hint.
  - Selected-profile providers use only their configured browser for that check. Safari needs no Chromium Keychain acknowledgment; a validated nonpersistent refresh succeeds without storing cookies.
  - A six-hour Keychain-denial cooldown also applies to menu and settings Refresh actions; only that explicit acknowledgment flag bypasses it. The command shares one interactive browser read across its selected providers. Output never includes cookie values.
  - Classified provider failures distinguish rejected sessions, permissions, rate limits, outages, network errors, and unreadable responses. Missing credentials retain the browser sign-in hint; disabled or denied Keychain access takes precedence. Hints never echo raw provider error messages.
  - Providers configured for Manual or Off cookie sources are skipped.
- `codexbar guard --provider <id>` gates automation on one provider's remaining quota.
  - `--min-remaining <percent>` sets the inclusive threshold (default: `10`; valid range: `0...100`).
  - `--window session|weekly` selects the primary/session window or secondary/weekly window (default: `session`).
  - `--timeout <seconds>` bounds the complete fetch (range: `0...86400`; default: `60`; `0` disables this guard-level deadline while provider-specific timeouts still apply).
  - `--json` emits the provider, window, remaining quota, threshold, decision, unavailable reason, and exit code; add `--pretty` for formatted JSON.
  - Stable guard exit codes: `0` means safe, `1` means below threshold, `64` (`EX_USAGE`) means invalid arguments, and `69` (`EX_UNAVAILABLE`) means the quota could not be checked or the selected window is unavailable. `--fail-open` changes only unavailable results from `69` to `0`; JSON still reports `decision: "unknown"` and the reason.
  - Guard fetches are read-only and use background interaction policy, matching `codexbar usage`; they never request interactive Keychain access.
- `--provider <id|both|all>` (default: enabled providers in config; falls back to defaults when missing).
  - Accepts raw IDs from `codexbar config providers --format json` as well as CLI names and aliases. For example, `alibabatokenplan` and `alibaba-token-plan` select the same provider; existing CLI names and aliases take precedence if names overlap.
  - Use a registered [provider ID](provider-ids.md) or CLI alias. Enabled providers and ordering live in the config file.
  - Grok Build (formerly Cursor) keeps the provider ID `cursor`; `grok-build` and `grokbuild` are aliases. See [Grok Build](cursor.md).
  - With three or more providers enabled, the default stays scoped to enabled providers; use `--provider all` to query
    every registered provider.
  - `--account <label>` / `--account-index <n>` / `--all-accounts` (token accounts from config, or all visible Codex accounts for Codex; requires a single provider).
  - `--no-credits` (hide Codex credits in text output).
  - `--pretty` (pretty-print JSON).
  - `--status` (fetch provider status pages and include them in output).
  - `--source <auto|web|cli|oauth|api|statusline>` (default: `auto`).
    - `auto`: provider-specific fallback order from `docs/providers.md`.
    - `statusline` (Antigravity) reads the last local quota captured by `codexbar antigravity-statusline`. See the [official CLI status line setup](antigravity.md#read-the-official-cli-status-line-offline).
    - `web`: web-only where that provider exposes an explicit web source; no CLI/API fallback. Browser import is macOS-only, while supported providers can use configured manual cookies on Linux.
    - `cli`: CLI/local-helper source where the provider exposes one (for example Codex RPC, Claude PTY, Kilo CLI fallback, Kiro CLI, local probes).
    - `oauth`: OAuth-backed source where supported (Codex, Claude, Vertex AI).
    - `api`: API-backed flow where supported; credentials may be API keys or existing tokens. See the complete [provider source table](providers.md#fetch-strategies-current) and each provider's guide for supported modes.
    - Output `source` reflects the strategy actually used (`openai-web`, `web`, `oauth`, `api`, `local`, `cli`, `claude-swap`, `tcr`, or provider CLI label; `codexbar-app` with `ageSeconds` when SSH falls back to the app's cache, see [SSH sessions](#ssh-sessions-macos)).
    - Codex web: OpenAI web dashboard (usage limits, credits remaining, code review remaining, usage breakdown).
        - `--web-timeout <seconds>` (default: 60)
        - `--web-debug-dump-html` (writes HTML snapshots to `/tmp` when data is missing)
    - Claude web: claude.ai API (session + weekly usage, account metadata, and prepaid Usage credits balance when
      available).
      CLI Auto falls back to the installed Claude executable when web credentials are unavailable (on Linux, readable
      Claude Code OAuth credentials are tried first). This foreground
      command delegates authentication to Claude Code; the app keeps its stricter prompt-free background availability
      gate for scheduled refreshes.
    - Command Code auto: `COMMAND_CODE_API_KEY`/config `apiKey` when set, otherwise commandcode.ai browser session cookies on macOS or a configured manual cookie on Linux. Explicit `api`/`web` pins that source.
    - OpenCode Go auto: local SQLite cost history on macOS and Linux with API usage-window enrichment when
      `OPENCODE_API_KEY` is configured, plus legacy manual-cookie web fallback.
    - Kilo auto: app.kilo.ai API first, then CLI auth fallback (`~/.local/share/kilo/auth.json`) on missing/unauthorized API credentials.
    - Linux: automatic browser import is not supported. Grok Build `auto`/`cli` can read the signed-in app token, including Grok Build and Grok Bot usage; explicit Grok Build `web` requires a manual cookie. Other local sources and configured manual-cookie paths remain available where documented.
    - Plugin HTTP failures return structured errors in Linux `usage --json` and `serve`; an unreachable provider does not terminate the CLI or server.
- Global flags: `-h/--help`, `-V/--version`, `-v/--verbose`, `--no-color`, `--log-level <trace|verbose|debug|info|warning|error|critical>`, `--json-output`, `--json-only`.
  - `--json-output`: JSONL logs on stderr (machine-readable).
  - `--json-only`: suppress non-JSON output; errors become JSON payloads.
- `codexbar config validate` checks the resolved config file for invalid fields.
  - `--format text|json`, `--pretty`, and `--json-only` are supported.
  - Warnings keep exit code 0; errors exit non-zero.
- `codexbar plugin secret set <plugin> <key>` reads a non-empty UTF-8 secret from piped stdin only (for example, `codexbar plugin secret set acme-usage API_KEY < secret-file`). It refuses interactive terminal input and never prints the value. Trailing line endings are removed. `codexbar plugin secret unset <plugin> <key>` removes the saved value; both commands accept `--json` for a secret-free result.
- Secret commands require an installed user plugin and a manifest setting declared `secure`. They replace only that plugin's losslessly decoded record in the app's private config file; every unrelated byte stays intact. Unsupported config versions, duplicate target records, and unreadable target schemas are refused. The store compares the original file bytes again under its write lock immediately before publishing; an intervening edit fails with `config changed, retry`.
- The app also rejects a pending save when its disk baseline has changed, including during quit. The config watcher reloads the rotated value; retry any rejected local edits after reload. Concurrent changes to the same secret never silently overwrite the earlier published change. Environment secret overrides still take precedence for CLI fetches.
- `codexbar config dump` prints normalized config JSON with secrets redacted by default. `--show-secrets` explicitly includes raw credentials; `--pretty` formats the output.
- `codexbar hooks list` shows the local hook configuration; `--format json` and `--pretty` are supported.
- `codexbar hooks enable|disable` changes the explicit top-level opt-in switch in the local config file.
- `codexbar hooks test <event> --provider <id>` invokes matching enabled rules with a representative event. Hook
  commands run directly without a shell and receive `CODEXBAR_*` variables plus JSON on stdin. `--format json` and
  `--json-only` return structured per-rule results. See
  `docs/configuration.md#external-event-hooks` for the event, payload, timeout, and security contract.
- The macOS app and `hooks watch` emit `usage_updated` after a successful current refresh, throttled to at most
  one attempt per 600 seconds for each provider/account. Its primary and secondary positional quota windows include their cadence in
  minutes. Synthetic placeholder windows are omitted. When the provider reported a raw plan identifier, the same
  payload also carries `plan`, `planSource`, and `planObservedAt`; see the sampled plan-observation contract in
  `docs/configuration.md#external-event-hooks`.
- `codexbar hooks watch` polls enabled providers and fires matching hooks on real quota and status transitions.
  Without it, hook rules only ever fire from the macOS app, so a headless install can configure hooks that never run.
  - `--interval <seconds>`: poll period. Default `300`, minimum `60`; a smaller value is rejected rather than
    clamped, because each tick fetches every selected provider. Nonfinite values and intervals that cannot fit the
    rounded nanosecond sleep timer are also rejected before config reads or provider fetches.
  - `--provider <id|both|all>`: restrict polling; repeatable. Defaults to every enabled provider. `both` selects the primary providers; `all` selects every registered provider, including providers not enabled in the config.
  - `--format json`/`--json`/`--pretty`: emit each attempted event as JSON, excluding throttled candidates.
  - Events are edge-triggered against the previous poll, so a condition that merely persists (a saturated window,
    an ongoing outage) does not re-fire every tick. State is in-memory only: a restart re-establishes baselines and
    the first poll establishes each lane's transition baseline. A successful first poll can immediately attempt
    `usage_updated`. Repeated attempts within 600 seconds are dropped, including after command failure; no latest-value
    queue or trailing delivery is scheduled. Private account throttle keys are never included in event payloads.
  - Run `watch` as one continuous process. Repeated one-shot invocations cannot preserve transition baselines or event
    rate limits between polls.
  - Runs read-only, like `codexbar guard`: it never prompts for credentials. A failed refresh reports
    `refresh_failed` with a coarse category (`timeout`, `offline`, `auth_required`, `network_error`) and never
    forwards the raw provider error.
  - Stops cleanly on `SIGINT`/`SIGTERM`/`SIGHUP`.

### Export a usage snapshot PNG (macOS)

```sh
codexbar snapshot --output ./usage.png
```

Run this from the same macOS login session as the running CodexBar app. If both release and debug builds are running, the command uses the release build. It exports the app's Share Usage Snapshot card using the current Usage & Spend data and appearance. The parent directory must exist, and an existing file at that path is replaced on success. If no shareable data is available, refresh Usage & Spend in the app and retry.

### Token accounts
The CLI reads multi-account tokens from the same resolved config file as the app.
- Select a specific account: `--account <label>` (matches the label/email in the file).
- Select by index (1-based): `--account-index <n>`.
- Fetch all accounts for the provider: `--all-accounts`.
Account selection flags require a single provider (`--provider claude`, etc.).
For Claude, token accounts accept either `sessionKey` cookies or OAuth access tokens (`sk-ant-oat...`).
OAuth usage requires the `user:profile` scope; inference-only tokens will return an error.

### Codex accounts
For Codex, `--all-accounts` and `codexbar serve` enumerate the same visible accounts as the app switcher:
managed Codex accounts from `managed-codex-accounts.json` plus the live system account when present.
Each fetch is scoped to that account's Codex home before the normal Codex web/OAuth/CLI strategy runs, and JSON
payloads include the visible account label in `account`.

### Cost JSON payload
`codexbar cost --format json` emits an array of payloads (one per provider).

The saved app reporting period applies by default. `--period month-to-date|all` selects a calendar month or available source history; `--days N` always overrides it with rolling days. `/cost` follows the saved selection without restarting the server. See [cost reporting periods](cost-reporting-periods.md).

- `reportingPeriod`, `historyLabel`: semantic selection and its display label; `totals` describes that selected window.
- `provider`, `source`, `updatedAt`. Claude and Codex log scans report `local`. For successful Grok Build results (`provider: "cursor"`), both `codexbar cost` and `/cost` report `web` for dashboard data and `local` for a Tokscale cache fallback.
- `sessionTokens`, `sessionCostUSD`
- `last30DaysTokens`, `last30DaysCostUSD`: for histories longer than 30 days, totals for the latest 30 local calendar dates ending at `updatedAt` (today and the preceding 29 days). Histories of 30 days or fewer retain their available/requested-history totals. Missing amounts remain unavailable.
- `historyCoverageIsEstablished`: `true` when the displayed Codex history covers the requested window, including an established same-scope snapshot retained while a newer bounded scan catches up; `false` when only incomplete history is available.
- Grok Build only: `meteredCostUSD` — what the Grok Build plan actually deducts over the full requested window, alongside the API-rate estimate in `totals.totalCost`.
- `daily[]`: `date`, `inputTokens`, `outputTokens`, `cacheReadTokens`, `cacheCreationTokens`, `totalTokens`, `totalCost`, `modelsUsed`, `modelBreakdowns[]` (`modelName`, `cost`)
- Codex, Claude, and Pi: `projects[]`: `name`, `path`, `totalTokens`, `totalCost`, `daily[]`, `modelBreakdowns[]`, `sources[]` (always empty for Pi)
- `totals`: `inputTokens`, `outputTokens`, `cacheReadTokens`, `cacheCreationTokens`, `totalTokens`, `totalCost`. These totals, `daily[]`, and `projects[]` retain the full requested window described by `historyDays`.
- Claude/Vertex preliminary proxy records without final usage are excluded from totals. A positive optional `incompleteRequestCount` appears on the provider, `totals`, affected `daily[]`, and affected `modelBreakdowns[]`; complete-only payloads keep their previous shape. Known amounts remain partial subtotals, while incomplete-only amounts stay unavailable. Text output and the web dashboard mark these subtotals **Incomplete**. Usage & Spend exports include the same optional count on affected currency groups, providers, and model rows.
- `error`: structured provider error when a fetch fails (for example Grok Build requested while its cookie source is Off).

## Manage the HTTP server from the Mac app

In **Settings → Advanced → HTTP server**, enable the server, generate a token,
and click **Apply**. Defaults are off, `127.0.0.1:8080`, a 60-second cache,
a 30-second request timeout, and redacted dashboard identity. Apply saves the settings
and restarts only the app's own bundled CLI helper. A terminal-started server is
independent; a port conflict appears as a startup failure in Settings.

For a phone or another device, bind to the Mac's VPN/Tailscale IPv4 address, or
`0.0.0.0` to listen on every IPv4 interface. Non-loopback listening requires a token
and explicit acceptance of unencrypted HTTP. The server exposes usage, cost, account and
project information, never provider credentials. Dashboard identity controls affect
account discovery and snapshots; `/usage` and `/cost` retain their CLI payloads. The token is a credential for that
information: anyone holding it can read those endpoints. Use an encrypted VPN or
Tailscale connection; do not expose this HTTP listener directly to the internet.
When binding `0.0.0.0`, replace that address in the copied URL with the Mac's actual
VPN/Tailscale address on the remote device.

Open the copied dashboard URL in the phone's browser and enter the token. API clients
send `Authorization: Bearer <token>` to `/usage`, `/cost`, or
`/dashboard/v1/snapshot`; no provider login is needed on the remote device. The Mac
must remain awake with CodexBar running. Quitting CodexBar stops its managed server;
reopening starts it again if enabled. **Show**, **Generate**, and **Copy** manage the
token locally. After generating a replacement, click Apply and update your clients.
The token and server settings live in the owner-only `http-server.json` beside the
app's resolved provider config, outside CodexBar's sync and settings export payloads.

The built-in server speaks HTTP, not HTTPS. An iOS app may need an explicit App
Transport Security policy for a trusted VPN HTTP endpoint. For HTTPS, use a separately
configured TLS reverse proxy and a certificate trusted by the device (publicly trusted,
or a self-signed certificate explicitly installed and trusted). Keep bearer
authentication enabled through that proxy. A proxy forwarding to loopback must expose
only token-gated dashboard routes, or enforce its own authentication for `/usage` and
`/cost`, which remain unauthenticated on loopback. This setting does not install certificates,
configure a proxy, or change the behavior of a separate `codexbar serve` command.

## Example usage
```
codexbar                          # text, respects app toggles
codexbar --provider claude        # force Claude
codexbar --provider all           # query all registered providers
codexbar --format json --pretty   # machine output
codexbar --format json --provider both
codexbar cost                     # saved app period, otherwise 30 days + today
codexbar cost --period month-to-date --json
codexbar cost --period all --json
codexbar cost --days 90           # choose a 1...365 day cost window
codexbar cost --provider codex --group-by project
codexbar cost --provider codex --group-by session
codexbar cost --provider claude --group-by project
codexbar cost --provider pi --group-by session
codexbar cost --provider claude --format json --pretty
codexbar guard --provider codex --min-remaining 20 --window weekly --json
codexbar cost --provider grok     # Grok CLI local API-equivalent estimate
codexbar cost --provider cursor   # Grok Build cost (API-rate + metered when available)
codexbar dashboard | jq '.providers[] | {id, windows, error}'
codexbar serve --port 8080        # localhost HTTP JSON server
codexbar serve --request-timeout 0 # disable serve request deadlines
CODEXBAR_DASHBOARD_TOKEN=YOUR_TOKEN codexbar serve # token-gated dashboard snapshot
CODEXBAR_DASHBOARD_TOKEN=... codexbar serve --host 0.0.0.0 --allow-plain-http # LAN, cleartext accepted
COPILOT_API_TOKEN=... codexbar --provider copilot --format json --pretty
codexbar --status                 # include status page indicator/description
codexbar --provider codex --source oauth --format json --pretty
codexbar --provider codex --source web --format json --pretty
codexbar --provider codex --all-accounts --format json --pretty
codexbar --provider claude --account steipete@gmail.com
codexbar --provider claude --all-accounts --format json --pretty
codexbar --json-only --format json --pretty
codexbar --provider gemini --source api --format json --pretty
KILO_API_KEY=... codexbar --provider kilo --source api --format json --pretty
MOONSHOT_API_KEY=... codexbar --provider moonshot --source api --format json --pretty
codexbar config validate --format json --pretty
codexbar config dump --pretty
printf '%s' "$OPENAI_ADMIN_KEY" | codexbar config set-api-key --provider openai --stdin
pbpaste | codexbar config set-cookie --provider claude --stdin
codexbar config clear-credential --provider claude --cookie
codexbar config enable --provider grok
codexbar config set-source --provider claude --source cli
codexbar config set-source --provider claude --source auto
codexbar cache clear --cookies
codexbar cache clear --cookies --provider claude
codexbar cache clear --all --format json --pretty
codexbar cookie refresh --provider opencodego --allow-keychain-prompt
```

`config set-source` writes the provider's `source` in the resolved config file, using the same
store as Settings. It accepts the provider names and aliases used by `config enable`, and rejects
sources not offered by that provider's fetch plan. `--source auto` removes the override. Provider
enablement, credentials, and other config fields are preserved. JSON output includes `provider`,
`displayName`, `enabled`, `source`, and `configPath`; `source` reports `auto` after clearing an override.
Invalid arguments are rejected before reading or writing the config, leaving any existing file byte-identical.
Successful writes use the shared store's normal defaults and JSON formatting; setter output contains no credentials.

### Sample output (text)
```
== Codex 0.6.0 (codex-cli) ==
Session: 72% left [========----]
Pace: 12% in deficit | Expected 16% used | Projected empty in 2h 30m
Resets today at 2:15 PM
Weekly: 41% left [====--------]
Pace: 6% in reserve | Expected 47% used | Lasts until reset
Resets Fri at 9:00 AM
Credits: 112.4 left

== Claude Code 2.0.58 (web) ==
Session: 88% left [==========--]
Pace: On pace | Expected 13% used | Lasts until reset
Resets tomorrow at 1:00 AM
Weekly: 63% left [=======-----]
Pace: On pace | Expected 37% used | Runs out in 4d
Resets Sat at 6:00 AM
Sonnet: 95% left [===========-]
Account: user@example.com
Plan: Pro

== Kilo (cli) ==
Credits: 60% left [=======-----]
40/100 credits
Plan: Kilo Pass Pro
Activity: Auto top-up: visa
Note: Using CLI fallback
```

### Sample output (JSON, pretty)
```json
{
  "provider": "codex",
  "version": "0.6.0",
  "source": "openai-web",
  "status": { "indicator": "none", "description": "Operational", "updatedAt": "2025-12-04T17:55:00Z", "url": "https://status.openai.com/" },
  "usage": {
    "primary": { "usedPercent": 28, "windowMinutes": 300, "resetsAt": "2025-12-04T19:15:00Z" },
    "secondary": { "usedPercent": 59, "windowMinutes": 10080, "resetsAt": "2025-12-05T17:00:00Z" },
    "tertiary": null,
    "updatedAt": "2025-12-04T18:10:22Z",
    "identity": {
      "providerID": "codex",
      "accountEmail": "user@example.com",
      "accountOrganization": null,
      "loginMethod": "plus"
    },
    "accountEmail": "user@example.com",
    "accountOrganization": null,
    "loginMethod": "plus"
  },
  "pace": {
    "primary": { "stage": "ahead", "deltaPercent": 12, "expectedUsedPercent": 16, "willLastToReset": false, "etaSeconds": 9000, "summary": "12% in deficit | Expected 16% used | Projected empty in 2h 30m" },
    "secondary": { "stage": "slightlyBehind", "deltaPercent": -6, "expectedUsedPercent": 47, "willLastToReset": true, "summary": "6% in reserve | Expected 47% used | Lasts until reset" }
  },
  "credits": { "remaining": 112.4, "updatedAt": "2025-12-04T18:10:21Z" },
  "antigravityPlanInfo": null,
  "openaiDashboard": {
    "signedInEmail": "user@example.com",
    "codeReviewRemainingPercent": 100,
    "creditEvents": [
      { "id": "00000000-0000-0000-0000-000000000000", "date": "2025-12-04T00:00:00Z", "service": "CLI", "creditsUsed": 123.45 }
    ],
    "dailyBreakdown": [
      {
        "day": "2025-12-04",
        "services": [{ "service": "CLI", "creditsUsed": 123.45 }],
        "totalCreditsUsed": 123.45
      }
    ],
    "updatedAt": "2025-12-04T18:10:21Z"
  }
}
```

Grok purchased Extra Usage Credits appear in usage JSON as `usage.providerCost.balance` with
`currencyCode: "USD"` when the CLI proxy supplies a valid wallet. The amount is dollars (`1446` cents → `14.46`),
separate from quota percentages; zero is retained and unavailable or invalid balances are omitted. The balance-only
`used`/`limit` fields are zero and do not describe spending or a budget. See [Grok](grok.md#purchased-credits-in-cli-json).

An explicit unrecognized `--provider` value in `usage`, `cost`, `cards`, or `diagnose` is an argument error
(exit 1; commands supporting JSON report `kind: "args"`). Omitting `--provider` still uses the enabled providers; valid names,
aliases, `both`, and `all` retain their existing meanings.

## Exit codes
- 0: success
- 2: provider missing (binary not on PATH)
- 3: provider response parse/format error
- 4: CLI timeout
- 1: command routing/argument error or unexpected failure

`codexbar guard` uses `64` for invalid arguments; its other exit codes are listed above.

For `codexbar dashboard`, `0` includes a valid partial snapshot whose provider rows contain errors. The command exits
non-zero only when it cannot produce a valid snapshot document.

## Notes
- CLI uses the config file for enabled providers, ordering, and secrets.
- Ordinary `usage` fetches use noninteractive browser-cookie access, with or without a TTY. Browser Safe Storage
  access requiring a new grant is skipped; missing sessions fall back or return a provider error.
- On macOS, set `CODEXBAR_DISABLE_KEYCHAIN_ACCESS=1` in the CLI launcher's environment to block CodexBar-owned
  Keychain operations and Chromium Safe Storage decryption. Provider-owned CLIs may still use their own credentials
  and prompt. See [CLI and external dashboards](keychain-prompts.md#cli-and-external-dashboards) for setup and the
  relationship to the app preference.
- CLI binary discovery checks explicit overrides, captured login PATH, inherited PATH, and known install paths before falling back to an interactive shell probe.
- Directory candidates, including symlinks to directories, are ignored; symlinks to executable files remain supported.
- Automatic executable discovery and child PATHs use absolute directories only; empty, `.` and relative entries are ignored. Install CLIs in an absolute PATH directory. Explicit executable overrides and shell startup files remain trusted user configuration.
- Bundled helpers and plugin resources are located relative to the resolved running executable, including symlinked CLI installations, rather than the invocation directory.
- Shell discovery drains stdout and stderr within its existing timeout, but rejects incomplete captures and stdout larger than 1 MiB instead of parsing a truncated path. Keep shell startup output quiet if automatic binary discovery fails.
- Reset lines follow the in-app reset time display setting when available (default: countdown).
- Text output uses ANSI colors when stdout is a rich TTY; disable with `--no-color` or `NO_COLOR`/`TERM=dumb`.
- Copilot CLI queries require an API token via config `apiKey` or `COPILOT_API_TOKEN`.
- OpenAI API charts require an Admin API key for organization costs/usage. Normal API keys can only use the legacy balance fallback.
- Claude Admin API charts require an Anthropic Admin API key (`sk-ant-admin...` or `ANTHROPIC_ADMIN_KEY`).
- Codex CLI `auto` tries the OpenAI web dashboard, then Codex CLI RPC/PTy; the app’s Codex `auto` path prefers OAuth when credentials are present, then CLI.
- Claude CLI `auto` tries web, then CLI PTY; the app’s Claude `auto` path prefers OAuth, then CLI, then web.
- Kilo text output splits identity into `Plan:` and `Activity:` lines; in `--source auto`, resolved CLI fetches add
  `Note: Using CLI fallback`.
- Kilo auto-mode failures include a fallback-attempt summary line in text mode (API attempt then CLI attempt).
- OpenAI web requires a signed-in `chatgpt.com` session in a supported browser or a manual cookie header. No passwords are stored; CodexBar reuses cookies.
- Safari cookie import may require granting CodexBar Full Disk Access (System Settings → Privacy & Security → Full Disk Access).
- The `openaiDashboard` JSON field is normally sourced from the app’s cached dashboard snapshot; `--source auto|web` refreshes it live via WebKit using a per-account cookie store.

## SSH sessions (macOS)

When the login keychain is locked, keychain-backed providers can fail over SSH while the app has fresh
numbers. Set `"shareUsageWithCLI": true` in `config.json` (off by default) and the app writes a private cache
(`~/Library/Application Support/CodexBar/CLIUsageCache/usage.json`, `0600` in a `0700` directory) holding rate
windows (including extra quota rows) and fetch times, without credentials, costs, or account identity. Provider-supplied text such as reset descriptions and
window titles is stored as received. In a non-GUI session, when a default-account
fetch without `--source` hits a locked keychain and ends with a missing-credential or cookie-access error (for example
`No Claude session key found in browser cookies.`), `usage` and `cards` report the app's
numbers instead (at most one hour old, excluding windows that have reset) as `"source": "codexbar-app"` with `"ageSeconds"` (whole seconds since the app fetched them). Other failures (timeouts, parse errors, HTTP rejections), token
accounts, managed Codex accounts/profile homes, explicit account selections, and GUI sessions keep their normal behavior.
Future-dated, corrupt, incorrectly owned, non-private, and symlinked cache files are ignored. Disabling sharing removes
the file; providers that no longer have an eligible default-account snapshot are withdrawn on the next publication.

## Managed Codex accounts (macOS)

`codexbar codex-accounts list --json` lists managed account UUIDs, emails, and whether each readable
saved identity matches the current system authentication. It never emits tokens or private home paths.

`codexbar codex-accounts promote <uuid-or-email>` explicitly promotes one managed account to system
authentication. Use the exact UUID when several accounts share an email. Promotion preserves the
current live credentials in their managed account (or imports that account) before publishing the
target's authentication through the private atomic writer. Missing, unreadable, conflicting, or
workspace-mismatched state fails without replacing live authentication. Participating app/CLI
account-store writers share a nonblocking process lock and report contention rather than waiting for
each other. The operating system releases the lock if a process exits or crashes; do not delete the
lock file. A changed live or selected managed auth file detected before replacement requires retrying
the operation. External writers do not share this lock, so avoid running `codex login` concurrently.

This command does not add accounts, sign in, rotate accounts automatically, change the app's display
selection, or restart existing Codex processes. Already-running processes may retain their old identity.
External Codex clients do not participate in CodexBar's process lock.

Both commands use local account metadata and auth files only: they do not access Keychain, import
browser cookies, or make provider requests. `CODEX_HOME` selects the system destination; the managed
account list still comes from CodexBar's account store for the current macOS user.
The destination must be separate from every managed home, including symlink aliases, so preservation
cannot be overwritten by the promotion itself. If it is a managed home, unset `CODEX_HOME` or choose
a separate live home before promoting.

Promotion does not renew expired credentials. Use **Reauthenticate** on the affected managed row in
Settings → Providers → Codex, or run `CODEX_HOME='/absolute/path/to/that/managed/home' codex login`
with that account's existing home and select the intended workspace. Ordinary browser login remains
available when device-code login is disabled. There is no `codex-accounts reauth` command or automatic
managed-workspace renewal: a safe CLI flow also needs staged login, post-login identity/workspace
validation, and a locked commit that rejects a removed or changed account.

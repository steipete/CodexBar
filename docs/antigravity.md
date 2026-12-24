---
summary: "Antigravity quota through the documented agy CLI, opt-in statusLine snapshots, and offline history."
read_when:
  - Adding or modifying the Antigravity provider
  - Debugging documented CLI quota reports or statusLine snapshots
  - Adjusting Antigravity menu labels or model mapping
---

# Antigravity provider

## Supported quota sources

Auto reads these sources in order:

1. `agy usage --json`, using agy's own signed-in account.
2. The local CLI statusLine snapshot, if the user has configured the callback below.
3. The existing offline conversation count. This is history, not measured quota.

Install `agy` v1.5.22 or later (`brew install --cask antigravity-cli`). With **Usage source → Auto**, use
**Login with Google** in the Antigravity menu or **Open Terminal** in the provider settings. This opens
[`agy login`](https://antigravity.google/docs/cli/reference/) in your selected terminal using the same
executable as the quota check. Complete sign-in there, then refresh CodexBar. The terminal uses its own
environment and agy handles the entire session. CodexBar never reads login output or credentials.
Background refreshes and the passive statusLine source never start sign-in. If a sign-in error causes Auto
to show a cached statusLine snapshot, the diagnostic includes the command to reconnect.

`ANTIGRAVITY_CLI_PATH` can select an executable. An invalid explicit
path does not fall through to another installation. Older or unrecognized versions show
“Update agy to v1.5.22 or later”; CodexBar does not fall back to `-p /usage`.
An offline fallback retains the CLI failure as a safe diagnostic.

[Google's usage documentation](https://antigravity.google/docs/cli/commands/usage/) documents
`agy usage --json` for scripts from v1.5.22 and says its output matches `agy -p "/usage"`.
The command is unavailable with Gemini API-key authentication. The quota parser accepts the established
successful `command.name: "usage"` / `command.data.groups` report and a direct `groups` payload, with
snake-case or camel-case quota fields. Reset times accept ISO-8601 with or without fractional seconds.
A zero or pre-epoch timestamp means no scheduled reset. The percentage stays visible, generic reset tokens
show a dash, and pinned timers disappear. Unknown or disabled allowances remain unavailable.
Google does not document an approved third-party polling interval; CodexBar retains its existing refresh cadence.

The command runs with closed stdin in a private temporary working directory, with a 90-second timeout,
a 1 MiB output limit, cancellation and descendant cleanup. Per-child `AGY_CLI_DISABLE_AUTO_UPDATE=true`
disables automatic CLI updates. Browser-launch guards prevent a signed-out refresh from opening a login browser.
Raw subprocess diagnostics are classified rather than displayed, so they cannot expose account URLs or stderr.
No model prompts, internal RPCs, quota-server/CSRF discovery, managed agy sessions, or direct quota HTTP requests run.

## Upgrade from OAuth or local API sources

CodexBar no longer offers Google OAuth login, saved-account live switching, scoped credential staging,
or quota reads from the app, IDE, or CLI's internal servers. The Antigravity app alone no longer supplies live quota.
These changes follow [Google's Antigravity terms](https://antigravity.google/terms), which restrict direct
third-party use of Antigravity credentials and permit supported interfaces of the unmodified runtime.
No CodexBar-caused account suspension has been established.

Saved OAuth and Local API / agy CLI choices migrate to Auto. An explicitly configured statusLine source
stays passive. Quota belongs only to the active agy session; the documented usage report does not establish
an account identity. CodexBar does not label it with an old saved Google account. Provider widgets show this
ambient reading; account widgets cannot publish it as verified per-account usage and old account pins become
unavailable. Local cost history, quota history, and burndown charts are preserved.

On app launch CodexBar deletes only its own `~/.codexbar/antigravity/oauth_creds.json`, the Antigravity entry
in its legacy `token-accounts.json`, and Antigravity token accounts in each loaded config path. Cleanup is file-only
and retries after a failure. Redirected credential directories are left dormant rather than following symlinks.
Cleanup uses file-only removal and leaves a directory at the credential path untouched.
It never reads, changes, or deletes agy's or Google's credentials or settings.
Automatic file cleanup runs when the app launches. For CLI-only installations or an old config restored after
migration, manually remove the retired CodexBar file and only its Antigravity account records; the CLI ignores them.
No Keychain cleanup or access is attempted. If an older installation left a CodexBar-owned Antigravity item in
Keychain, it remains dormant: open Keychain Access, verify that the item belongs to CodexBar and Antigravity,
and remove only that item manually. Do not remove Google's or agy's login items.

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
The macOS menu retains the compact idle-family filter; provider details retain every reported family.
Explicit CLI `--status` requests can still fetch the public service status.
Other providers keep their configured refresh cadence.

If capture fails, check the callback's error output, fix the reported input or storage problem, then retry it.
Re-enable the status line or restart `agy` if repeated failures disabled the callback for the session.

## UI mapping

The menu, CLI, dashboard and provider widgets retain the Gemini and third-party five-hour and weekly
allowances supplied by the CLI. Missing quota is unavailable, never zero usage. Offline counts are labeled
Offline and have unknown quota. The provider has no OAuth account picker or inferred app-version row.

For third-party quotas, the explicit `Models within this group:` list in `agy usage --json` takes precedence
over the group name. A Claude-only list shows **Claude** even when the name still says “Claude and GPT models”.
Without a model list, CodexBar uses the group name. Mixed groups keep **Claude/GPT**. These labels share the
same bucket IDs, so saved percentages, clocks and quota history stay attached to their original windows.

- If the CLI disables a five-hour allowance with a valid percentage and reports zero weekly quota left
  in the same group, the menu and provider settings show **Weekly limit reached** instead of a percentage.
  Missing readings stay **Unavailable**. Dashboard JSON uses null percentages for unavailable summary rows.
- Weekly reset confetti, notifications and hooks wait for the previous reset time to pass and a new future
  reset time to appear. Crossing back below 1% within the same week does not count. When the source supplies
  no reset times, the detector still uses the drop from above 1% to 1% or less.
- Menu-bar layout Session and Weekly tokens independently select the most constrained known quota-summary row for
  each cadence across model families. They do not use the Gemini and Claude/GPT family representatives, which can
  represent different cadences. Unknown or missing summary cadences remain unavailable; snapshots without summary
  rows retain the standard cadence fallback. Automatic selection, its exhausted-quota option, and explicit family
  metrics retain their existing selection policies.
- In the two-bar menu icon, selecting a named **Menu bar metric** such as **Gemini 5-hour** or **Gemini weekly**
  pins both bars to that family. The top bar tracks five-hour quota and the bottom bar tracks weekly quota.
  Missing allowances stay unavailable. Automatic and generic metrics still compare families for each bar.
- The **Menu bar metric** picker calls its generic choices **Session** and **Weekly**, matching their cadence
  selection across families. Choosing one rewrites every top-level generic percentage; it does not select a family
  or change reset tokens. Use Layout for a mixed pair.
- To pin one family's quotas, open **Settings → Display → Menu Bar → Layout**, select **Antigravity**, and add
  **Gemini 5-hour %** plus **Gemini weekly %**, or the corresponding **Claude/GPT** choices from Usage. Add a
  **Line break** for a stacked display. When the visible percentages all refer to one family, pinned chips
  use short labels such as `5h` and `W`. When both families appear, even across rows or through a generic
  percentage, pinned chips show `G` for Gemini and `C`, `GPT` or `C/G` for the reported third-party group.
  Pace and hidden chips do not count.
  Labels are localized and VoiceOver keeps the full titles. These choices appear when the corresponding known
  quota-summary windows are available. A saved token shows a dash for a missing or unknown family allowance,
  without borrowing another cadence or family. The generic **Weekly %** still shows the most constrained family.
  When usage ties, session and weekly chips, reset times, and pace follow Gemini; higher usage still takes priority.
  In Time, choose **Gemini 5-hour: Resets in** and **Gemini weekly: Resets in** beside the corresponding
  percentages to pin both lines to that family's own buckets. The Claude/GPT choices work the same way.
  Each named **Resets in** choice has a matching **Reset at** clock (for example, **Gemini weekly: Reset at**),
  and both hide with their separator if that bucket lacks a reset time, without borrowing another family's timer.
  Generic reset tokens remain independent: plain **Resets in** follows Auto,
  and **Weekly: Resets in** follows the generic weekly cadence.
- Antigravity reports every model family the plan covers, so an account that only uses Gemini still receives a
  Claude/GPT pair with zero usage. For `agy usage --json`, menu cards honor **Visible usage items** for every
  reported enabled quota family, including known 100%-remaining Gemini windows beside partially used Claude/GPT
  windows. A reset does not hide an enabled CLI row. Missing windows stay absent and unknown usage stays
  unavailable; the menu never invents quotas.
- StatusLine menu cards and widgets retain the compact idle-family rule: a family hides only when every lane
  reports known zero usage and another family is active. Unknown usage stays visible, as does every family when
  all are untouched. Provider details always list every reported family. This display-only filter preserves the
  snapshot, raw CLI JSON, and menu-bar ranking; the menu bar still ranks by highest used, so an untouched family
  never wins.
- The dashboard-v1 payload keeps every family for its script clients and marks the lanes of an untouched family with
  `idle` instead. The `codexbar serve` web UI skips those rows without repeating the family rule in JavaScript. See `docs/dashboard-api.md`.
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
recorded breakdown names. Recorded Claude Sonnet 5.5 medium/high and Opus 5.5 high turns fall back to the
corresponding base model’s rates even when the recorded ID mixes uppercase and lowercase letters. See [model pricing](model-pricing.md) for the supported aliases.

By default, local history reads only these Gemini roots: `~/.gemini/antigravity-cli/conversations/*.db`,
`~/.gemini/antigravity-acp/conversations/*.db`, `~/.gemini/antigravity/*.db`, and `~/.gemini/antigravity/conversations/*.db`. `GEMINI_CLI_HOME` replaces
`~/.gemini` as the primary home. **Settings → Providers → Antigravity → Additional Gemini profile homes**
lets you opt in to other homes with a folder picker and remove them individually. Select each profile's
Gemini directory (usually its `.gemini` directory), not its parent HOME or its `conversations` directory.
For T3 Code, select the profile directory containing `antigravity-acp`.

For Orca, select `~/Library/Application Support/orca/agy-sessions` on macOS, the corresponding
`orca/agy-sessions` directory under your Linux config home, or a single session folder inside it.
Orca history is opt-in. CodexBar reads only `<session>/conversations/*.db` under the selected session root,
skips hidden and symlinked session directories, and treats a linked conversations directory as incomplete.
The same scan limits and duplicate checks apply across Gemini and Orca. This selection affects local history
only and leaves the offline conversation count unchanged.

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
single-home behavior. Each selected Gemini home contributes the same recognized directories. CodexBar never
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

## Key files

- `Sources/CodexBarCore/Providers/Antigravity/AntigravityProviderDescriptor.swift`
- `Sources/CodexBarCore/Providers/Antigravity/AntigravityQuotaSummaryParser.swift`
- `Sources/CodexBarCore/Providers/Antigravity/AntigravityStatusProbe.swift` (snapshot parsing and projection only)
- `Sources/CodexBarCore/Providers/Antigravity/AntigravityStatusLine.swift`
- `Sources/CodexBarCore/Providers/Antigravity/AntigravityCredentialRetirement.swift`
- `Sources/CodexBar/Providers/Antigravity/AntigravityProviderImplementation.swift`

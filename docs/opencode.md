---
summary: "OpenCode provider notes: browser cookies, local SQLite usage, and parsing."
read_when:
  - Adding or modifying the OpenCode provider
  - Debugging OpenCode usage parsing or cookie import
---

# OpenCode provider

## Data sources
- Browser cookies from `opencode.ai`. Two session cookies matter: `auth` (legacy pages and server
  functions) and `__Host-console_session` (the console). Both are forwarded, and either one alone is
  enough for an import to succeed, because a migrated workspace may carry only the console cookie.
- OpenCode Go usage API at `GET https://opencode.ai/zen/go/v1/usage`, authenticated by `OPENCODE_API_KEY` or
  `providers[].apiKey`, a selected token account's API key, or the active OpenCode CLI login.
- OpenCode Go local history from `~/.local/share/opencode/opencode.db` on macOS and Linux.
- OpenCode Console JSON, used first for OpenCode Go web reads:
  - `GET https://opencode.ai/console/api/orgs` lists workspaces (cookie auth only).
  - `GET https://opencode.ai/console/api/go/status` returns subscription meters and requires the workspace in the
    `x-org-id` header; the console answers HTTP 400 without it.
  - `GET https://opencode.ai/console/api/billing/status` reads the selected workspace's prepaid PAYG Zen balance
    with the same `x-org-id` header. Convert its signed `balanceMicroCents` string to USD by dividing by 100,000,000;
    `availableMicroCents` is a separate credit value and is not substituted for the balance.
- The base OpenCode provider also uses these Console endpoints when the cookie header contains
  `__Host-console_session`. It maps the five-hour, week, and month meters into its quota windows and keeps the
  subscription end for renewal metadata. Legacy-only cookies retain the existing server-function path.
- For base OpenCode workspaces without Go quota, `GET /console/api/orgs/current` must confirm
  `hasGoSubscription: false` and billing status must confirm `mode: "pay-as-you-go"` before
  `GET /console/api/usage/summary?range=30d` supplies spend. Its
  `totalCostMicroCents` is divided by 100,000,000 and displayed as **Last 30 days**. The default summary
  range is not used, and rolling spend is not presented as calendar-month spend. No Console monthly
  spending limit has been established, so no spending percentage is published; the Go month quota
  is not substituted for a spending limit. An optional prepaid balance uses the existing billing mapping.
- `POST https://opencode.ai/_server` with server function IDs, used for workspaces that have not migrated to the
  console and for the Zen balance:
  - `workspaces` (`def39973159c7f0483d8793a822b8dbb10d067e12c65455fcb4608459ba0234f`)
  - `subscription.get` (`7abeebee372f304e050aaaf92be863f4a86490e382f8c79db68fd94040d691b4`)

## Usage mapping
- The Go usage API reports `usage.rolling/weekly/monthly.percent` in percentage units (0...100): `1` means 1%, and
  `0.5` means 0.5%. Generic dashboard JSON still accepts fractional usage values (0...1).
- Console meters report micro-cents, not percentages: each of `access.meters.fiveHour/week/month` carries
  `usedMicroCents` and `limitMicroCents`, and the percentage is `100 * used / limit`. A missing or null month reset
  uses the billing period end (`access.endsAt`). Other missing reset timestamps stay unknown, without a countdown.
- Primary window: rolling 5-hour usage (`rollingUsage.usagePercent`, `rollingUsage.resetInSec`).
- Secondary window: optional weekly usage (`weeklyUsage.usagePercent`, `weeklyUsage.resetInSec`).
- Tertiary window: optional monthly usage when the source reports it. The base OpenCode provider renders the
  Console month meter as **Monthly**; a missing month meter leaves the tertiary window absent.
- Resets computed as `now + resetInSec`.
- The renewal named window stays in usage snapshots and CLI JSON whenever the source reports it, including alongside
  Monthly, preserving the exact billing date for consumers. When the monthly reset and renewal instant match (within
  Console's whole-second reset rounding), Monthly carries that reset and the macOS menu card omits the duplicate
  **Renews** row. A monthly reset on a different date keeps both rows.
- OpenCode Go's automatic menu-bar percentage and merged switcher show the least remaining of its reported
  five-hour, weekly, and monthly quotas, with the selected window's reset metadata. Explicit window selections
  retain their existing behavior, and the separate Zen balance is not ranked against subscription quota.

## Using OpenCode with Codex or OpenAI

Codex account quota and local token/cost history are separate data sources. The Codex provider reads session and
weekly quota from the signed-in account's remote usage endpoint; those percentages do not come from local session
logs.

If OpenCode holds your Codex OAuth session, the explicitly enabled **External Codex OAuth sources** setting can
reuse its `openai` OAuth entry for remote quota. Native Codex credentials take precedence, and an explicit
`CODEX_HOME` prevents external fallback. External credentials stay read-only; stale credentials fail closed, and
API-key entries are ignored. See [Codex external OAuth sources](codex.md#optional-external-oauth-sources-off-by-default).

The separate **OpenCode local history** setting in Codex settings can include this device's recorded OpenAI-backed
OpenCode usage in the ambient Codex cost history. It is off by default and does not require external OAuth sources.
It never changes subscription quota or attributes device-local rows to a signed-in account. Explicit session roots,
alternate `CODEX_HOME` locations, managed accounts, and Usage & Spend remain excluded.

The importer reads one database, selected by OpenCode's `OPENCODE_DB` and absolute `XDG_DATA_HOME` conventions
(default `~/.local/share/opencode/opencode.db`). It reads usage metadata through a read-only SQLite connection and
stores its checkpoint, rows, and aggregates in the existing Codex cost store. It does not read authentication files,
import browser cookies, or copy prompts, responses, and tool output into the cost store.

Both legacy `message`/`part` and v2 `session_message` records are supported. Step-finish costs take precedence over
message fallback costs; usable legacy usage takes precedence over its migrated v2 duplicate. Recorded dollars are
authoritative, including a recorded **$0**. They are not replaced with model-list-price estimates. Model identifiers
remain unchanged, and source-recorded breakdowns remain separate from native estimates for the same model, labeled
**Recorded spend**. Partial refreshes retain valid cached costs; missing token counters remain unknown.

Refreshes use bounded raw-row, byte, SQLite-instruction, and time budgets. Large histories converge over catch-up
passes; mutations and deletions are reconciled, and incomplete source work keeps combined history marked partial.
Cached publication reads the stored source summary without reopening OpenCode. Reporting uses the selected cost
time zone. Replacing the database or changing the time zone restarts reconciliation without reusing old row progress;
mixed old/new buckets stay unpublished until the rebuild settles.
Oversized source rows are skipped without copying their content, and coverage stays partial when their usage cannot
be established within the payload cap.

The base OpenCode provider still tracks its web dashboard, and OpenCode Go's local reader selects only
`opencode-go` usage. OpenAI API-platform usage is a separate [OpenAI provider](openai.md), not Codex subscription quota.

## Notes
- OpenCode Go token accounts accept raw API keys as well as existing Cookie headers. Add each key with its own
  label under **OpenCode Go accounts**; the selected account controls the single-account view, and the stacked
  submenu or `codexbar usage --provider opencodego --all-accounts` reads each account separately. In Auto mode,
  raw keys use the public usage API without browser cookies or device-wide local history. A failed key stays an
  account-local error. Explicit `--source api` or `--source web` still selects that source.
- Cookie headers containing `name=value` retain their manual web path. Keys are plain tokens without whitespace,
  `=`, or `:`; surrounding quotes and whitespace are removed. Selected accounts override the provider-wide API
  key and `OPENCODE_API_KEY`; selecting a Cookie account clears those API credentials for that fetch. Existing
  single-key setups without token accounts are unchanged.
- Adding, selecting, editing, or removing API key accounts preserves the saved cookie source, so Automatic browser
  imports remain available after the final API key account is removed. Cookie accounts select Manual; API key
  accounts also preserve an existing Manual choice.
- Legacy responses are `text/javascript` with serialized objects; Console responses are JSON.
- Missing workspace ID or rolling usage fields should raise parse errors; omitted weekly usage stays absent.
- OpenCode web Auto imports cookies in the shared supported-browser order; Keychain preflight stays scoped
  to each candidate browser and the shared access gate bounds prompts.
- Set `CODEXBAR_OPENCODE_WORKSPACE_ID` to skip workspace lookup and force a specific workspace.
- Workspace override accepts a raw `wrk_…` or `org_…` ID, a full `https://opencode.ai/workspace/...` URL,
  or a `https://opencode.ai/console/...` URL. Both web providers pin all usage, billing and fallback requests
  to the selected workspace. Console reads send `x-org-id` except during discovery; legacy fallback
  keeps the same workspace ID in its existing requests.
- Console migration: OpenCode redirects migrated workspaces from `opencode.ai/workspace/<id>` to the console,
  which serves an empty client-rendered shell, so the legacy scraped payload is absent. Web reads try the
  console API first and fall back to the legacy page when a legacy session cookie is present. The two sessions
  expire independently; a Console rejection or recoverable transport failure does not discard usable legacy
  authentication. Cancellation and certificate failures do not trigger fallback. Console HTTP 401 means signed out;
  scope and permission failures such as HTTP 403 remain API failures and are never inferred from page text.
- A successful Console Go response of `null` or `access: null` has no subscription windows. Prepaid PAYG accounts
  still report their Zen balance, including zero or negative balances. Other billing modes remain unsupported by
  this Console balance mapping. A failed optional balance read does not discard valid Go usage.
- Cached cookies: Keychain cache `com.steipete.codexbar.cache` (account `cookie.opencode`, source + timestamp). Browser
  import only runs when the cached cookie fails.
- OpenCode Go unscoped Auto mode tries daily cost history derived from local `opencode-go` request costs first,
  overlays authoritative windows using a configured API key, a usable browser session, then the active CLI login.
  Without local history, Auto keeps the configured API key first; otherwise it tries web before the CLI login.
  Auto stays web-first when a Cookie token account, manual cookie, or workspace override scopes the request,
  because local history is device-wide.
- The app honors an explicit API or Web source even when a manual Cookie is configured. Its source label shows the configured source before a successful fetch, then the source that actually supplied the result.
- The local monthly window is an estimate anchored at the earliest local row and can drift from the real billing
  cycle. The local strategy prefers API-reported rolling/weekly/monthly percentages and reset timestamps. Without an
  explicit credential or account scope, it can reuse the CLI's active Go credential or OpenCode API key or OAuth login.
  V2 stores these in SQLite; a modern credential table takes precedence over stale legacy `auth.json`. CLI credentials stay
  read-only, and expired OAuth logins must be renewed through OpenCode. Cached, manual, or automatically discovered
  sessions overlay Console quotas (plus Zen balance) before an implicit CLI login is tried. CLI quotas never attach a
  browser account's balance. Discovery uses the provider's default browser order and shared access gate; background
  Chromium reads require existing prompt-free Safe Storage access. Cookie source Off disables discovery. All overlays keep
  local daily cost history. When no authoritative overlay is available, the menu and text CLI label the quota as
  estimated, and JSON includes `dataConfidence: "estimated"`.
  Estimated quota keeps its percentages and reset dates but does not show pace, reserve, or run-out advice in the
  menu, menu-bar layouts, or CLI; device-local costs cannot establish account-wide consumption or the billing cycle.
- OpenCode Go Monthly usage can be selected in the menu-bar percentage picker and layout palette before the first
  snapshot arrives. Missing data renders a dash. Percentage selection leaves pace, resets, and custom tokens independent;
  custom layouts with both ordinary percentages and an independently placed Monthly percentage use the layout editor
  for that mixed selection.
- OpenCode Go cost history chart: `opencode.ai` has no daily-granularity endpoint, so per-day cost/request buckets
  come from local `opencode-go` request costs in `opencode.db`, keyed by device-local calendar day. Successful web
  usage remains workspace-scoped and is never blended with device-wide local costs, so it does not show cost history.
  Explicit Web mode never reads the local database either.
- Local history combines legacy `message`/`part` records with v2 `session_message` assistant and compaction records.
  V2-only databases work without legacy tables or `auth.json`. Requests need an explicit `opencode-go` model and
  numeric cost. A migrated message with valid legacy usage keeps its legacy record and step-finish precedence, so
  it is not counted twice. Invalid legacy costs do not hide valid v2 requests.
- Each day's bucket also carries a per-model cost breakdown, read from `modelID` in legacy messages or `model.id`
  in v2 messages (the real model behind the `opencode-go` Zen proxy `providerID` or `model.providerID`). This lets the shared Cost history
  chart show a per-model breakdown for OpenCode Go the same way it already does for Claude (see the "Cost usage"
  section in [docs/claude.md](claude.md)). Rows with no model identifier are grouped under an "unknown" bucket instead of
  being dropped.
- Local history also includes recorded input, output, reasoning, cache-read, cache-write, and total tokens per day
  and model. Step-finish parts take precedence over their parent message so multi-step sessions are not counted
  twice. Explicit totals are used as recorded; older rows without a total sum the five complete token components.
  Missing, malformed, negative, or overflowing counts remain unknown rather than becoming zero. A day containing
  a row without usable tokens has no complete token total. These device-local counts add history detail only:
  they do not change account quota, and costs still come from the recorded `cost` field, never token pricing.
- `codexbar cost --provider opencodego --format json` exports this same device-local daily and per-model history, honoring the selected cost time zone and All history period. Use `--format text --breakdown` for daily and per-model text tables. The cost command reads the local database independently of the app's usage source. It does not fetch remote account quotas or import cookies; the reader checks the existing local auth file only to classify missing history.

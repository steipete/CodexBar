---
summary: "Provider data sources and parsing overview for every registered CodexBar provider."
read_when:
  - Adding or modifying provider fetch/parsing
  - Adjusting provider labels, toggles, or metadata
  - Reviewing data sources for providers
---

# Providers

CodexBar currently registers 120 provider IDs. Some companies expose multiple surfaces, such as Codex vs OpenAI API or
OpenCode vs OpenCode Go, because the auth source and quota shape differ.

## Fetch strategies (current)
Legend: web (browser cookies/WebView), cli (RPC/PTy or provider CLI), oauth (provider OAuth), api token, local probe, web dashboard.
Source labels (CLI/header): `openai-web`, `web`, `oauth`, `api`, `local`, `cli`, plus provider-specific CLI labels (e.g. `codex-cli`, `claude`).

Cookie-based providers expose a Cookie source picker (Automatic or Manual) in Settings → Providers.
Some browser cookie imports are cached in Keychain and reused until the session is invalid. API keys, manual cookie
headers, source selection, provider ordering, and token accounts are stored in the resolved config file.
New installs use `~/.config/codexbar/config.json`; existing `~/.codexbar/config.json` installs retain that legacy path.
See [CLI configuration](cli-configuration.md) for `XDG_CONFIG_HOME` and `CODEXBAR_CONFIG` overrides.

## Usage & Spend settings

The Statistics time zone picker changes the saved reporting zone. Use Mac's current time zone pins the Mac's
current zone once; later system timezone changes do not override the saved selection.

Settings → Usage & Spend is a local estimated-cost history page, not a billing receipt and not the menu-bar quota
card. Range choices are 7 / 30 / 90 days and All (the scan window is 365 days). Amounts are list-price equivalents
unless a source also reports plan-metered spend, in which case both columns appear. Day buckets use a pinned IANA
timezone stored when cost tracking is first enabled. Heatmap and ledger dates remain aligned to local calendar
days across daylight-saving transitions, including zones where midnight is skipped. Coverage counts civil days,
and daily/hourly chart labels use the bucket time zone. Their ranges end at the next local day boundary rather than a fixed 24 hours.

Regular token-history publications also refresh outdated independent Usage & Spend sources, including Claude,
through their own 365-day scan. The dashboard never substitutes the shorter menu history for that scan. Updates
arriving during a scan coalesce into a follow-up; a failed attempt waits for a new token publication or manual
dashboard refresh before retrying. Codex account-cache ownership and provider-derived spend sources are unchanged.

Native cost-history sources are the descriptors that advertise token-cost support: Codex, Claude, OpenAI Admin,
Mistral, AWS Bedrock, Vertex AI, Grok Build, and OpenCode Go. Providers without that contract are omitted instead of
appearing as empty subscriptions. Each native currency has its own total, ranking, and daily chart; CodexBar never
adds or ranks amounts across currencies.

The page also shows token mix (input / output / cache / reasoning), priced/unpriced/unmetered/estimated coverage,
sessions, Codex projects, and a 365-day token heatmap. A heatmap day with no coverage is a gap, not zero activity,
and is not clickable. Custom list-price overlays are documented in `docs/model-pricing.md`.
Cached and combined reports retain token-class details and known request counts. Coverage is combined from each
source's existing classification, so a priced source cannot hide another source's unpriced or unmetered rows.
The daily ledger retains known request counts when another source cannot count requests and marks that subtotal
with `≥`. If every source omits its request count, the ledger shows a dash. Request-count gaps do not make known
token or cost totals partial, and partial cost estimates do not erase known request counts.
If coverage totals cannot fit, aggregation falls back to existing request or daily-row inference without changing costs or stored data.
Token sums that exceed the supported integer range remain unavailable for that aggregation pass; later rows do not
restore a partial count. Other token classes, pricing, and explicit totals retain their existing meaning. Materialized
missing values continue to follow the existing partial-data rules; no overflow metadata is added to stored reports.

OpenCodex `~/.opencodex/usage.jsonl` is an opt-in, read-only spend source (off by default). It is not a quota
Provider. When both OpenCodex logs and native Codex sessions are present they stay on separate rows; merging would
double-count the same traffic. An optional toggle can hide native Codex while OpenCodex data is present. Export JSON
emits the currently aggregated model (provenance, mix, coverage). Invalid numeric fields are omitted while valid
neighboring fields remain available. Existing cached rows are reparsed once after the numeric parser update;
subsequent unchanged reads continue to reuse the corrected cache.
Imports read 64 KiB chunks and preserve records spanning reads, avoiding a separate whole-file buffer and newline
index. Decoded usage rows and the current unfinished record still require memory proportional to their size.
Rows explicitly billed to `nous` appear under Nous Portal with OpenCodex provenance, even when their model IDs
name another vendor. Their dollar amounts are estimates from exact Nous/model pricing, never Portal credits or
the producer's ignored `_meta` values; missing rates stay unpriced. See [Nous local usage and spend](nous.md#local-usage-and-spend).

The view stays local and does not upload usage history. Refreshes retain the last successful model if a replacement
scan fails, while provider/account configuration changes replace obsolete results. Coverage text reports how many
days of the selected local calendar window are covered by the scan window; a 30-day selection is not labeled as
complete when the available scan window covers fewer days.

| Provider | Strategies (ordered for auto) |
| --- | --- |
| Codex | App Auto: OAuth API (`oauth`) → CLI RPC/PTy (`codex-cli`). CLI Auto: Web dashboard (`openai-web`) → CLI RPC/PTy (`codex-cli`). |
| OpenAI | Admin API key (`api`) for organization spend/usage; legacy API-key balance fallback. |
| Azure OpenAI | API key + endpoint + deployment probe (`api`) for deployment status validation. |
| Claude | Admin API key (`api`) when configured; otherwise App Auto: OAuth API (`oauth`) → CLI PTY (`claude`) → Web API (`web`). CLI Auto: Web API (`web`) → CLI PTY (`claude`); on Linux, Web API (`web`) → OAuth API (`oauth`) → CLI PTY (`claude`). |
| Gemini | Gemini CLI OAuth quotas (`auto`/`api`, default), or opt-in Gemini app 5-hour/weekly limits via cookies (`web`). |
| Antigravity | Documented `agy usage --json`, then configured statusLine snapshot, then offline count (`auto`). |
| Cursor | Web API via cookies → legacy stored session → Cursor.app local auth (`web`). |
| Grok Build | macOS: Grok Build app local auth → cached cookie → browser cookies → legacy stored session (`web`). Linux: cached cookie → stored session → app token → `cursor-agent` token. |
| OpenCode | Web dashboard via cookies (`web`). |
| OpenCode Go | Unscoped Auto: local SQLite history with configured API, browser, then CLI quotas (`local+api`/`local+web`/`local+cli`). Without history: configured API key first; otherwise web → CLI. Scoped Auto (selected account/manual cookie/workspace): web → local → API. Explicit API/Web: selected source only. |
| Alibaba Coding Plan | Console RPC via web cookies (auto/manual) with API key fallback (`web`, `api`). |
| Alibaba Token Plan | Signed-in Bailian CLI (`cli`) → subscription summary API via browser or manual cookies (`web`). |
| Qwen Cloud | Qwen Cloud 5-hour/weekly Token Plan APIs via browser or manual cookies (`web`). |
| Droid/Factory | API key (`FACTORY_API_KEY` / config) → web cookies → stored tokens → local storage → WorkOS cookies (`auto`, `api`, `web`). |
| Devin | Chromium localStorage session or manual Bearer token → daily and weekly quota API (`web`). |
| z.ai | API token from config/env → quota API (`api`). |
| Manus | Browser `session_id` cookie (auto/manual/env) → credits API (`web`). |
| MiniMax | Manual/browser session via Coding Plan web path (`web`), or Coding Plan API token (`api`). |
| Kimi | Kimi Code API key (`api`), then `kimi-auth` cookie/manual token/env fallback (`web`). |
| Kilo | API token from config/env → usage API (`api`); auto falls back to CLI session auth (`cli`). |
| Copilot | Device-flow/env/config token → `copilot_internal` API (`api`). |
| Kiro | Existing CLI token → `GetUsageLimits` API, then V2 CLI report (`cli`). |
| Vertex AI | Google ADC OAuth (gcloud) → Cloud Monitoring quota usage (`oauth`). |
| Augment | `auggie` CLI first, then browser-cookie web fallback (`cli`, `web`). |
| JetBrains AI | Local XML quota file (`local`). |
| Amp | Local `amp usage` CLI, access-token API, then browser-cookie legacy fallback (`cli`, `api`, `web`). |
| T3 Chat | Web tRPC customer-data endpoint via browser cookies (`web`). |
| ZoomMate | Supported-browser cookie auto-import + cookie-to-token minting, or manual cURL capture, for the credits/status API (`web`). |
| Warp | API token (config/env) → GraphQL request limits (`api`). |
| ElevenLabs | API key from config/env → subscription usage API (`api`). |
| [Nous Portal](nous.md) | Read-only Hermes login or explicit access token → bundled plugin for monthly credits and top-up balances (`api`). |
| [Muse Code](muse.md) | Existing CLI device-code login → bundled plugin for reported five-hour and weekly subscription quotas (`oauth`); opt-in `dev.meta.ai` browser-team quota for a user-selected team when the login response omits them (`oauth+web`). |
| [Muse (muse.ai)](museai.md) | Browser cookies for `muse.ai` or a manual Cookie header → bundled plugin for the muse.ai weekly Free/Power/Maximum allowance (`web`). |
| [CodeRabbit](coderabbit.md) | One bounded local CLI usage report for review counts and billing state (`cli`); no quota or balance is inferred. |
| [Replicate](replicate.md) | Native browser cookie candidates or a manual header → bundled plugin for monthly spend and optional prepaid credits (`web`). |
| [TypeSafe](typesafe.md) | Browser cookies or a manual header → bundled plugin for billing spend and credit balance (`web`). |
| [Hugging Face](huggingface.md) | Access token from settings/env/CLI → bundled plugin for Inference Providers charges, optional ZeroGPU quota, and token-scoped identity (`api`). |
| [Raycast](raycast.md) | Supported-browser cookies for `www.raycast.com` or a manual Cookie header → bundled plugin for monthly AI credits (`web`). |
| [v0](v0.md) | API key and optional project scope from settings/env → bundled plugin for Platform API billing and rate limits (`api`). |
| [DevPass](devpass.md) | Regular LLM Gateway API key → bundled plugin for plan credits, premium weekly usage, and all-time key spend (`api`). |
| [Atlas Cloud](atlascloud.md) | Standard API key → account-wide available USD balance (`api`). |
| [Vercel AI Gateway](vercel.md) | AI Gateway API key → team-wide USD balance and lifetime spend; optional Vercel access token and Team ID → personal budget instead (`api`). |
| Windsurf | Web session bundle from browser localStorage (`web`) → local SQLite cache (`local`). |
| Ollama | API key verifies Cloud API access (`api`); browser cookies expose current credit balance/details or legacy quota windows (`web`). |
| [llmman](llmman.md) | Local `llmman serve` node report, optional API key → bundled plugin for loaded-model memory and store summary (`api`). |
| [xKiro](xkiro.md) | API key → bundled plugin for account-wide daily free tokens and the midnight UTC reset (`api`). |
| Synthetic | API key from config/env → quota API (`api`). |
| OpenRouter | API token (config, overrides env) → key quota and credits APIs; a management key enables account Activity on the official API (`api`). |
| Perplexity | Browser cookies/manual cookie/env session token → credits API (`web`). |
| Xiaomi MiMo | Token Plan API key (`api`), or browser cookies → balance/token plan endpoints (`web`). |
| Doubao | API key from config/env → Volcengine Ark chat-completions probe (`api`). |
| Sakana AI | Manual Cookie header → billing page parser for 5-hour/weekly quota windows plus a best-effort pay-as-you-go credit balance (`web`). |
| Abacus AI | Browser cookies → compute points + billing API (`web`). |
| Mistral | Console billing, credit balance, and Vibe subscription usage via browser cookies (`web`). |
| DeepSeek | API key from env or token accounts → balance endpoint (`api`). |
| [Fireworks](fireworks.md) | API key + account slug → 30-day spend from the billing summary API (`api`). |
| [Charm Hyper](hyper.md) | Bundled plugin: browser/manual dashboard session → API key from config or `HYPER_API_KEY` → native HC balance; no inferred quota or reset (`auto`, `web`, `api`). |
| DeepInfra | API key from env or token accounts → billing checklist + monthly usage endpoints (`api`). |
| Moonshot | API key from config/env → balance endpoint (`api`). |
| Codebuff | API token from config/env or `codebuff login` credentials → usage API (`api`). |
| Freebuff (experimental) | API token from config/env or `freebuff login` credentials → read-only `GET /api/v1/freebuff/session` for today's hours (`api`). |
| Venice | Auto/API: API key from config/env → DIEM/USD balance (`api`). Explicit Web: browser or manual cookies → subscription credit details (`web`). |
| Command Code | Web billing API via Command Code session cookies (`web`). |
| Venice | Auto/API: API key from config/env → DIEM/USD balance (`api`). Explicit Web: browser or manual cookies → subscription credit details (`web`). |
| Command Code | Billing API via API key when configured, otherwise session cookies (`auto`); explicit `api`/`web` pins the source. |
| ClinePass | API key from config/env or labeled API-key accounts, then the existing `cline auth` session file → 5-hour, weekly, and monthly subscription usage limits (`api`). |
| Qoder | Browser or manual cookies → big model credit usage (`web`). |
| StepFun | Username/password login or manual Oasis token (`web`). |
| AWS Bedrock | AWS credentials → Cost Explorer spend/budgets and optional CloudWatch Claude activity (`api`). |
| Grok | `grok agent stdio` JSON-RPC `x.ai/billing` (`cli`) → grok.com billing gRPC-web via browser session cookies (`web`); local `~/.grok/sessions` signals as fallback. |
| Groq | Browser session → console spend and usage (`web`); Enterprise API key → Prometheus metrics fallback (`api`). |
| LLM Proxy | API key + base URL → `/v1/quota-stats` aggregate proxy usage (`api`). |
| ClawRouter | API key + optional base URL → `/v1/usage` monthly budget, spend, and routed-provider usage (`api`). |
| [LongCat](longcat.md) | Browser or manual cookies → token-pack quota and fuel-pack balances (`web`). |
| sub2api | API key + base URL → gateway quota, subscription limits, wallet balance, and per-key usage (`api`). |
| Wayfinder | Local gateway URL → `/healthz`, `/v1/savings`, `/router/models`, `/metrics` for health, routing split, savings, and decision latency (`api`). |
| LiteLLM | API key + base URL → `/key/info`, then `/user/info` or `/team/info` budget usage (`api`). |
| Bifrost | Virtual key + base URL → `/api/governance/virtual-keys/quota` budget and rate-limit usage (`api`). |
| Aixy | Project API key + optional base URL → `/v1/usage` key usage and applicable budgets (`api`). |
| Deepgram | API key → project discovery and usage breakdown API (`api`). |
| Poe | API key → current point balance and best-effort points history (`api`). |
| Chutes | API key from config/env → subscription usage and quota API (`api`). |
| Neuralwatt | API key from config/env → `/v1/quota` subscription kWh usage and prepaid balance (`api`). |
| Helmcode | Browser or manual dashboard cookies → tenant-scoped credit plans or model quotas, explicit premium rolling tiers, and Cloud-only prepaid balance (`web`). |
| [ZenMux](zenmux.md) | Management API key from config/env → five-hour and seven-day quota windows plus PAYG balance (`api`). |
| ai& | API key from config/env → 30-day organization spend summed from the request logs API (`api`). |
| xAI | Management key + team ID from config/env → prepaid balance and 30-day daily spend from the Management API (`api`). |
| Zed | Editor Keychain session → `cloud.zed.dev/client/users/me` (`local`), or opt-in browser cookies → frontend billing usage for token spend (`web`). Both use the bundled plugin. |
| Notion AI | Browser cookies → workspace resolution and the AI usage allowance API (`web`). |
| [IBM Bob](ibm-bob.md) | API key from config/env → profile and per-team Bobcoin budget APIs (`api`). |
| [Pi](pi.md) | Local Pi/OMP assistant transcripts → token history and API-rate cost estimates (`local`); no subscription quota. |
<!-- Generated provider additions: Scripts/regenerate-provider-docs.mjs -->

Additional providers, generated from each provider's documentation:

| Provider | Source |
|---|---|
| [Langdock](langdock.md) | Selected Edge, Chrome, or Safari profile → personal included session and weekly limits (`web`, macOS). |
| [Soniox](soniox.md) | Organization API key for prepaid USD balance and monthly spend against the organization budget. |
| [X API](xapi.md) | Browser or manual console.x.com cookies for prepaid and free credits, including negative balances. |
| [Future AGI](futureagi.md) | API key and secret key (billing-period usage, allowances, and estimated cost). |
| [LithosAI](lithosai.md) | Browser or manual console cookies for prepaid USD balance and optional UTC spend. |
| [WorkBuddy](workbuddy.md) | Chrome or manual www.workbuddy.cn cookies for the monthly credits allowance, plan name, cycle reset, and the platform reward credits. |
| [Tavily](tavily.md) | API key for account-plan, per-key, and pay-as-you-go credit totals. |
| [Linkup](linkup.md) | API key for the current prepaid USD credit balance. |
| [TinyApi](tinyapi.md) | Browser or manual session cookies for aggregate available credits. |
| [Exa](exa.md) | Team Management service key plus an explicit API key ID for month-to-date USD spend. |
| [Cosmic AI](cosmic.md) | Explicit Personal Access Token and Project ID for separate project AI input/output counters and allowances. |
| [Aerostack](aerostack.md) | Explicit account JWT for monthly AI tokens used and the observed account allowance. |
| [Sail Research](sailresearch.md) | API key for organization credit balance and combined inference/Sailbox spend. |
| [Sofya](sofya.md) | API key for separate account plan and purchased credit balances, eligibility, and the reported monthly reset. |
| [fal](fal.md) | API key with billing read access for the current account credit balance. |
| [FLORA](flora.md) | API key with billing permission plus a workspace ID for the available USD balance and month-to-date spend. |
| [Parallel](parallel.md) | Browser session on platform.parallel.ai for the prepaid credit balance and pending debit. |
| [Claude Platform](claudeplatform.md) | Browser or manual platform.claude.com session cookies for Console API credit balance, expiring credit grants, and month-to-date spend. |
| [Munito](munito.md) | Admin API key with Read account data permission for today's and this month's spend against the organization's spend limits. |
| [Trae CN](traecn.md) | Browser session for account credit usage. |
| [Chatbox AI](chatbox.md) | API token |
| [abliteration.ai](abliteration.md) | API key for prepaid USD credits and cumulative usage. |
| [OpenDesign](opendesign.md) | Browser or manual session cookies for the active workspace's five-hour and weekly subscription allowance. |
| [SiliconFlow](siliconflow.md) | API key in Auto/API; explicit Web for the China (CNY) console balance. International API balances use USD. |
| [Tripo](tripo.md) | API key for available and reserved account credits from the official account balance endpoint. |
| [Google Developer Program](googledeveloper.md) | Browser or manual me.developers.google.com session cookies for the current monthly Gen AI & Cloud credit of Google AI Pro and Ultra. |
| [TrustedRouter](trustedrouter.md) | API key for the key's remaining limit and daily, weekly, monthly, and total spend. |
| [Morse](morse.md) | API key for the account's credit balance, or a limited key's remaining spend and limit. |
| [Meshy](meshy.md) | API key for available account or shared team credits from the official balance endpoint. |
| [Higgsfield](higgsfield.md) | Higgsfield CLI session for the selected workspace’s remaining credits and plan. |
| [Google AI Ultra](googleaiultra.md) | Shared monthly coding-agent allowance and reset from the signed-in Hermes Agent CLI. |

<!-- End generated provider additions -->

## Codex
- App Auto: OAuth API first; falls back to CLI only when OAuth credentials are missing or auth/refresh is invalid.
- Web dashboard (optional, off by default): `https://chatgpt.com/codex/cloud/settings/analytics#usage` via WebView + browser cookies.
- Battery saver toggle (currently off by default): reduces routine OpenAI web refreshes but still allows explicit manual refreshes.
- CLI RPC default: `codex ... app-server` JSON-RPC (`account/read`, `account/rateLimits/read`).
- CLI PTY: manual diagnostics/parser coverage only; automatic refresh does not launch bare Codex TUI.
- Local cost usage: scans `CODEX_HOME` (or `~/.codex`) `sessions` and sibling `archived_sessions` JSONL files for the configured history window.
- Completed cost catch-up publishes validated cached history without starting another scan. Native and included Pi/OMP caches must cover the requested window; unavailable or incompatible history preserves existing totals until a later refresh. Token timestamps retain the actual cache scan time. This does not resolve catch-up that remains pending while an active log continuously grows.
- Status: Statuspage.io (OpenAI).
- Details: `docs/codex.md`.

## OpenAI
- API key from `~/.codexbar/config.json`, `OPENAI_ADMIN_KEY`, or `OPENAI_API_KEY`.
- Admin API keys are preferred and fetch organization costs plus completion usage for inline Today/7d/configured-window dashboards.
- Normal API keys fall back to the legacy credit-grants balance endpoint when organization usage is unavailable.
- Details: `docs/openai.md`.

## Azure OpenAI
- API key, endpoint, and deployment from `~/.codexbar/config.json` or `AZURE_OPENAI_API_KEY`, `AZURE_OPENAI_ENDPOINT`, and `AZURE_OPENAI_DEPLOYMENT_NAME`.
- `AZURE_OPENAI_ENDPOINT` and configured endpoint overrides must be HTTPS URLs or bare hosts normalized to HTTPS; explicit `http://` URLs, user info, and encoded host-delimiter tricks fail closed before `api-key` headers are attached.
- Validates the configured deployment with a minimal chat-completions request; it does not expose Azure spend or quota history.
- Use `AZURE_OPENAI_API_VERSION` to override the API version. Set it to `v1` for Azure's OpenAI-compatible v1 API path.
- Status: Azure status page link.
- Details: `docs/azure-openai.md`.

## Claude
- Admin API: `sk-ant-admin...` key in Settings/config, token accounts, or `ANTHROPIC_ADMIN_KEY`.
- Admin API shows organization spend/messages summaries with the same inline dashboard pattern as OpenAI API.
- App Auto: OAuth API (`oauth`) → CLI PTY (`claude`) → Web API (`web`).
- CLI Auto: Web API (`web`) → CLI PTY (`claude`).
- Linux CLI Auto: Web API (`web`) → OAuth API (`oauth`) → CLI PTY (`claude`). The OAuth step is skipped without
  usable noninteractive credentials; OAuth request failures fall back to the CLI.
- Local cost usage: scans `CLAUDE_CONFIG_DIR` when set, otherwise `~/.config/claude/projects`,
  `~/.claude/projects` (including current Claude Desktop Code/Cowork CLI sessions), and nested Claude Desktop
  local-agent JSONL files for the configured history window.
- Status: Statuspage.io (Anthropic).
- Details: `docs/claude.md`.

## Claude Platform
- Browser `sessionKey` cookie for `platform.claude.com` (default browser order, since there is no per-provider
  browser-list setting), or a manual Cookie header.
- Reads the undocumented Claude Console billing endpoints with your platform.claude.com browser session:
  `/api/organizations`, then `prepaid/credits` (required) for each organization with the `api` capability until one
  is readable (HTTP 403 tries the next), then `current_spend` (optional) for that organization.
- Cookies are required because the Anthropic Admin API is unavailable for individual Console accounts.
- Shows the total prepaid API credit balance, expiring subscription and purchased credit grants, and month-to-date
  spend as a Billing detail row.
- Status: Statuspage.io (Anthropic).
- Details: `docs/claudeplatform.md`.

## z.ai
- API token from `~/.codexbar/config.json` (`providers[].apiKey`) or `Z_AI_API_KEY` env var.
- Supports global and BigModel CN quota hosts; override with `Z_AI_API_HOST` or `Z_AI_QUOTA_URL`.
- z.ai endpoint overrides must be HTTPS or bare hosts normalized to HTTPS. `Z_AI_QUOTA_URL` takes precedence for
  quota resolution; combined usage validates both configured endpoints before sending bearer auth.
- Status: none yet.
- Details: `docs/zai.md`.

## Devin
- Automatic auth reads the current `auth1_session` token and organization metadata from supported Chromium browsers' localStorage.
- Manual auth accepts the `Authorization: Bearer ...` value from an app.devin.ai request.
- Usage endpoint: `GET /api/<internal-org-id>/billing/quota/usage`.
- Shows daily and weekly quota percentages with their reset timestamps.
- Details: `docs/devin.md`.

## Manus
- Session token via browser `session_id` cookie, manual Settings entry, `MANUS_SESSION_TOKEN`, or `MANUS_COOKIE`.
- Credits endpoint: `POST https://api.manus.im/user.v1.UserService/GetAvailableCredits`.
- Auto mode prefers cached/browser cookies before env fallback; manual mode accepts either a bare `session_id` value or a full Cookie header.
- Status: none yet.
- Details: `docs/manus.md`.

## MiniMax
- Coding Plan API token or web session from configured/manual/browser sources.
- Supports global and China mainland hosts via provider region settings and environment overrides.
- Web-session billing history can render 30-day token charts plus top model/method breakdowns when MiniMax exposes it.
- Status: none yet.
- Details: `docs/minimax.md`.

## Kimi
- Kimi Code API key via `~/.codexbar/config.json` or `KIMI_CODE_API_KEY`.
- Web fallback uses the JWT from `kimi-auth` cookie via manual entry or `KIMI_AUTH_TOKEN` env var.
- Shows weekly quota and 5-hour rate limit (300 minutes).
- Status: none yet.
- Details: `docs/kimi.md`.

## Kilo
- API token from `~/.codexbar/config.json` (`providers[].apiKey`) or `KILO_API_KEY`.
- Auto mode tries API first and falls back to CLI auth when API credentials are missing or unauthorized.
- CLI auth source: `~/.local/share/kilo/auth.json` (`kilo.access`), typically created by `kilo auth login`.
- Status: none yet.
- Details: `docs/kilo.md`.

## Gemini
- Default Gemini CLI source: OAuth-backed quota API (`retrieveUserQuota`) using Gemini CLI credentials.
- Explicit Gemini app source: bundled cookie plugin for `gemini.google.com/usage` 5-hour and weekly limits.
- Token refresh via Google OAuth if expired.
- Tier detection via `loadCodeAssist`.
- Status: Google Workspace incidents (Gemini product).
- Details: `docs/gemini.md`.

## Antigravity
- Auto: `agy usage --json` (v1.5.22+) with agy’s own login, then a configured CLI statusLine snapshot, then offline count.
- OAuth, saved-account live switching, and internal app/IDE/CLI probes are retired.
- Local cost history, quota history, and burndown charts are retained.
- Status: Google Workspace incidents (Gemini product).
- Details: `docs/antigravity.md`.

## Grok Build
- Web API via browser cookies (`cursor.com` + `cursor.sh`). Config id and `--provider cursor` stay `cursor`.
- macOS Auto tries the Grok Build app (`Cursor.app`) local auth first, then cached and browser cookies, then a legacy stored session. CLI aliases: `grok-build`, `grokbuild`.
- Add Account and Switch Account open Grok Build's authenticator in a supported browser; Switch Account prefers stable account IDs and falls back to normalized email when IDs are unavailable. CodexBar uses the supported system HTTPS handler when possible and otherwise asks the user to choose an eligible supported browser.
- Grok Bot weekly included usage is a fourth Grok Build card bar from `POST /api/dashboard/get-sand-usage-status` (same session). Paid 7-day Bot allowances show weekly pace on that extra bar. Accounts without a Bot allowance omit the bar.
- Status: status.cursor.com.
- Details: `docs/cursor.md`.

## OpenCode
- Web dashboard via browser cookies (`opencode.ai`).
- Status: none yet.
- Details: `docs/opencode.md`.

## OpenCode Go
- Preferred usage source: `GET https://opencode.ai/zen/go/v1/usage` with an API key from Settings,
  `providers[].apiKey`, `OPENCODE_API_KEY`, or an existing active OpenCode CLI login.
- Web dashboard via browser or manual cookies (`opencode.ai`).
- Unscoped Auto mode prefers local cost history from `~/.local/share/opencode/opencode.db` on macOS and Linux,
  enriches it with quota windows from a configured key, browser session, then active CLI login. Without local history,
  the configured key stays first; otherwise web precedes the CLI login.
- Auto mode stays web-first for selected token accounts, manual cookies, and workspace overrides; explicit Web mode does
  not include local fallback.
- Uses the public usage API for rolling 5-hour, weekly, and monthly usage windows, with the workspace Go page/server
  data retained as a compatibility fallback.
- Optional workspace ID comes from `~/.codexbar/config.json` (`providers[].workspaceID`) or `CODEXBAR_OPENCODEGO_WORKSPACE_ID`.
- Status: none yet.
- Details: `docs/opencodego.md`.

## Alibaba Coding Plan
- Web mode uses Alibaba console RPC with form payload + `sec_token`.
- Cookie sources: browser import (`auto`) or manual header (`cookieSource: manual`).
- API key fallback from Settings (`providers[].apiKey`) or `ALIBABA_CODING_PLAN_API_KEY` env var.
- Region hosts: international (`ap-southeast-1`) and China mainland (`cn-beijing`).
- Host overrides: `ALIBABA_CODING_PLAN_HOST` or `ALIBABA_CODING_PLAN_QUOTA_URL`.
- Status: `https://status.aliyun.com` (link only, no auto-polling).
- Details: `docs/alibaba-coding-plan.md`.

## Alibaba Token Plan
- Auto tries the signed-in Bailian `bl` CLI first, then falls back to browser/manual cookies; explicit CLI/Web modes
  remain source-strict.
- Explicit Team variants post to `GetSubscriptionSummary`; explicit Personal/Solo variants fetch the 5-hour and
  weekly rolling windows plus subscription/quota metadata without probing across plan types.
- Cookie sources: browser import (`auto`), manual Cookie header, or `ALIBABA_TOKEN_PLAN_COOKIE`.
- Region values: `intl` / `cn` for Team and `intl-personal` / `cn-personal` for Personal/Solo.
- Personal quota hosts: `bailian-singapore-cs.alibabacloud.com` (international) and
  `bailian-cs.console.aliyun.com` (mainland), with cookies scoped independently from the dashboard host.
- Host overrides: `ALIBABA_TOKEN_PLAN_HOST` or `ALIBABA_TOKEN_PLAN_QUOTA_URL`.
- Status: `https://status.aliyun.com` (link only, no auto-polling).
- Details: `docs/alibaba-token-plan.md`.

### Aliyun OneConsole family

Alibaba Coding Plan, Alibaba Token Plan, and Qwen Cloud all run on the Aliyun OneConsole
backend. They selectively reuse plumbing under
`Sources/CodexBarCore/Providers/Shared/AliyunOneConsole/`:

- `AliyunOneConsoleCookieImporter` — browser cookie iteration, Chromium fallback, Keychain preflight.
  The Alibaba providers and Qwen Cloud supply their own cookie domains and authenticated-session predicate.
- `OneConsoleCookieHeaders` / `OneConsoleCookieHeaderBuilder` — `apiCookieHeader` / `dashboardCookieHeader`
  pair with cached-header round-trip, currently used by Alibaba Token Plan and Qwen Cloud.
- `OneConsoleJSON` — recursive expand-embedded-JSON traversal and scalar coercion (`number`, `int`,
  `string`, `date`, `percentagePoints`), used by all three providers.
- `OneConsoleSECTokenResolver` — dashboard HTML → cookie → user-info chain, currently used by Qwen Cloud.
- `OneConsoleCookieRouting` — Qwen Cloud's provider-local redirect policy. It pins dashboard/API cookies
  to their matching trusted origin, strips credentials from cross-origin GET/HEAD navigation, and blocks
  cross-origin redirects that preserve a request body.

Future OneConsole-based providers can adopt the helpers that match their actual protocol while keeping
provider-specific cookie validation, endpoints, login detection, and error translation at the provider boundary.

## Qwen Cloud
- Web mode resolves `sec_token` through the dashboard (`home.qwencloud.com`), then posts to the current
  individual Token Plan usage, subscription, and quota-configuration APIs on `cs-data.qwencloud.com`.
- Displays 5-hour and weekly consumed percentages, reset times, active tier, and tier-specific credit limits.
- Cookie sources: shared browser order (`auto`), manual Cookie header, or `QWEN_CLOUD_COOKIE`.
- Default data gateway:
  `https://cs-data.qwencloud.com/data/api.json?action=IntlBroadScopeAspnGateway&product=sfm_bailian`.
- Host overrides: `QWEN_CLOUD_HOST` or `QWEN_CLOUD_QUOTA_URL` (HTTPS URLs or bare hosts normalized to HTTPS).
- Status: `https://status.alibabacloud.com` (link only, no auto-polling).
- Details: `docs/qwen-cloud.md`.

## Droid (Factory)
- API key from `~/.codexbar/config.json` (`providers[].apiKey`), `FACTORY_API_KEY`, or `~/.factory/.env`.
- Web API via Factory cookies, bearer tokens, and WorkOS refresh tokens.
- Auto prefers API when a key is available, then falls back to web strategies.
- Status: `https://status.factory.ai`.
- Details: `docs/factory.md`.

## Copilot
- GitHub device flow OAuth token + `api.github.com/copilot_internal/user`.
- Supports multiple token accounts and account switching from provider settings/menu surfaces.
- Status: Statuspage.io (GitHub).
- Details: `docs/copilot.md`.

## Kiro
- CLI-based: runs `kiro-cli chat --no-interactive "/usage"` with 10s timeout.
- Parses ANSI output for plan name, monthly credits percentage, and bonus credits.
- Requires `kiro-cli` installed and logged in via AWS Builder ID.
- Status: AWS Health Dashboard (manual link, no auto-polling).
- Details: `docs/kiro.md`.

## Warp
- API token from Settings or `WARP_API_KEY` / `WARP_TOKEN` env var.
- Shows monthly credits usage and next refresh time.
- Status: none yet.
- Details: `docs/warp.md`.

## Windsurf
- Web session bundle from browser localStorage import, manual Settings entry, or local SQLite cache.
- Shows daily and weekly quota usage with reset timing; local cache reads `state.vscdb` when web API is unavailable.
- Status: none yet.
- Details: `docs/windsurf.md`.

## ElevenLabs
- API key from Settings, token accounts, `ELEVENLABS_API_KEY`, or `XI_API_KEY`.
- Reads `GET /v1/user/subscription` from `api.elevenlabs.io`.
- Shows character credit usage, reset timing, and voice slot usage when available.
- Override the API base URL with `ELEVENLABS_API_URL`.
- Status: `https://status.elevenlabs.io` (link only, no auto-polling).
- Details: `docs/elevenlabs.md`.

## Vertex AI
- OAuth credentials from `gcloud auth application-default login` (ADC).
- Quota usage via Cloud Monitoring `consumer_quota` metrics for `aiplatform.googleapis.com`.
- Token cost: uses the Claude local-log scanner filtered to Vertex AI-tagged entries.
- Requires Cloud Monitoring API access in the current project.
- Details: `docs/vertexai.md`.

## JetBrains AI
- Local XML quota file from IDE configuration directory.
- Auto-detects installed JetBrains IDEs; uses most recently used.
- Reads `AIAssistantQuotaManager2.xml` for monthly credits and refill date.
- Status: none (no status page).
- Details: `docs/jetbrains.md`.

## Zed
- Optional browser billing reads token spend, limits, and remaining budget from a signed-in `zed.dev` browser session or manual Cookie header. Cookie source defaults to Off; browser and editor accounts are never combined.
- Reads the signed-in Zed editor session from the macOS Keychain (`credentials_url` / `https://zed.dev`).
- Calls `GET https://cloud.zed.dev/client/users/me` for plan, billing cycle, Edit Predictions quota, and overdue invoice flag.
- Sign in to the Zed editor first.
- Details: `docs/zed.md`.

## Augment
- Auto mode tries the `auggie` CLI first.
- Web fallback uses browser cookies, with manual cookie header support.
- Tracks credit usage and account/subscription data where available.
- Status: none yet.
- Details: `docs/augment.md`.

## Amp
- Auto mode tries the local `amp usage` command first.
- API mode calls Amp's balance endpoint with an access token.
- Web fallback reads the legacy settings page with browser cookies.
- Tracks Amp Free usage, account identity, and individual and workspace credit balances.
- Status: none yet.
- Details: `docs/amp.md`.

## T3 Chat
- Web tRPC endpoint (`https://t3.chat/api/trpc/getCustomerData`) via browser cookies.
- Parses JSONL response lines and extracts customer data from the embedded tRPC payload.
- Shows the 4-hour Base bucket and monthly Overage bucket documented in the T3 Chat FAQ.
- Status: none yet.
- Details: `docs/t3chat.md`.

## ZoomMate
- Credits API endpoint (`https://ai.zoom.us/ai-computer/api/v1/credits/status`) authenticated via a
  bearer token.
- Auto-imports ZoomMate/Zoom session cookies in the shared browser order, validates and stores the narrowed cookie
  header in CodexBar's Keychain cache, and exchanges it for a short-lived bearer token through
  ZoomMate's own cookie-to-token bootstrap endpoint. The bearer remains in memory only and is reused
  until it nears expiry. Manual cURL capture is available as an explicit alternative.
- Shows a single "Credits" window: used/remaining credits against a budget cap, resetting at the
  billing cycle end, plus an inline Today/30-day credits history chart and pacing verdict (on
  track/behind/ahead of budget).
- Status: `https://www.zoomstatus.com/` (Statuspage.io); the component drill-down is filtered to a
  named allowlist ("Zoom Meetings", "ZoomMate", "My Notes", "Zoom Workflows", "Zoom Developer
  Platform", "Zoom Support", "Zoom Website") rather than showing Zoom's full ~300-component status
  page.
- Details: `docs/zoommate.md`.

## Ollama
- Authenticated settings page (`https://ollama.com/settings`) via browser cookies.
- Current credit-wallet page: shows balance, monthly credits used, and refill target as details without inventing a quota percentage; older pages still support Included/Cloud Usage, session, and weekly meters.
- Status: none yet.
- Details: `docs/ollama.md`.

## llmman
- Local `llmman serve` daemon (default `http://127.0.0.1:17434`; Base URL or `LLMMAN_HOST` overrides it).
- Optional API key from `~/.codexbar/config.json` (`providers[].apiKey`) or `LLMMAN_API_KEY`, for daemons that require keys.
- `/llmman/node`: loaded weights as a share of model memory, plus loaded/stored model summaries; `/api/version` best effort.
- Status: none (local daemon).
- Details: `docs/llmman.md`.

## Synthetic
- API key from `~/.codexbar/config.json` (`providers[].apiKey`) or `SYNTHETIC_API_KEY`.
- The menu card shows weekly credit and search-hourly quota lanes for current plans, including weekly regeneration
  details when returned. Older plans can also supply a rolling five-hour quota. Known lanes suppress the legacy
  subscription request counter; a subscription-only response remains supported.
- External status page: `https://status.synthetic.new` (not linked or auto-polled by CodexBar).
- Details: `docs/synthetic.md`.

## OpenRouter
- API token from the resolved CodexBar config (`providers[].apiKey`, default `~/.config/codexbar/config.json`) or `OPENROUTER_API_KEY` env var. Legacy config paths remain supported.
- Reads key quota from `/key` and attempts credits with the selected API key. On the official API, a primary key identified as a management key also enables account Activity; a separate Management API key takes precedence for Activity without replacing the selected account’s balance credential.
- Shows account spend, tokens, requests, and model counts for the last 30 completed UTC days when Activity is available.
- Shows daily, weekly, and monthly API-key spend when `/api/v1/key` returns those fields.
- Override base URL with `OPENROUTER_API_URL` env var.
- Status: `https://status.openrouter.ai` (link only, no auto-polling yet).
- Details: `docs/openrouter.md`.

## Perplexity
- Browser session cookie from automatic import, manual header/token, or `PERPLEXITY_SESSION_TOKEN` / `PERPLEXITY_COOKIE`.
- Tracks recurring credits, bonus/promotional credits, purchased credits, and renewal date when present.
- Status: `https://status.perplexity.com/` (link only, no auto-polling).
- Details: `docs/perplexity.md`.

## Xiaomi MiMo
- Dedicated Token Plan API keys read quota from the selected mainland China or Singapore endpoint on macOS and Linux.
- Browser cookies from automatic import or manual `Cookie:` header for `mimo.mi.com` balance and token-plan endpoints.
- Optional testing override via `MIMO_API_URL`; overrides must be HTTPS or bare hosts normalized to HTTPS, and invalid
  overrides fail closed instead of falling back to local MiMo usage accounting.
- Local MiMo token accounting is available only when the opt-in cache file exists.
- Status: none yet.
- Details: `docs/mimo.md`.

## Doubao
- API key via `ARK_API_KEY`, `VOLCENGINE_API_KEY`, `DOUBAO_API_KEY`, or provider config.
- Probes Volcengine Ark chat completions and reads request rate-limit headers when present.
- Status: none yet.
- Details: `docs/doubao.md`.

## Sakana AI
- Manual `Cookie:` header from `console.sakana.ai`; no automatic browser import.
- Reads the billing page and surfaces 5-hour and weekly quota windows when present.
- Also fetches the pay-as-you-go tab (best-effort, never fails the primary quota fetch) for a
  `fugu`/`fugu-ultra` prepaid credit balance and a rolling usage total.
- Status: none yet.
- Details: `docs/sakana.md`.

## Abacus AI
- Browser cookies (`abacus.ai`, `apps.abacus.ai`) via automatic import or manual header.
- Reads organization compute points and billing data.
- Shows monthly credit gauge with pace tick and reserve/deficit estimate.
- Status: none yet.
- Details: `docs/abacus.md`.

## Mistral
- Session cookie (`ory_session_*`) from browser auto-import or manual `Cookie:` header.
- Cookie import follows the shared supported-browser order and access gate. Safari may require Full Disk Access. Automatic import reads only unexpired cookies from the documented Mistral domains.
- CSRF token (`csrftoken` cookie) sent as `X-CSRFTOKEN` for billing and fallback Vibe requests.
- Domains: `admin.mistral.ai` for API billing, included subscription allowances, and credit balance, and `console.mistral.ai` for fallback Vibe usage. Console requests forward only `csrftoken` and `ory_session_*`; all other admin cookies stay origin-bound.
- Reads monthly usage and pricing from the billing usage endpoint, included API/Vibe allowances from the subscription page, and credit balance from the billing credits endpoint.
- Cost is computed client-side from token counts and response pricing and remains separate from included allowance usage.
- The menu bar metric can show pay-as-you-go API spend, included API usage, or Vibe monthly-plan usage; the provider card shows used, total, remaining, and reset details for each available allowance.
- Allowance reset dates come from Mistral; billing usage is grouped by calendar month.
- Status: `https://status.mistral.ai` (link only, no auto-polling).
- Details: `docs/mistral.md`.

## DeepSeek
- API key via `DEEPSEEK_API_KEY` / `DEEPSEEK_KEY` env var or DeepSeek token accounts.
- Shows total balance with paid vs. granted breakdown; USD preferred when multiple currencies present.
- Optional Platform-session usage includes reported spend per model in its original billing currency and period.
- Status: `https://status.deepseek.com` (link only, no auto-polling).
- Details: `docs/deepseek.md`.

## DeepInfra
- API key via `DEEPINFRA_API_KEY` / `DEEPINFRA_TOKEN` env var or DeepInfra token accounts.
- Reads prepaid balance, current billing-cycle spend, spending limit, and account suspension state from the billing checklist endpoint.
- Reads current-month spend from the billing usage endpoint.
- The automatic menu-bar metric shows billing-cycle spend against a positive spending limit when available, otherwise it keeps the balance-health indicator; the provider card continues to show balance text plus real spending-limit progress when configured.
- Status: `https://status.deepinfra.com` (link only, no auto-polling).
- Details: `docs/deepinfra.md`.

## Moonshot / Kimi API
- API key via `MOONSHOT_API_KEY` / `MOONSHOT_KEY` env var or provider config.
- Reads `GET /v1/users/me/balance` from the selected Moonshot region.
- Region: international (`api.moonshot.ai`) or China mainland (`api.moonshot.cn`), configurable in Settings or `MOONSHOT_REGION`.
- Shows available balance; negative cash balance is surfaced as a deficit.
- Status: none yet.
- Details: `docs/moonshot.md`.

## Venice
- API key via `VENICE_API_KEY` / `VENICE_KEY` env var or Venice token accounts.
- Auto and API show current DIEM or USD balance; DIEM epoch allocation progress when available.
- Explicit Web source uses browser or manual Venice cookies for subscription credits, cycle spending, bank cap, and refill dates. Cookie Off prevents web requests; API-account identity stays separate from browser credit data.
- Status: none yet.
- Details: `docs/venice.md`.

## Codebuff
- API token from `~/.codexbar/config.json`, `CODEBUFF_API_KEY`, or `~/.config/manicode/credentials.json` created by `codebuff login`.
- Reads usage and subscription data from Codebuff APIs.
- Shows credit balance, weekly rate limit, reset timing, subscription status, and auto-top-up flag when present.
- Override base URL with `CODEBUFF_API_URL`.
- Status: none yet.
- Details: `docs/codebuff.md`.

## Freebuff (experimental)
- Experimental: Freebuff's session endpoint is unofficial and can change without notice. Field reads fail soft.
- API token from `~/.codexbar/config.json`, `FREEBUFF_API_KEY`, or `~/.config/manicode/credentials.json` created by `freebuff login`.
- Reads daily usage from `GET /api/v1/freebuff/session` only. The card never POSTs or DELETEs: POST starts a session and spends balance.
- Shows today's usage in hours (the API reports Freebucks; 1 hour = 5 Freebucks) with the reset time, wallet balance, tier, and active session expiry when present. There is no weekly bar.
- One Freebuff account per Mac: Freebuff and Codebuff share `~/.config/manicode/credentials.json` profile `default`.
- Default base URL is `https://www.codebuff.com`. Override it with `FREEBUFF_API_URL`; override the config folder with an absolute `FREEBUFF_CONFIG_DIR`.
- When the CLI keeps the token in the macOS Keychain (`freebuff-cli`), CodexBar reads it there and caches it in memory. Background refreshes never prompt: they use the cached token or a no-prompt check. Click Refresh in Freebuff menu to allow access in the Keychain prompt. If the read fails, run `freebuff login` again or set `FREEBUFF_API_KEY`.
- Status: none yet.

## Command Code
- Auto uses `COMMAND_CODE_API_KEY` or config `apiKey` when set, otherwise browser session cookies from automatic import or a manual `Cookie:` header.
- Explicit API or web mode pins that source on macOS and Linux.
- Linux CLI also supports configured manual cookies; automatic browser import remains macOS-only.
- Reads 5-hour and weekly rolling limits plus monthly USD credits and billing-cycle usage from `api.commandcode.ai`.
- Automatic import looks for better-auth session cookies from `commandcode.ai` / `www.commandcode.ai`.
- Debug builds support `COMMANDCODE_API_URL` for synthetic loopback tests; release builds use the official billing endpoint.
- Status: none yet.
- Details: `docs/command-code.md`.

## ClinePass

Cline's existing browser sign-in session is reused read-only when no API key is configured. CodexBar does not copy or
refresh the token; renew an expired session with `cline auth`. See the path overrides in [ClinePass setup](clinepass.md).

ClinePass usage is fetched by the bundled TypeScript plugin on macOS and Linux; QuickJS is the default engine and
JavaScriptCore is the macOS rollback engine. The committed `.js` is generated from `clinepass.ts`.
- Selected labeled API-key account, otherwise an API key from `~/.codexbar/config.json`, `CLINE_API_KEY`, or `CLINEPASS_API_KEY`; a rejected selected key never falls back to another credential.
- Reads 5-hour, weekly, and monthly usage limits from `GET https://api.cline.bot/api/v1/users/me/plan/usage-limits`.
- ClinePass subscription limits are distinct from Cline pay-as-you-go balance and usage.
- Status: none yet.
- Details: `docs/clinepass.md`.

## Qoder
- Browser session cookies from automatic import, or a manual `Cookie:` header/cURL capture on macOS or Linux.
- Reads big model credit usage from the Qoder account dashboard on `qoder.com` or `qoder.com.cn`.
- Shows used and total credits plus the usage percentage; invalid cached sessions retry freshly imported cookies.
- Status: none yet.
- Details: `docs/qoder.md`.

## Grok
- `grok agent stdio` (ACP) JSON-RPC `x.ai/billing` method; requires `grok login` (SuperGrok OAuth/OIDC).
- Reads cached credentials from `~/.grok/auth.json` for identity (email, team).
- Falls back to grok.com's billing gRPC-web endpoint via browser session cookies when the CLI does not expose billing.
- Ordinary CLI/test runs do not import browser cookies unless `CODEXBAR_ALLOW_BROWSER_COOKIE_IMPORT=1` is set;
  `codexbar cookie refresh --provider grok` opts in for its explicit refresh.
- Validated sessions are cached in the Keychain cookie cache and reused before any new browser import;
  the cache is evicted only on authentication failures.
- Local fallback aggregates `~/.grok/sessions/**/signals.json` token counts when the RPC is unavailable.
- Optional usage includes available limit-reset coupons and expiry dates from the same account that supplied billing; the app keeps weekly usage visible while fetching them.
- Status: link only to `https://status.x.ai` (no auto-polling yet).
- Details: `docs/grok.md`.

## Groq
- Auto prefers the console browser session for organization spend, token, and request history.
- An Enterprise API key from config or `GROQ_API_KEY` enables the Prometheus metrics fallback.
- Explicit `web` and `api` modes select the console and metrics sources respectively.
- CLI name: `groqcloud`; aliases: `groq`, `groq-api`.
- Status: `https://status.groq.com` (link only).
- Details: `docs/groq.md`.

## LLM Proxy
- API key + base URL from `~/.codexbar/config.json` (`enterpriseHost`), `LLM_PROXY_API_KEY`, or `LLM_PROXY_BASE_URL`.
- Reads `/v1/quota-stats` for aggregate proxy usage with lowest remaining quota, requests, tokens, and approximate cost.
- Status: none yet.
- Details: `docs/llm-proxy.md`.

## ClawRouter
- API key from the resolved CodexBar config (`providers[].apiKey`) or `CLAWROUTER_API_KEY`.
- Defaults to `https://clawrouter.openclaw.ai`; optional config `enterpriseHost` or `CLAWROUTER_BASE_URL` selects another HTTPS deployment.
- Reads `/v1/usage` for the key policy's monthly budget, spend, request/token totals, and per-provider breakdown.
- Provider rows are data-driven, so any routed provider returned by ClawRouter is displayed without provider-specific CodexBar code.
- Details: `docs/clawrouter.md`.

## Wayfinder
- No credentials: the local gateway's read-only endpoints are unauthenticated on loopback.
- Defaults to `http://127.0.0.1:8088`; optional config `enterpriseHost` or `WAYFINDER_GATEWAY_URL` overrides it (HTTPS anywhere, plain HTTP for loopback only).
- Reads `/healthz`, `/router/models`, and `/v1/savings?period=30d` for gateway health, the per-route breakdown by configured name, and savings vs. the highest-cost route; parses `/metrics` best-effort for average decision latency.
- Read-only: never calls the gateway's chat endpoints, and the polled endpoints return accounting metadata only — no prompt text.
- Details: `docs/wayfinder.md`.

## sub2api
- API key from config, a labeled token account, or `SUB2API_API_KEY`; base URL from config `enterpriseHost` or `SUB2API_BASE_URL`.
- Reads `GET /v1/usage` for key quota, 5-hour/day/week rate limits, subscription limits, wallet balance, and key-scoped request/token/cost totals.
- Store one labeled token account per sub2api group. Wallet balance is user-scoped and is never summed across keys.
- Base URLs must use HTTPS, except loopback HTTP for local development.
- Details: `docs/sub2api.md`.

## AWS Bedrock
- AWS credentials from `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, and optional `AWS_SESSION_TOKEN`.
- Region from `AWS_REGION` / `AWS_DEFAULT_REGION`, defaulting to `us-east-1`.
- Reads AWS Cost Explorer for Bedrock spend and can compare usage against `CODEXBAR_BEDROCK_BUDGET`.
- Optionally reads rolling 14-day Claude token and request totals from CloudWatch with `cloudwatch:GetMetricData`.
- Override Cost Explorer base URL with `CODEXBAR_BEDROCK_API_URL` for tests.
- Details: `docs/bedrock.md`.

## Deepgram
- API key from config or `DEEPGRAM_API_KEY`.
- Optional project ID from provider settings or `DEEPGRAM_PROJECT_ID`; otherwise aggregates all visible projects.
- Optional API base URL override via `DEEPGRAM_API_URL`; overrides must be HTTPS or bare hosts normalized to HTTPS.
- Reads Deepgram usage breakdowns for audio hours, agent hours, token totals, TTS characters, and requests.
- Details: `docs/deepgram.md`.

## LiteLLM
- API key from config or `LITELLM_API_KEY`; base URL from config `enterpriseHost` or `LITELLM_BASE_URL`.
- Reads `/key/info` first, then `/user/info?user_id=...` for user-bound keys or `/team/info?team_id=...` for team-only keys.
- User-bound keys show personal budget usage as the primary window and the key's exact matching team as the secondary window.
- When a team key has no personal budget, the primary window shows the team-member budget (the member's own, else the team default from `/team/info`) with the member's spend.
- Team-only keys show the team budget as their sole usage window. Automatic menu-bar selection prefers the enforced team budget.
- Spend remains visible in the API-spend row when LiteLLM has no budget limit configured.
- Accepts base URLs with or without a `/v1` suffix; management requests are sent to the proxy root.
- Details: `docs/litellm.md`.

## Aixy
- API key from config or `AIXY_API_KEY`; optional `enterpriseHost` / `AIXY_BASE_URL` defaults to the hosted Aixy gateway.
- Reads key-scoped seven-day usage and applicable budget aggregates; no browser session or administrator credential.
- Separates shared/personal limits, hard reservations, recorded spend, and unknown balances; overlapping budgets are not added together.
- Details: `docs/aixy.md`.

## Bifrost
- Virtual key from config or `BIFROST_API_KEY`; base URL from config `enterpriseHost` or `BIFROST_BASE_URL` (required).
- Reads `/api/governance/virtual-keys/quota` with header `x-bf-vk: <virtual key>` — a self-service endpoint, no admin/master key.
- Budgets are ordered by shortest reset cycle: shortest is the primary window, next is the secondary window, remaining budgets and rate limits appear as additional named windows.
- An unlimited budget keeps reported spend visible without inventing a quota; absent budget rows do not imply zero spend.
- A disabled key keeps showing remaining budgets/rate limits with an inactive-key marker rather than erroring, unless it has neither.
- Details: `docs/bifrost.md`.

## Poe
- API key from config or `POE_API_KEY`.
- Reads the current point balance and recent points history from Poe's official usage API.
- History failures are non-fatal; the current balance remains available.
- Details: `docs/poe.md`.

## Chutes
- API key from config or `CHUTES_API_KEY`.
- Reads subscription usage first, then fills missing rolling, monthly, or pay-as-you-go quota data from the quota APIs.
- Uses Chutes' management API at `https://api.chutes.ai`; `CHUTES_API_URL` can override it with an HTTPS endpoint.
- Details: `docs/chutes.md`.

## Neuralwatt
- API key from config or `NEURALWATT_API_KEY`.
- Reads `GET /v1/quota` from `api.neuralwatt.com`; `NEURALWATT_API_URL` can override it with an HTTPS endpoint.
- Shows active subscription kWh usage as the quota window and the separate prepaid USD balance as PAYG credit.
- Shows an optional per-key spending allowance when configured.
- Details: `docs/neuralwatt.md`.

## StepFun
- Username/password login or manual Oasis-Token.
- Reads Step Plan 5-hour and weekly rate-limit windows from `platform.stepfun.com`.
- Shows subscription plan name when the Step Plan status API returns one.
- Status: none yet.
- Details: `docs/stepfun.md`.

## ai&
- API key from config or `AIAND_API_KEY` (org-scoped `sk-` key from console.aiand.com).
- Sums the last 30 days of organization spend from `GET https://api.aiand.com/logs` (per-request `cost` in the org's billing currency, USD or JPY, read from the rows — never assumed), following `next_after`/`next_after_id` cursor pagination up to 10 pages. An empty window shows no spend row.
- The live `/analytics/summary` endpoint carries no cost field despite its docs, so the request log is the spend source; a hit page cap is labeled "Last 30 days (partial)" instead of silently truncating.
- Prepaid credits with no quota windows; no session or weekly meters are synthesized. The credit balance is console-only and not shown.
- Details: `docs/aiand.md`.

## xAI
- Management API key + team ID from config or `XAI_MANAGEMENT_API_KEY` / `XAI_TEAM_ID` (created at console.x.ai under Settings > Management Keys; inference API keys are not accepted).
- Reads the prepaid credit balance from `GET https://management-api.x.ai/v1/billing/teams/{team_id}/prepaid/balance` and daily USD spend for the last 30 days from `POST .../usage`. A hit cardinality cap (`limitReached`) is labeled "Last 30 days (partial)" instead of silently truncating.
- Distinct from the Grok provider: Grok tracks consumer Grok/SuperGrok subscription quota via CLI/web session; xAI tracks the developer-platform prepaid billing surface. Credentials and balances are never shared between the two.
- Prepaid money is not a quota; no session or weekly meters are synthesized.
- Details: `docs/xai.md`.

## Notion AI
- Browser cookies (auto-import or manual Cookie header/cURL capture) for `app.notion.com`; the `token_v2` session cookie is required.
- `POST /api/v3/getSpaces` resolves the account and its workspaces, then `POST /api/v3/getCreditRateLimitStatus` returns the allowance for the selected space.
- Shows the Rolling 6-hour window and the Monthly billing-period window that Notion renders in Settings > Notion AI > Usage. Usage is scaled against the returned `limit` rather than assumed to be a percentage.
- Only Business and Enterprise workspaces carry an allowance; anything else answers `not_applicable` and surfaces as a provider error instead of an empty gauge. Multi-workspace accounts default to the first eligible workspace and can pin one with `workspaceID`.
- Notion credits (Custom Agents, Workers) are a separate meter and are not read.
- Status: `https://status.notion.so/` (link only).
- Details: `docs/notion.md`.

See also: `docs/provider.md` for architecture notes.

## Cached usage during account refresh

Transient network failures keep the last successful usage for the same account and credential/configuration scope,
including multi-account menus and their widget data. The cached measurement time and source remain unchanged;
failed refreshes do not add fresh utilization-history samples. Normal error reporting still applies after repeated
failures. Authentication failures and invalidated account scopes do not restore cached usage from another scope.

## Helmcode

[Helmcode](helmcode.md) reads model quotas from a browser dashboard session for Helmcode Cloud or NaN Builders. A
tenant that meters inference in credits reports its plan instead: one **Credits** window for the allowance, with each
model's weight as detail. Cloud is preferred when both tenants are signed in; Manual cookie source uses the selected
tenant. Prepaid balance is Cloud-only.

## GitKraken AI

[GitKraken AI](gitkraken.md) uses a bundled plugin with an account access token and optional organization ID.
Auto and API read personal weekly credits, resets, and organization pool sharing from the first-party API.
GitKraken CLI sessions and `gk ai tokens` fallback are not supported.

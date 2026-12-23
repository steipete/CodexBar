---
summary: "Xiaomi MiMo provider notes: Token Plan API keys, console cookies, quota, and balances."
read_when:
  - Adding or modifying the Xiaomi MiMo provider
  - Debugging MiMo cookie import or balance fetching
  - Explaining MiMo setup and limitations to users
---

# Xiaomi MiMo Provider

The Xiaomi MiMo provider tracks console balances and Token Plan quota. Token Plan API keys work on macOS and Linux without browser access.

## Features

- **Token Plan API keys**: Read quota from the official China or Singapore endpoint without browser access.

- **Balance display**: Shows total balance plus paid and granted components when MiMo returns them.
- **Token plan usage**: Shows current token-plan credits while retaining balance as a second metric.
- **Menu bar layouts**: Balance shows the headline amount without the paid/granted breakdown. Auto % shows balance without a token plan and keeps the percentage when a plan is present.
- **Cookie-based auth**: Uses browser cookies or a pasted `Cookie:` header.
- **Near-real-time updates**: Balance usually reflects within a few minutes.

CLI text and cards retain token-plan credit counts beside the real period-end reset. Without a reported date,
counts remain details rather than appearing as a reset clock. This does not change plan pacing or local fallback.

## Setup

1. Open **Settings → Providers**
2. Enable **Xiaomi MiMo**
3. Leave **Cookie source** on **Auto** (recommended)

CodexBar imports cookies in the shared supported-browser order, including Safari, Chrome variants, Firefox, Zen, Edge, Arc, and Brave. The shared access gate bounds Keychain prompts. Use **Manual** with a pasted `Cookie:` header when browser import is unavailable.

Automatic refresh validates each browser's sessions before reading the next browser. A working session stops
traversal; missing or rejected sessions continue in the order above.

Safari cookie import may require granting CodexBar Full Disk Access in **System Settings → Privacy & Security**.

### Token Plan API key

Choose **Usage source → API** and paste the dedicated `tp-` key in **API key**. Set **API region** to
**China mainland** (`cn`, the default) or **Singapore** (`sgp`) to match the base URL shown in your Token Plan console.
The key and region use the existing shared provider config (`apiKey` and `region`). For the CLI, use
`codexbar config set-api-key --provider mimo --stdin`, or supply `MIMO_API_KEY` and `MIMO_TOKEN_PLAN_REGION`.
The region variable accepts `cn` and `sgp` regardless of case, surrounding whitespace, or matching quotes.
A blank value uses `cn`. Other values are rejected before a request is sent.

The bundled `mimo.ts` plugin reads `GET https://token-plan-{cn|sgp}.xiaomimimo.com/v1/platform/token_plan`
with bearer authentication. It maps the reported credit counts and UTC billing-period end without treating quota
credits as money. An inference API key for the ordinary console API is not a Token Plan key.

The app and CLI share the saved `source` setting (`auto`, `api`, or `web`).
Auto uses the API when a key is configured; API failures remain visible and never switch to a browser account.
Auto without a key retains the console/local fallback. Explicit Web retains the console source, including its
separate cash balance. API data contains no cash wallet balance. No browser cookies or Keychain reads are needed
for the API request. Missing dates remain unavailable; malformed counts and inconsistent remaining quota fail.

Contract: [Xiaomi Query Token Plan Credits](https://mimo.mi.com/docs/en-US/api/asset/credits-get).

### Manual cookie import (optional)

1. Open `https://mimo.mi.com/platform/console/balance`
2. Copy a `Cookie:` header from your browser’s Network tab
3. Paste it into **Xiaomi MiMo → Cookie source → Manual**

On Linux, Auto and Web accept a manual header with both `mimo-mi-st_serviceToken` and `userId`.
Auto still prefers a configured Token Plan API key. Browser import requires macOS.

If you saved a header from `platform.xiaomimimo.com`, replace it with one from the new console.
CodexBar does not send old `api-platform_*` credentials to `mimo.mi.com`.

## How it works

- Fetches balance and token-plan detail/usage endpoints under `https://mimo.mi.com/api/v1`
- Browser import reads `mimo-mi-st_serviceToken` from `mimo.mi.com` and a domain-wide `userId` from `.mi.com` in the same browser profile
- Accepts optional MiMo cookies like `mimo-mi-st_ph` and `mimo-mi-st_slh` when present
- Supports `MIMO_API_URL` to override the base API URL for testing. Override values must be explicit HTTPS URLs or
  bare hosts/paths that CodexBar normalizes to HTTPS. Explicit `http://` values fail closed before MiMo cookies are
  attached to a request, and invalid endpoint overrides do not fall back to local MiMo usage accounting.

## Limitations

- Token cost, status polling, and debug log output are not supported yet
- Widgets do not support Xiaomi MiMo yet
- Auto import covers the shared browser catalog; browsers outside the catalog use **Manual** mode

## Troubleshooting

### “No Xiaomi MiMo browser session found”

Log in at `https://mimo.mi.com/platform/console/balance` in a supported browser, then refresh CodexBar. If browser access is unavailable, switch the MiMo provider to **Cookie source → Manual** and paste the `Cookie:` header instead.

### “Xiaomi MiMo requires the mimo-mi-st_serviceToken and userId cookies”

The pasted header or imported browser session is missing required cookies. Re-copy the request from the balance page after logging in again.

### “Xiaomi MiMo browser session expired”

An HTML login page returned with HTTP 200 also counts as an expired session. Auto can use the local cache after
all sessions expire. Malformed balance JSON remains a parse error and does not trigger local fallback.

Your MiMo login is stale. Sign out and back in on the MiMo site, then refresh CodexBar.

## Local fallback (opt-in)

When the mimo.mi.com cookie path is unavailable — Chrome session cookies expire on Chrome relaunch, Chrome Safe Storage keychain access blocked, no SSO login from this machine, etc. — and you drive MiMo inference through a local wrapper such as `cc-mimo` (Claude Code CLI with `ANTHROPIC_BASE_URL=https://token-plan-sgp.xiaomimimo.com/anthropic`), CodexBar can surface **local token accounting** from that wrapper’s session jsonl as graceful degradation — the MiMo card shows lifetime/weekly token sums instead of `login required`.

This fallback is **implicit opt-in**: it only activates when `~/.codexbar/mimo-local-usage.json` exists. Users who do not run a local wrapper see no change.

### Setup (optional)

1. Drop `Scripts/mimo-usage.py` (shipped with this repo) into your `PATH`:

   ```bash
   ln -sf "$(pwd)/Scripts/mimo-usage.py" ~/.local/bin/mimo-usage
   chmod +x ~/.local/bin/mimo-usage
   ```

2. Run `mimo-usage --update` once to populate `~/.codexbar/mimo-local-usage.json`. The tracker scans `~/.claude-envs/mimo/.claude/projects/**/*.jsonl` (default path for a `cc-mimo`-style wrapper) and aggregates input, output, cache-read, and cache-creation tokens per time window (today / this week / all time).

   Invalid session records are skipped so valid usage can still refresh the cache.

3. Trigger updates either on each wrapper invocation (recommended — call `mimo-usage --update` post-exec from your MiMo CLI launcher) or via a `launchd` / `cron` job every 5 minutes.

   Overlapping updates use separate temporary files and atomically replace the cache; a failed write leaves the previous cache intact.

4. CodexBar picks up the file on its next refresh. The MiMo card displays `Xiaomi MiMo (local)` with a `Local · <today> · <week> · <lifetime> · <sessions>` summary and the cache's actual update time. Local activity is not rendered as a quota percentage. The `Balance updates / Daily billing finalizes` footer is suppressed for `local` source since neither applies. Because CodexBar only reads this cache (it never regenerates it), a summary whose cache has not refreshed within 12 hours gets a `stale <age>` marker (e.g. `stale 34d`) so a frozen tracker is not misread as live usage — re-run `mimo-usage --update`, or add the scheduled job in step 3, to clear it.

### Wrapper integration example

```bash
"$CLAUDE_CLI" "$@"
_exit=$?
mimo-usage --update 2>/dev/null || true
exit $_exit
```

### Limitations

- **Local accounting only** — this is not real platform quota. The Xiaomi platform may rate-limit your account before your local counter reflects it.
- Override the session root with `MIMO_CLAUDE_HOME` and the cache path with `MIMO_LOCAL_USAGE_PATH` when a wrapper uses non-default locations.
- Cache schema (`~/.codexbar/mimo-local-usage.json`) is internal; do not rely on the JSON shape for external tooling.

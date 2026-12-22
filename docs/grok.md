---
summary: "Grok provider data sources: ACP JSON-RPC, CLI-proxy and grok.com billing fallbacks, OAuth credentials, and local session signals."
read_when:
  - Debugging Grok billing/usage parsing
  - Updating `grok agent stdio` JSON-RPC integration
  - Adjusting `~/.grok/auth.json` credential reading
---

# Grok provider

Grok uses xAI's official Grok Build CLI (`grok`, released 2026-05-14). Usage data is
fetched via the ACP JSON-RPC `_x.ai/billing` extension method over `grok agent stdio`
when available, then via the Grok CLI billing REST API using the local login token.
The grok.com billing gRPC-web endpoint remains a best-effort fallback.

## Settings source picker

- **Auto**: ACP billing, then SuperGrok OAuth CLI-proxy, then browser cookies, then bearer gRPC, then CLI command recovery.
- **Grok CLI**: `grok agent stdio`, then `grok usage --json` when ACP billing is unavailable.
- **SuperGrok OAuth**: `~/.grok/auth.json` or a pasted bearer / `GROK_OAUTH_TOKEN`. CLI-proxy credits, then bearer gRPC. No cookies.
- **Browser cookies**: grok.com Cookie header / supported-browser import. No OAuth bearer.
- Token accounts classify at fetch time: bearer → OAuth, `Cookie:` / `name=value` → cookies, `xai-` management keys rejected.
- Selecting a SuperGrok token account remaps Auto to OAuth or Web so it cannot hit an empty `.oauth` pipeline.

## Data sources + fallback order

1) **`~/.grok/auth.json` (primary identity source)**
   - Reads `email`, `team_id`, plan-hint (`auth_mode`),
     and the optional `principal_type` for the identity row in the menu.
   - Team principals are recognized on the CLI and web billing paths. Until Grok
     exposes a supported team usage surface, CodexBar keeps the identity row and
     reports that team usage is unavailable instead of exposing the personal-team
     rejection verbatim.
2) **`grok agent stdio` ACP JSON-RPC**
   - We spawn `grok agent stdio` and call `initialize` + `_x.ai/billing` (no params).
     ACP prefixes extension methods with `_` on the wire; the unprefixed method is not retried.
   - Current responses use the shared CLI-proxy credits parser for nested `config` usage,
     periods, product usage, and prepaid balance. The RPC wrapper's `subscription_tier` supplies the plan.
     Older `monthlyLimit` / `usage.totalUsed` payloads remain supported. A prepaid balance remains
     useful without a quota percentage; results with neither are unavailable instead of empty snapshots.
   - An active period plus prepaid balance can omit `creditUsagePercent` at the start of a week.
     The ACP snapshot alone has unknown usage, so the fetch applies the same bounded
     grok.com bearer retry described for the CLI-proxy credits path (step 3) before accepting the
     wallet-only answer. Only a wire-published percentage or a parser-validated implicit zero for an
     active period can restore the weekly Credits window; the ACP period, plan, and prepaid balance
     stay authoritative, and failed, slow, or absent enrichment leaves usage unknown without
     dropping the wallet. Missing or expired `auth.json` tokens skip the retry entirely.
   - In **Grok CLI** mode, personal or unknown principals fall back from extension error `-32601` to
     `grok usage --json` on the same binary. Known Team principals retain the supported identity-only fallback;
     the command response does not establish ownership of team quota.
     **Auto** keeps the existing ACP, OAuth, and browser source order so working accounts retain their source.
     Only after those sources fail does a final CLI retry recheck ACP and allow command recovery. If that retry
     also fails, the prior billing diagnostic remains authoritative. A `{"status":"modelEndpoint"}` response
     has no quota. In CLI mode or after a missing-credentials error in Auto, CodexBar explains how to use
     SuperGrok OAuth with an explicit token or Browser cookies. It does not assume a separate subscription
     token file belongs to the selected CLI account. Grok still owns renewal and sign-out.
     The command's JSON object is used only when `status` is `ok`, `usedPercent` is a finite number between 0 and 100,
     and `partialFailure` is JSON null. `period: weekly` sets a 10080-minute window; any other
     period keeps a reported `resetsAt` and does not invent a duration or reset. The command has
     closed stdin, a 15-second deadline, and a 128 KiB output limit. CodexBar still reads `auth.json`
     for identity but does not write or renew it; the CLI owns authentication for this command,
     so an expired cached bearer can still show the CLI's own quota. A missing command, non-zero exit, or unusable
     payload leaves the original RPC error in place: personal/unknown principals continue to the
     web fallback, while a team principal degrades to identity-only with the unsupported-team-usage diagnostic.
   - Missing methods are classified by JSON-RPC code `-32601`, independently of
     the error message. The team fallback retains local token history even when
     the CLI changes its wording; other RPC errors remain failures.
   - A terminal CLI billing failure returns before scanning local session history, so the provider fallback does not wait for data that would be discarded. Successful billing and the established identity-only team fallback retain local history and plan enrichment. Usage fetching does not probe the CLI version; settings retain the separate version detector.
   - After a successful RPC billing result (or the identity-only team fallback),
     CodexBar still GETs `/v1/settings` for `subscription_tier_display` so the
     billed plan is not lost just because the CLI route succeeded first. The
     settings lookup is optional enrichment with a 2-second budget.
   - Requests use `.withoutEscapingSlashes` so `_x.ai/billing` is written literally on the wire.
3) **Grok CLI-proxy billing REST API** (primary web-path attempt)
   - When a non-expired `~/.grok/auth.json` token exists, GETs
     `https://cli-chat-proxy.grok.com/v1/billing?format=credits` with
     `Authorization: Bearer <token>`, `x-xai-token-auth: xai-grok-cli`, and
     `Accept: application/json`.
   - Reads `config.creditUsagePercent`, falling back to
     `onDemandUsed.val / onDemandCap.val * 100`. A parseable current period
     without either value represents unknown usage. The reset timestamp comes from
     `config.currentPeriod.end`, then `config.billingPeriodEnd`.
     A complete `currentPeriod.start/end` also supplies the full window duration;
     when the current-period end is unavailable, `billingPeriodStart/End` supplies
     the matching fallback bounds. Missing, invalid, reversed, or future starts
     leave the duration unknown. Measured weekly windows retain pace projections
     near reset; time remaining alone is never used to populate the duration.
     Measured monthly windows keep their Monthly label near reset and do not use
     weekly pace projections.
   - Unknown usage yields no rate window at all, and a successful strategy ends the
     fetch pipeline, so a period-only credits answer would otherwise hide the usage
     bar for plans whose payload never publishes `creditUsagePercent`. Before that
     answer is accepted, CodexBar retries the grok.com bearer gRPC path (step 4,
     still without cookies) and adopts its percent when it has one, keeping the
     credits period and plan metadata, with the proxy's authoritative reset taking
     precedence over a conflicting gRPC timestamp. When grok.com has no percent
     either, or the retry fails, usage stays unknown and the card reports an explicit
     unavailable-usage diagnostic.
     Two grok.com readings are adopted: a percentage it actually put on the wire,
     and an implicit zero from a complete protobuf response with a recognized weekly
     or monthly current period whose start and end contain the current time, and no
     percentage fields anywhere. The parser carries this classification separately
     from wire-published percentages; a bare inferred zero, historical-only period,
     or malformed response cannot replace unknown proxy usage. Proxy reset and plan
     metadata remain authoritative when the zero is adopted.
     Invalid protobuf field numbers and overflowing varints prevent that response
     from qualifying as complete. Only schema-declared messages are recursively
     decoded; valid unknown length-delimited fields are skipped as opaque data,
     so their contents cannot invalidate the response or invent usage/reset values.
     Grok's public web client also reads its omitted proto3 scalar as zero, and its
     [billing descriptor](https://cdn.grok.com/_next/static/chunks/32g78bk5hhe1q.js)
     declares `credit_usage_percent` as an implicit-presence float (checked
     September 1, 2026). The protocol cannot distinguish an exact zero from a
     withheld scalar; this bounded interpretation matches the web client for an
     active billing period. A missing proxy value alone remains unknown. The retry
     also runs under a 6-second budget, because period-only payloads recur on every
     refresh and a grok.com outage must not delay the credits answer already in hand.
   - Weekly credits do not include usage-limit reset coupons. After a successful
     SuperGrok OAuth or CLI-proxy usage refresh, CodexBar POSTs an empty gRPC-web
     request to `https://grok.com/prod_mc_billing.ConsumerUiSvc/GetRemainingResets`
     with the same bearer, or the exact cookie session that supplied browser billing. Ambient cookie storage is
     disabled for this request. Available tokens (`token_id` + `validity_end`) render as
     a `Limit Reset Credits` section. The credential-scoped lookup refreshes a
     short-lived in-memory cache in the background, with a 2-second transport
     budget, so the app can publish already-fetched weekly usage immediately. The CLI waits for the bounded
     optional result. Turning off optional usage skips the lookup. Expired or persisted inventory is not shown.
     CodexBar does not
     redeem or modify reset tokens.
   - Plan name does not come from the credits payload. After a successful
     auth-file or SuperGrok OAuth web billing result (CLI-proxy) or the team
     identity-only path, CodexBar GETs `https://cli-chat-proxy.grok.com/v1/settings`
     with the same bearer headers and reads `subscription_tier_display`
     (`SuperGrok Heavy` vs `SuperGrok`). Cookie mode does not call the proxy.
     If the proxy fails, OAuth retries the grok.com bearer gRPC path, still
     without cookies. Cookie/gRPC fallbacks are a different browser session and
     do not reuse the auth-file settings tier. The request uses a 2-second timeout
     and `BoundedTaskJoin`, so a stuck settings call cannot delay already-fetched
     usage by 15 seconds. Settings timeouts, request failures, and 200 responses
     that omit `subscription_tier_display` all drop the plan overlay and fall
     back to the OIDC SuperGrok label. There is no process-lifetime tier cache.
4) **grok.com billing gRPC-web fallback** (best-effort)
   - POSTs `GetGrokCreditsConfigRequest { exclude_legacy_monthly_usage: false }`
     (gRPC-web binary frame `00 00 00 00 02 08 00`) to
     `https://grok.com/grok_api_v2.GrokBuildBilling/GetGrokCreditsConfig`.
     Explicit false preserves the default billing semantics while supplying a
     nonempty message for servers that reject an empty frame with gRPC status 13
     (`Missing request message.`). Field 1 is a boolean, not a period selector;
     `08 02` would enable exclusion of legacy monthly usage. The public
     [billing descriptor](https://cdn.grok.com/_next/static/chunks/32g78bk5hhe1q.js)
     was checked on September 21, 2026. No response-percentage inference changes
     are required by this encoding; affected-account recovery remains unverified.
   - This endpoint now requires the browser-held Web Key Exchange (WKE) keypair.
     Cookie-only authentication can fail with gRPC status 16 and
     `no-credentials`; signing in through Chrome alone cannot provide that proof
     to CodexBar, so `grok login` is the recommended recovery path.
   - Uses grok.com browser session cookies. Successful cookie usage never inherits
     the auth-file account's identity or settings tier.
   - CodexBar imports cookies in the shared supported-browser order; the shared access gate bounds Keychain prompts.
   - Ordinary CLI/test runtime does not import browser cookies unless
     `CODEXBAR_ALLOW_BROWSER_COOKIE_IMPORT=1` is set. An explicit
     `codexbar cookie refresh --provider grok` also opts in for that refresh.
   - Validated sessions are stored in the Keychain-backed cookie cache and are
     reused first by later app and CLI fetches, so background work does not
     re-open the Chromium Keychain gate. The cached cookie is evicted only on
     authentication failures (HTTP 401/403 or gRPC auth statuses); a cached
     team-limited session keeps degrading to identity-only data.
   - Auto can try a separate bearer-only probe after browser sessions fail.
     Expired tokens are not sent. A team-usage rejection may still produce the
     documented identity-only fallback from captured, non-expired team credentials;
     this does not attach those credentials to successful cookie usage.
   - Parses the returned protobuf enough to recover used percent and
     reset timestamp, accepting both gRPC-web frames and the raw protobuf form
     returned by some successful requests. A current billing period with an
     omitted proto3 `credit_usage_percent` is treated as zero usage. The
     unknown-usage retry adopts only the validated active-period shape described
     above. This keeps billing visible when
     `grok agent stdio` returns `Method not found`.
5) **Local session signals** (informational fallback)
   - Quota fetches scan the last 30 local calendar days, including today, under
     `~/.grok/agent-host/sessions/<session-id>/` and `~/.grok/sessions/<encoded-cwd>/<session-id>/`.
     Both layouts share one scan budget. Discovery stops at each session directory and skips artifacts.
   - The scanner reads direct `usage.json` files and supports agent-host turns with only per-model counters.
     It counts identical turns from a migrated session once. Legacy sessions also support `signals.json`
     and use `summary.json` to identify linked subagents. Grok folds subagent usage into the parent.
     CodexBar estimates overlap when the next parent turn ends within 30 minutes of the linked child
     and the models and token counts fit. This keeps midnight from splitting a single charge while
     avoiding matches to a parent session resumed much later.
     If only the child has a price, its estimate accompanies the parent's tokens. For nested subagents,
     a priced ancestor covers all turns folded into it, even through an unpriced intermediate turn. Possible overlaps
     remain partial even across longer gaps because the ledger does not identify individual folds.
   - Each completed turn in `usage.json` contributes its tokens, models and API-equivalent cost on the day
     of its `endedAt`. The menu, Usage & Spend and `codexbar cost --provider grok` estimate token costs at
     [public API rates](https://docs.grok.com/developers/pricing) for Grok 4.5, 4.6 and 4.7, including their
     `-build` IDs. The CLI's `costUsdTicks` can reflect discounts and is excluded from this estimate.
   - [Custom prices](model-pricing.md) override the shared Grok and Cursor rates. Use the recorded model
     (bare or prefixed with `grok/`) or the base API name (bare or prefixed with `xai/`). Missing rates for
     consumed token classes leave the turn unpriced. An explicit `cacheWrite` rate prices cache creation.
   - Cached reads are part of input and reasoning is part of output. Only a single model call can establish
     the 200k prompt tier. Without a custom price, an aggregate at or above that threshold stays unpriced
     unless it represents one call. Service tiers and tool fees can make the actual API cost higher.
   - Unknown models, invalid token splits and legacy signals retain their tokens without an invented price.
     Mixed histories show a partial estimate. Multi-model turns require a complete per-model split.
   - Each refresh checks file identity, size and timestamps, reusing unchanged turns in memory until prices
     change or the cache evicts them. `--refresh` bypasses reuse. The scanner limits discovery to 20,000 entries,
     checks a five-second budget between entries, and reads at most 8 MiB per file and 64 MiB per pass.
     Skipped or malformed records and the CLI's `usageIsIncomplete` flag mark the history as partial.
   - Without a readable `usage.json`, the session falls back to `signals.json`: `totalTokensBeforeCompaction`,
     `contextTokensUsed`, `modelsUsed`, and its modification time. That figure undercounts sessions that compacted.

## OAuth credentials

- File: `~/.grok/auth.json` (path overridable via `GROK_HOME`). This remains
  the preferred identity source when `grok login` has written a non-expired token.
- Top-level keys are OIDC scope URLs. CodexBar prefers entries under
  `https://auth.x.ai::<client-id>` (SuperGrok), falling back to
  `https://accounts.x.ai/sign-in` (legacy session).
- Required field per entry: `key` (bearer token). Optional identity and expiry fields are
  `expires_at`, `auth_mode`, `email`, and `team_id`. CodexBar does not retain refresh tokens or unused identity metadata.
  `principal_type` is optional because older auth files do not include it.
- Tokens are issued by `grok login`; CodexBar respects their stored `expires_at` rather than
  assuming a fixed lifetime. The CLI owns renewal. CodexBar only reads the cached credential;
  the usage-command fallback above can recover quota when that cached bearer has expired.
- If `auth.json` is missing or expired, paste a SuperGrok bearer into Grok token
  accounts or set `GROK_OAUTH_TOKEN`. Cookie-shaped values and `xai-` management
  keys are rejected. The pasted token uses the same CLI-proxy credits URL.
- Settings also expose a cookie source (Auto / Manual / Off). Manual accepts a
  grok.com Cookie header when browser access is unavailable. Auto imports from the shared browser catalog.
- Credits `subscriptionTier` maps SuperGrok vs SuperGrok Heavy on the plan badge.
  SuperGrok Heavy with no `creditUsagePercent` is unknown usage from that payload,
  not 0%; the grok.com retry above can still supply a percent, including its
  no-usage-yet zero.
- Each OAuth fetch captures credentials once for billing, bearer retries, identity,
  and settings enrichment. Replacing `auth.json` during an awaited request cannot
  relabel the result with the new account. Cookie usage stays separate from this
  captured account; local session scanning and CLI behavior are unchanged.


## JSON-RPC contract

- Transport: stdin/stdout, newline-delimited JSON-RPC 2.0 (no Content-Length framing).
- `initialize` params:
  ```json
  {
    "protocolVersion": "1",
    "clientCapabilities": {
      "fs": { "readTextFile": false, "writeTextFile": false },
      "terminal": false
    }
  }
  ```
- `_x.ai/billing` accepts the current nested `config` credits shape described above.
  The older result shape is also supported (all monetary values are `{ val: <cents> }`):
  ```json
  {
    "billingCycle": {
      "billingPeriodStart": "2026-05-01T00:00:00Z",
      "billingPeriodEnd": "2026-06-01T00:00:00Z"
    },
    "monthlyLimit": { "val": 99900 },
    "onDemandCap": { "val": 0 },
    "on_demand_enabled": false,
    "disabledByConfig": false,
    "usage": {
      "includedUsed": { "val": 12345 },
      "onDemandUsed": { "val": 0 },
      "totalUsed": { "val": 12345 }
    }
  }
  ```
- Auth errors surface as JSON-RPC errors with the message
  `"Authentication required to fetch billing data. Run 'grok login' to authenticate."`.
- Timeouts: 4s for `initialize`, 3s for `_x.ai/billing`. CodexBar terminates the
  child `grok` process on timeout to avoid leaking subprocesses.

## Mapping to `UsageSnapshot`

- **Primary window** = credit usage (against the subscription/included limit):
  - CLI RPC: current nested credits use the same mapping as the CLI-proxy fallback below.
    Older payloads use `usage.totalUsed.val / monthlyLimit.val * 100` and
    `billingCycle.billingPeriodEnd` for the reset.
  - CLI-proxy fallback: `usedPercent` from the JSON percent or on-demand ratio;
    `resetsAt` from the current-period end or billing-period end.
  - grok.com fallback: `usedPercent` and `resetsAt` parsed from the gRPC-web
    billing protobuf.
  - The UI label for the live usage bar is dynamic: "Weekly" or "Monthly"
    when `resetsAt` matches a common cycle, falling back to the registered
    "Credits" label otherwise. Settings and history views continue to use
    "Credits" as the stable metric name.
- **Usage breakdown by product**:
  - From `config.productUsage` on `/v1/billing?format=credits`
    (`[{ "product": "GrokBuild", "usagePercent": 1.0 }]`; also `GrokChat`,
    `GrokImagine`, `GrokAppBuilder`). Shares only appear next to the total from
    the same payload. If the proxy sends products without a total and the
    percent comes from the grok.com fallback, the products are dropped.
  - Every product percentage is a share of the same credit pool as the primary
    window, so it is never a rate window or progress bar. It renders as plain
    `Usage breakdown` text rows (`Grok Build 1%`) under the weekly bar, sorted by
    share, with zero-usage products omitted.
  - Shown only when the primary window comes from the wire `creditUsagePercent`
    and the product shares add up to that raw (unclamped) percentage within
    1 percentage point, allowing for rounding. Shares are dropped under the on-demand `used/cap` fallback,
    under a period-only answer, and whenever they don't add up. A single malformed
    entry, or a non-array value, drops the whole breakdown. That way a partial
    list can't pass the sum check as if it were complete. It never changes the
    credit total or period. Reset-credit enrichment preserves the breakdown.
  - The grok.com `GetGrokCreditsConfig` fallback carries the same shares as
    repeated `[1, 7]` entries: `{1: product id, 2: float percent}`, where an
    omitted percent means 0. Browser-cookie and bearer-gRPC answers therefore
    show the breakdown too, for example when `grok login` has expired and
    `~/.grok/auth.json` is gone.
    - Only ids verified against live CLI-proxy samples are named: 2 = `GrokBuild`
      and 4 = `GrokChat`.
    - The shares are decoded only when the aggregate is `[1, 1]` and the response
      is one complete raw message or a single complete, uncompressed data frame.
      Duplicate config aggregates or repeated id/percentage fields drop the breakdown.
    - The same all-or-nothing and add-up checks apply. An unnamed id with a
      nonzero share, a malformed or duplicate entry, or a mismatched sum drops the
      breakdown. An unnamed id with a zero share is skipped.
    - Billing, product shares, and reset coupons share one wire reader. Varints
      stop after ten bytes, reject overflow, and length-delimited reads cannot
      exceed the enclosing message. Reserved or compressed gRPC frame flags are
      rejected. Malformed data never qualifies for product shares or implicit zero.
    - The menu rows and `codexbar usage --json` use the same `usage.details`
      section; the breakdown adds no secondary quota window.
- **Usage-limit reset coupons**:
  - From `GetRemainingResets`, not from `/v1/billing?format=credits`.
  - Shown as a `Limit Reset Credits` detail row (`1 available`, next expiry).
  - Best-effort: timeouts, 404s, and empty inventories leave weekly usage intact.
- **Identity**:
  - `accountEmail` from credential `email`.
  - `accountOrganization` from credential `team_id`.
  - `loginMethod` = CLI settings `subscription_tier_display` when present
    (`SuperGrok Heavy` or `SuperGrok`), on both the CLI RPC route and the
    CLI-proxy web route. Otherwise "SuperGrok" for OIDC and the raw `auth_mode`
    for other login modes.

## Local fallback

Each session directory contains `signals.json` with fields like:

```json
{
  "turnCount": 1,
  "contextTokensUsed": 2968,
  "contextWindowTokens": 512000,
  "totalTokensBeforeCompaction": 0,
  "modelsUsed": ["grok-build"],
  "primaryModelId": "grok-build",
  "sessionDurationSeconds": 47
}
```

CodexBar aggregates the local records into daily buckets with tokens, available API equivalents, session counts
and observed models. Cost coverage counts each completed turn or, for legacy signals, one unpriced session.

The token-history chart lists the observed models for the selected day. These
rows contain names only: local signals do not provide a per-model token or cost
split, so the chart keeps totals at the day level. The same fallback
applies to other providers whose daily history contains names without a breakdown.

Those local daily buckets also feed the shared Usage & Spend catalog so an
enabled Grok subscription is counted instead of omitted. SuperGrok/X Premium+
credits remain a quota window on the usage bar; they are never converted into
dollars. Local session scans run on the dedicated background usage-scan queue;
menu cards and spend views reuse the already-published snapshot instead of
walking the session directory whenever they render.

Wider dashboard ranges retain the scan's actual coverage instead of marking all of its token history unknown.
For example, a 30-day scan still contributes its tokens in a 60-day view; older days remain unscanned.

If remote billing fails, readable local sessions still update Usage & Spend and shared cards, including when CodexBar
retains an older quota snapshot. The quota keeps its original timestamp; refreshed local tokens do not imply a fresh
quota response. Results from a refresh whose account or configuration changed are discarded.

`costUsage` is live-only data and is intentionally omitted from `codexbar usage`
JSON and persisted usage snapshots. Its absence in JSON does not establish that
Usage & Spend lost the in-memory local token history. In Auto mode, an RPC
`-32601` failure advances to the proxy/web strategy, which scans local sessions
and attaches the token history to its successful quota snapshot. Local signals
remain token-only; they do not establish completed-turn counts or dollar spend.

## Menu bar appearance

Grok quota icons show a visor and twin antennae in both single- and two-meter layouts.
Enable **Hide Critters** to use plain quota bars. Status badges retain their normal placement.

Weekly reset celebrations, hooks, and notifications require a high-to-low usage crossing after the previously
observed weekly boundary has elapsed, with a later boundary that has not already been announced. Transient zero
readings before rollover do not count. The detector keeps confirmed periods across refreshes and restarts, while
allowing an unconfirmed initial or legacy boundary to recover from a transient reading.

## Status

xAI has not exposed a Statuspage-style status feed yet. The "View Status" link
points to `https://status.x.ai`.

## Key files

- `Sources/CodexBarCore/Providers/Grok/GrokProviderDescriptor.swift`
- `Sources/CodexBarCore/Providers/Grok/GrokAuth.swift`
- `Sources/CodexBarCore/Providers/Grok/GrokPlan.swift`
- `Sources/CodexBarCore/Providers/Grok/GrokRPCClient.swift`
- `Sources/CodexBarCore/Providers/Grok/GrokCreditsProxyFetcher.swift`
- `Sources/CodexBarCore/Providers/Grok/GrokRemainingResetsFetcher.swift`
- `Sources/CodexBarCore/Providers/Grok/GrokCLISettingsFetcher.swift`
- `Sources/CodexBarCore/Providers/Grok/GrokWebBillingFetcher.swift`
- `Sources/CodexBarCore/Providers/Grok/GrokStatusProbe.swift`
- `Sources/CodexBarCore/Providers/Grok/GrokLocalSessionScanner.swift`
- `Sources/CodexBar/Providers/Grok/GrokProviderImplementation.swift`

## Purchased credits in CLI JSON

When the CLI proxy publishes `config.prepaidBalance`, `usage --provider grok --json` exports it as
`usage.providerCost.balance` with `currencyCode: "USD"`. The proxy's typed `Cent.val` is USD cents,
so `1446` becomes `14.46`; an empty Cent object (`{}`) is a confirmed zero. A missing, null, negative,
or malformed wallet remains absent instead of being reported as zero. This balance is separate
from the included quota; the balance-only snapshot has neutral `used`/`limit` values of zero and
does not infer a spending limit, consumed amount, or reset period.

Unit contract: [official Grok billing source](https://github.com/xai-org/grok-build/blob/2bdd1d6a6369de0e8c68132ea4539e9abd9e14a8/crates/codegen/xai-grok-shell/src/extensions/billing.rs).

The menu bar layout **Balance** element displays this reported prepaid wallet alongside the weekly quota.
It follows **Show optional credits and extra usage**, including for a retained snapshot. Reported zero remains
`$0.00`; missing balance stays unavailable. Automatic percentage text continues to show the subscription quota.

When only a prepaid wallet is reported, automatic percentage and progress-bar layouts show its amount and refresh when the balance changes. A reported quota still takes precedence.

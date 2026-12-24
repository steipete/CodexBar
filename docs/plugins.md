---
summary: "Authoring, installing, approving, and operating local JavaScript and TypeScript provider plugins."
read_when:
  - Writing a CodexBar provider plugin
  - Installing or reviewing a local provider plugin
  - Debugging plugin approval, TypeScript, settings, or network behavior
---

# Local provider plugins

CodexBar can load one local JavaScript or TypeScript file as a provider. Put a `.js` or `.ts` file in
`~/.config/codexbar/providers/`, or choose **Settings → Plugins → Install…**. Each file declares its complete authority
and settings schema in a manifest, fetches through CodexBar's sandboxed host API, and returns a generic usage snapshot.

Plugins are local files only. CodexBar has no plugin catalog, does not download plugin code or assets, and does not
resolve imports. A plugin cannot use Node, browser globals, subprocesses, local files, databases, OAuth, WebViews, or
arbitrary native APIs. The maximum source size is 1 MiB.

App refreshes are scoped to the installed plugin runtime and its fetch settings. Disabling, removing, reloading, or
reconfiguring a plugin prevents an older refresh from publishing usage or errors. A replacement refresh waits for retired
work to finish and reads the current configuration when its fetch starts. Display-only preferences do not invalidate usage.

When icons are merged and the source is **Current selection**, selecting a user plugin also selects its menu-bar
quota. Its Icon & percent number uses the same quota as the switcher gauge (see below).
Before usage arrives, the plugin remains selected with unavailable usage. Other merged-icon sources retain their
built-in provider behavior.

## Menu-bar percentage

With merged icons and **Current selection**, plugins use the shared menu-bar layout renderer. A plugin without a
saved override inherits the global layout, including token order, separators, window-specific percentages, reset
countdowns and conditional branches. Existing plugin overrides are preserved exactly: a saved percentage-only
layout from 0.82.0 remains percentage-only. Removing an override restores global inheritance.

Window titles, named extra windows and reset descriptions come from the plugin's own snapshot. Reset-only changes
redraw the layout, and countdowns update when their displayed text changes. Branding never changes the provider
identity or borrows another provider's window or account data. Tokens for data the plugin does not supply remain
unavailable; prepaid balances are not enabled by this layout integration.

In **Settings → Plugins**, each installed plugin has a **Menu bar metric** picker. **Auto** keeps the existing default:
the most-used reported seven-day window, otherwise the first available primary, secondary, tertiary, or extra window.
Choose **Primary**, **Secondary**, **Tertiary**, or a named extra window to use that quota for both the Icon & percent
number and the provider-switcher gauge. Reported window titles replace the generic labels; named extras appear after
the plugin reports them. For example, choosing a monthly window at 76.9% used displays **77%** even just after a weekly
reset. Both surfaces honor the existing used/remaining display preference. The menu-bar percentage refreshes when
its selected window changes, even while Auto stays unchanged.

The choice is saved per plugin using the existing menu-bar layout preferences and applies without another fetch.
If the selected window is missing or has unknown usage, the display falls back to Auto and resumes the selected
window when it returns. A selected extra remains in the picker while absent, using its ID until its title returns.
The choice does not alter the two-lane meter icon, snapshot JSON, window order, durations, reset metadata, or hook
payloads. Keep truthful `windowMinutes` values: display selection never requires removing cadence metadata.

## Bundled provider registration

For a bundled plugin with a simple API-key configuration, declare a public `PluginProviderSpec` named `spec` in its
provider-owned `*ProviderDescriptor.swift` file, then expose `descriptor = Self.spec.makeDescriptor()`. The spec owns
metadata, branding, environment-key aliases, the API-key field, and optional presentation and script-settings overrides;
the bundled script still owns requests and parsing. See `XKiroProviderDescriptor` for a minimal example and
`ZenMuxProviderDescriptor` for optional usage settings. Optional dashboards, subscription links, plan labels,
widget colors, and progress colors retain their provider-owned values. `V0ProviderDescriptor` demonstrates a
workspace field shared by config projection, plugin settings, and the app's Scope field.

`Endpoint` shares the `enterpriseHost` projection, environment key, Base URL field, and validated URL resolver.
Its requirement distinguishes a configured override (including invalid values that must reach fetch validation),
a validated override, and an optional override with a declared default. URL normalization and validation remain in
the provider-owned reader. Deepgram's environment-only API URL override stays separate from its Project ID field;
it does not gain an `enterpriseHost` setting.

Typed Boolean toggles share config reads/writes, environment projection, app bindings, and an optional enabled
fetch timeout; LiteLLM uses this for model activity. Only llmman opts out of requiring an API key for fetching.
The `plugin-provider-specs.json` golden keeps builder-derived credential projections, source modes and strategy IDs,
field kinds, availability, CLI alias mappings, and config capabilities. Before another migration, capture the full
pre-migration descriptor and settings output separately and compare it after the change; keep that equivalence proof
in the PR. Do not expand the committed golden with copied labels, colors, or other spec literals.

Run `Scripts/regenerate-provider-manifests.sh` after wiring the provider. Synchronize catalog counts and existing
provider labels with `node Scripts/sync-provider-catalog.mjs <provider-id>`, then run `node Scripts/generate-llms.mjs`.
If the social-card count changes, render `docs/social.html` and pass the image to `node Scripts/social-card.mjs --update <rendered.png>`. A spec with an `apiKeyField` and no separate
app implementation registers `PluginAPIKeyProviderImplementation(spec: ...)` in the existing provider order. Preserve
the provider's availability and detail-line policies explicitly. Providers with extra fields or token-account behavior
can share the descriptor builder while retaining their app implementation, as GitKraken and DeepInfra do. Keep native
credential discovery in provider-owned adapters. ClinePass supplies
provider-owned credential and fetch-plan overrides to `makeDescriptor` for its read-only Cline session file, while
retaining the spec's API-key path, metadata, and shared settings field.

Provider directories and public counts are generated by `node Scripts/regenerate-provider-docs.mjs`.
New provider docs declare `provider_id`, `provider_name`, `provider_source`, and `plugin_scope` in frontmatter;
the generator adds their README/source-table/conversion rows without copying counts. Then run
`node Scripts/generate-llms.mjs` and render/update the [social card](social-card.md).

`WebSource` adds typed web-only or session/API source modes, browser import order, settings registration, timeout
policy, and manual-cookie fields. `PluginCookieProviderImplementation` shares the picker, field, observation,
login link, and manual token-account behavior. The existing `ProviderSettingsSectionRegistration` passes each
provider's typed cookie snapshot to the broker, including the manual origin used for regional session candidates.
Cookie domains and session capabilities remain authoritative in the unchanged bundled manifest; the shared
`ScriptFetchStrategy` passes those declarations through to the broker without widening them.

WorkBuddy uses this shared cookie host for its billing-only plugin. Its descriptor supplies Chrome's installed major
version because the website binds sessions to the browser User-Agent; cookie values stay opaque to the script.
See [WorkBuddy](workbuddy.md) for the request contract, bounded optional reset lookup, and account coverage.

[Xiaomi MiMo](mimo.md) reads Token Plan quota with a dedicated API key on the selected China or Singapore origin.
The API plugin needs no browser access; the existing console and local sources remain available separately.

[Tripo](tripo.md) reads available and reserved API credits with one fixed-origin bearer request. It keeps credits
as credits, without inferred quota windows or dollar conversions.

[Meshy](meshy.md) reads spendable account or shared team credits with one fixed-origin bearer request.
It displays the total balance without inferring a quota or reset.

[TrustedRouter](trustedrouter.md) reads the current API key's microdollar limit and spend with one fixed-origin
bearer request. Remaining is the API's reservation-aware amount, without inferred reset dates.

[Morse](morse.md) reads the current API key with one fixed-origin bearer request: the account's prepaid balance for
a key without a spend limit, or the limit, spend, and remaining amount for a key with one.

[abliteration.ai](abliteration.md) uses a fixed-origin bearer request to read prepaid USD credits. It reuses the
standard API-key field and classified errors, with no browser access or inferred reset schedule.

[SiliconFlow](siliconflow.md) reads the China balance only with explicit Web selection using `siliconflow-web.js`:
one nonpersistent, request-URL browser session loads the billing page, takes the subject from its `x-subject-id`
response header, and reads the wallet with the same
session. Auto/API keep `GET /v1/user/info` with the configured key, with no browser fallback; international balances
display USD. Neither script sends the API key to the console host or cookies to the API host.

[X API](xapi.md) uses the same cookie host with a bundled `ct0` header echo for account discovery and developer-console
credits. Its script preserves dollar balances and debt without receiving cookie values or adding a native fetcher.

[Gemini app](gemini.md) uses `gemini-web` for explicit web-source quotas on both engines. Request-URL-scoped,
nonpersistent cookie sessions use the shared access gate; the existing Gemini CLI OAuth source stays native.

[Claude Platform](claudeplatform.md) sends the opaque `sessionKey` cookie through the same cookie host, so its script
never sees cookie values. It lists organizations, then reads required `prepaid/credits` (a 403 tries the next API
organization) and optional `current_spend`, whose failures keep the balance. Both plugin engines run it.

[Google Developer Program](googledeveloper.md) uses the same opaque request-scoped Google cookies as the Gemini app
source. Per signed-in account it reads the benefits page token, then sends one `batchexecute` form POST with
`ctx.http.post`. It shows only the current monthly Gen AI & Cloud credit grant. Both plugin engines run it.

[OpenDesign](opendesign.md) uses opaque, request-scoped cookies for two read-only GETs: current workspace and
subscription windows. Its script validates workspace ownership and selects five-hour/weekly quotas by duration.

Manus, Muse (muse.ai), Perplexity, Hyper, Raycast, Sakana, and T3 Chat use the shared app implementation. Helmcode retains its tenant
picker/snapshot, and Qoder retains its regional dashboard action and source-label adapter while sharing cookie UI.
Provider-owned values resolvers retain token normalization and captured-header allowlists. Replicate and TypeSafe
remain outside this spec migration: their native strategies publish cookies conditionally after a successful fetch,
honor pinned-account fallback, and enforce their existing redirect policies.

## Minimal plugin

[Cosmic AI](cosmic.md), [Aerostack](aerostack.md), [Sail Research](sailresearch.md), and [Sofya](sofya.md)
use the shared API credential spec and fixed-origin GET requests on both engines. Cosmic adds an explicit Project ID
through the spec's workspace field. Their scripts preserve each API's account scope, separate credit pools, and
reported periods; missing quotas and reset dates remain unavailable.

```js
defineProvider({
  id: "acme-usage",
  name: "Acme Usage",
  icon: { monogram: "AC", tint: "#336699" },
  endpoints: ["https://api.example.com"],
  auth: { type: "bearer", secret: "API_KEY" },
  settings: [
    { key: "API_KEY", title: "API key", subtitle: "Create one in Acme settings.", type: "secure" },
  ],
  async fetchUsage(ctx) {
    const response = await ctx.http.getJSON("https://api.example.com/v1/usage");
    return {
      primary: {
        usedPercent: response.json.used_percent,
        resetsAt: response.json.resets_at,
        windowMinutes: 300,
      },
      details: [{
        title: "Usage",
        rows: [{ label: "Requests", value: String(response.json.requests) }],
      }],
    };
  },
});
```

## Manifest reference

`defineProvider` must be called exactly once with an object containing:

- `id`: 1–64 lowercase ASCII letters, digits, or hyphens. It must not match a built-in provider or another installed
  plugin.
- `name`: trimmed display name, 1–80 UTF-8 bytes.
- `icon` (optional): `{monogram, tint, svg}`. `monogram` is 1–3 characters; `tint` is `#RRGGBB`. The fallback is the first
  letter of `name` with a neutral tint. `svg` (optional) is an inline monochrome SVG string of at most 8 KB, drawn as a
  template image like built-in provider icons. Only `svg`, `g`, `path`, `circle`, `ellipse`, `rect`, `line`, `polyline`,
  `polygon`, `title`, and `desc` elements with plain geometry/fill/stroke attributes are accepted: no scripts, styles,
  links, `url(...)` references, raster images, `foreignObject`, or DOCTYPE/entities. Attribute values may use only
  letters, digits, spaces and `.,#%+-()` (no CSS escapes, comments or declarations); `fill`/`stroke` must be a colour
  keyword, `#hex`, or numeric `rgb()`/`rgba()`; `xmlns` must be the SVG namespace. An SVG that fails these checks is
  ignored and the monogram is shown. The host rasterizes accepted icons into a 32×32 bitmap before display;
  canvas sizes are checked before native decoding and limited to 4096×4096. Include a finite `viewBox` or paired
  positive `width`/`height` (numbers or `px`); partial dimensions and other canvas units fall back to the monogram.
  Menu and card renders share a bounded cache of 64 SVG sources; changes to the evaluated SVG refresh its icon.
  Text-only provider switchers skip icon loading. File icons are not supported.
- `topLevel` (optional, default `true`): gives an enabled plugin its own provider-switcher tab when Merge Icons is on. Set to `false` to keep an appended card.
  Plugin tabs show a quota gauge using the [menu-bar percentage preference](#menu-bar-percentage). With Auto, they
  use the most constrained reported seven-day window, otherwise the first available primary, secondary, tertiary,
  or extra window. They follow the used/remaining display preference; unknown usage stays unavailable.
  Merged meter icons use the primary window for the thick lane and the secondary window for the
  thin lane, following the used/remaining preference. When both are absent, the existing tertiary/extra-window
  single-meter fallback remains.
  Enabled plugins can also be selected in **Settings → Menu Bar → Overview**; they share the
  six-provider limit and render their existing usage card. Overview selections retain the same string-array format,
  so older builds can still read the built-in providers while ignoring unknown plugin IDs.
- `endpoints`: 1–16 declared network origins. A fixed endpoint is a normalized HTTPS origin such as
  `https://api.example.com` (no path, query, fragment, or user info). A settings-derived endpoint is
  `{setting: "BASE_URL", policy: "https"}`, `{setting: "BASE_URL", policy: "https-or-loopback-http"}`, or
  `{setting: "BASE_URL", policy: "https-or-private-network-http"}`. Its setting must be declared as `plain`.
  A missing, empty, or whitespace-only value is required configuration, not an invalid manifest. CodexBar identifies
  the plugin and missing setting; fetching stays blocked until a valid endpoint is configured and approved.
  `https-or-loopback-http` preserves the unauthenticated loopback-only rule. `https-or-private-network-http` also permits
  authenticated HTTP for loopback, RFC 1918 IPv4, IPv4 link-local, IPv6 unique-local/link-local, and `.local` targets,
  but only through the separate typed approval described below. Public targets always require HTTPS.
- `auth` (optional): one of the forms below. The named secret must be a declared `secure` setting.
- `dashboardURL` (optional): a fixed URL such as `"https://example.com/usage"`, or `{setting: "DASHBOARD_URL"}`
  referencing a declared `plain` setting. A settings-derived destination must match an approved endpoint origin.
  A fixed HTTPS destination may use a separate origin; the complete URL appears in the approval sheet and CLI
  approval output. HTTP links must match an endpoint with an appropriate loopback/private-network policy and retain
  its typed approval requirements. Unsupported schemes, embedded credentials, and fragments are rejected.
  An omitted, empty, or unresolved link shows no action. Once approved, the selected plugin's menu shows
  **Usage Dashboard**, which opens that destination in the default browser only on a click. Changing the resolved
  URL requires fresh approval; links add no HTTP, cookie, or script authority and never fall back to another provider.
- `settings`: up to 32 setting definitions. Keys contain 1–64 ASCII letters, digits, or underscores and start with a
  letter. Each entry has `key`, `title`, optional `subtitle`, and `type: "plain" | "secure"` (default `secure`).
- `capabilities` (optional): `"browser-cookies"`, `"http-status"`, and `"persistent-storage"`. With `"http-status"`, the plugin observes
  non-2xx responses itself instead of the host failing the request.
- `cookieDomains`: required with `browser-cookies`; a non-empty list of normalized DNS host names.
- `fetchUsage(ctx)`: function returning a snapshot or fetch result envelope, or a promise for one.

Authentication forms:

```js
auth: { type: "bearer", secret: "API_KEY" }
auth: { type: "x-api-key", secret: "API_KEY" }
auth: { type: "header", header: "X-Custom-Key", secret: "API_KEY" }
auth: { type: "authorization-scheme", scheme: "Token", secret: "API_KEY" }
```

The host owns the authentication header; plugin request options cannot override it. Authenticated public origins must be
HTTPS; authenticated private-network HTTP requires `https-or-private-network-http` plus typed approval. Secure settings
can be overridden for CLI use with
`CODEXBAR_PLUGIN_<PLUGIN_ID>_<SETTING_KEY>`, uppercased with non-alphanumeric characters replaced by underscores. For
example, `acme-usage` and `API_KEY` use `CODEXBAR_PLUGIN_ACME_USAGE_API_KEY`.

### Bundled cookie header echo

A bundled `cookiePolicy` with `selection: "request-url"` may declare one typed
`headerEcho: { origin: "https://console.example.com", cookie: "csrf", header: "X-Console-Csrf" }`.
The origin must be a declared fixed HTTPS endpoint and cookie domain, and the cookie must appear in
`requiredCookies`. The target must be a custom `X-` header, distinct from the manifest's auth header.
This capability is unavailable to user-installed plugins and ranked/rebound cookie policies.

The host selects the named cookie from the same opaque session and request URL as the Cookie header;
scripts never receive its value. Missing, empty, ambiguous, expired, or path-mismatched cookies fail closed.
Scripts cannot override the echo header. Other origins, alternate ports, and redirects cannot carry it;
same-origin redirects reselect both cookies and the echo rather than retaining a stale path-scoped value.
LithosAI uses this for its console CSRF requirement on both plugin engines.

## `ctx` API

`ctx` exists only during `fetchUsage`. CodexBar uses QuickJS-NG 0.18.0 on every platform; both QuickJS and the Apple-only
JavaScriptCore rollback engine provide ECMAScript built-ins but no browser or Node environment. `Intl` is
engine-dependent and unavailable in QuickJS,
so portable third-party plugins must use the host helpers below instead of ECMA-402. `fetch`, `XMLHttpRequest`, timers,
`require`, `process`, and filesystem APIs are unavailable.

- `await ctx.http.getJSON(url, opts?)` performs GET and returns `{status, headers, json}`.
- `await ctx.http.get(url, opts?)` performs GET and returns `{status, headers, bodyText}`.
- `ctx.http.checkStatus(response.status, options?)` accepts 2xx by default. Set `only200: true` to require HTTP 200.
  It throws `authenticationExpired` for 401, `permissionDenied` for 403, `rateLimited` for 429, `providerUnavailable`
  for 5xx and `apiFailure` for other unsuccessful statuses. Pass `authError` to throw the same error object for
  401 and 403, `message` to replace the default `HTTP <status>`, or `rateLimitMessage` for separate 429 guidance.
  Handle provider-specific redirects or session retries first. This optional helper adds no retries and does not
  change the `http-status` capability or existing request methods.
- `await ctx.http.getWithOptional(url, optional, opts?)` runs a required text GET concurrently with an optional
  request through the host. A string `optional` is a GET URL that shares `opts`; an object
  `{url, method: "POST", body, headers?, timeoutSeconds?}` supplies an independent JSON POST, or use `form` instead
  of `body` for a host-encoded form POST. Both requests pass declared-origin/authentication checks before either starts.
  The result is the primary response with `optional` containing the secondary response or `null`.
  Optional work has a five-second request limit and no retries. `opts.optionalBudgetSeconds` selects a shared
  collection budget from zero through five seconds (default 0.2), measured from the first primary attempt's
  admission. Scheduling waits count against the overall fetch timeout, not this collection budget. A slow primary
  only collects an already completed secondary; a fast primary can wait for the remainder of that budget.
  Failed optional work is discarded. Unfinished optional work is cancelled on collection, primary failure, or caller
  cancellation. This works on both engines without JavaScript promise concurrency. HTTP responses expose their final `url`.
  Timeout and cancellation results return without waiting for a transport's cancellation handler. Cancellation of
  already-started network work is best effort; this does not guarantee recovery from a stuck networking session.
- `await ctx.http.postJSON(url, {body, headers?})` performs JSON POST. `body` must be JSON-serializable.
- `await ctx.http.post(url, {body, headers?})` sends the same JSON POST and returns `{status, headers, bodyText}` so a
  plugin can classify non-JSON error pages before parsing a successful response.
- `await ctx.http.post(url, {form: {key: "value"}, headers?})` sends `application/x-www-form-urlencoded` data and
  returns the text response, including its final `url`. The host encodes a string-to-string map; raw form strings,
  non-string values, and combining `form` with `body` are rejected. Form requests use the same declared-origin,
  authentication, deadline, response-size, and retry rules as JSON POST. Form values, their percent-encoded values,
  and their JSON-escaped values join the fetch's log/error redaction set before transport starts. Do not log
  credentials before submitting the request; values discovered by the script are not known to the host yet.
- `opts.headers` accepts string values. An explicit `Content-Type` is preserved without changing JSON or form body
  encoding. Plugins cannot replace their declared auth header. `opts.timeoutSeconds` sets a
  hard request deadline from 1 through 90 seconds; the default is 15 seconds. Each attempt’s deadline starts when
  its transport task begins, so scheduler delays do not consume the request budget. Queued work remains bounded
  by the overall fetch deadline and cancellation. An override does not extend that overall deadline; bundled
  strategies that need a longer request must also supply a sufficient fetch budget.
- `opts.retryPolicy: "transientIdempotent"` opts GET into the native single-retry policy: 408, 429, 500, 502, 503, 504,
  timeout, lost connection, connection failure, and DNS failures. The delay is one second or numeric `Retry-After`,
  capped at ten seconds. POST, offline, TLS, and cancellation failures are not retried. This replaces the automatic
  status-based fetch replay for that request; explicit `ctx.fail` retry options should not add another retry.
- HTTP rejections are `Error` objects on both engines. Native failures expose `transportCode` (the Foundation URL-error
  code), `transportClass` (`timeout`, `dns`, `offline`, `cancelled`, `tls`, `connection`, or `other`), and `retryable`
  (the code's eligibility for an idempotent retry, not the remaining retry budget).
  Rejected HTTP responses expose `status` and class `http`. Plugins can use these fields when choosing a `ctx.fail`
  classification. Rethrow cancellation unchanged; uncaught cancellation remains a Swift `CancellationError`, and
  cancelling the refresh interrupts its pending request and retry delay.
- `ctx.settings.get(key)` reads a declared `plain` setting.
- `ctx.settings.getSecret(key)` reads a declared `secure` setting. Missing values return `null`; kind mismatches and
  undeclared keys throw.
- `ctx.fail` creates classified errors for `authenticationExpired`, `missingCredential`, `permissionDenied`,
  `rateLimited`, `providerUnavailable`, `parseFailure`, `networkFailure`, and `apiFailure`. Throw the returned error,
  for example `throw ctx.fail.rateLimited("Provider rate limit reached")`; ordinary errors retain generic mapping.
  With `http-status`, classify responses here to request the shared retry described below; use
  `ctx.fail.rateLimited(message, {retryAfterSeconds})` for a provider-specific delay.
- `ctx.browser.availability(domain)` returns `"available"`, `"manual"`, or `"off"` for a declared cookie domain.
  It inspects source/cookie policy only, without accessing the broker, Keychain, or browser. It does not promise a
  usable session. API-only (and other non-web) source modes report `"off"`; Manual reports `"manual"`, so plugins can
  route an origin-less pasted header to one explicitly selected tenant. Missing cookie resolvers report `"off"`.
  `cookieHeader` also enforces Off/API-only policy, even if the plugin skips this check.
  Explicit app refreshes preserve the user-initiated, one-browser Keychain retry scope across both JavaScript engines.
  Background imports remain non-interactive. Suppressed or denied access reports permission recovery guidance rather
  than a missing login when all authentication paths fail; valid fallback credentials can still succeed. A successful
  refresh retains each manifest's cookie persistence policy, including nonpersistent sessions.
  When an admitted discovery attempt cannot read a browser profile, the error names the browser and points to
  **System Settings → Privacy & Security → Files & Folders → CodexBar**. Enable that browser and refresh.
  Policy-blocked imports do not probe profiles, and an observed Keychain denial keeps its existing guidance.
- `ctx.browser.supportedBrowsers` is a comma-separated display list from the provider's configured browser catalog subset (the shared browser order for user plugins). It describes supported Automatic sources, not installed or searched profiles; it performs no browser or Keychain access. On platforms without browser import it reads `none on this platform`.
- `await ctx.browser.cookieHeader(domain)` returns a cookie header only with the `browser-cookies` capability and for a
  declared domain. User plugins use the shared supported-browser order, including Aside; bundled providers retain
  their declared browser order. A header is the first available candidate, not proof that a session is valid.
  Bundled providers import parent domains explicitly listed in `cookieDomains`; `www` retains its existing apex
  lookup for all plugins. Domain cookies can reach matching subdomains, while host-only cookies stay on their exact
  host. Cookie values are secret-equivalent and redacted.
- `for await (const session of ctx.browser.sessions(domain))` visits origin-bound candidates in order: the exclusive
  manual credential, or the cached session followed by browser profiles in the provider's import order. Each candidate
  has `{id, header, source, origin}`. Enumeration is scoped to one declared domain and stops when candidates are exhausted.
  Manual regional captures retain their origin through settings projection; an origin-less legacy header is restricted
  to the selected domain. Qoder's legacy headers select the global site.
  The optional `{cachedOnly: true}` argument yields manual/cached candidates without importing browser profiles;
  cached candidates include `cachedAt` as Unix seconds. This lets a regional provider try its newest cached session
  before importing any fresh cookies, even when that session belongs to its second domain.
- `ctx.browser.rejectCookie(domain, session)` rejects that candidate after an authentication failure. It conditionally
  evicts the matching persistent entry without deleting a newer session or another domain's cache. The opaque candidate
  ID makes late rejections safe. Continuing the iterator visits the next candidate; a successful fetch can return
  immediately. User plugins follow the same lazy traversal and should use this iterator to recover from expired
  sessions in earlier browsers. `cookieHeader` remains available for providers needing only one header.
- `ctx.html.metaContent(html, name)` returns the first matching quoted meta value or `null`.
- `ctx.html.matchFirst(html, regexSource, flags?)` returns the first capture/full match or `null`.
- `ctx.log(...values)` writes to the instance-scoped plugin log. Known secrets and cookie values are redacted.
- `ctx.cache.get(key)` and `ctx.cache.set(key, value, ttlSeconds)` provide a per-runtime memory cache. TTL is capped at
  24 hours.
- `ctx.storage.get(key)`, `set(key, value)`, and `remove(key)` provide persistent, non-secret string state with the
  `persistent-storage` capability. Missing keys return `null`; empty string values are valid. Keys must contain
  1–128 UTF-8 bytes, each value at most 16 KiB, and each plugin at most 64 entries and 64 KiB of combined key/value
  UTF-8 bytes. Wrong types and capacity violations throw without changing saved values. Use explicit JSON string
  encoding for structured state. Storage operations are synchronous and immediately durable, including when a later
  part of the fetch fails; they are not a transaction with the returned usage snapshot.
- `ctx.date.now()`, `iso(text)`, `unixSeconds(number)`, and `unixMillis(number)` create JavaScript dates. `now()` uses
  the host refresh clock.
- `ctx.date.nowMillis()` returns the host refresh clock as Unix epoch milliseconds for deterministic arithmetic.
- `ctx.date.nextDailyReset(timeZoneIdentifier, hour)` returns the next wall-clock reset strictly after the fetch
  clock in an IANA time zone. The hour must be an integer from 0 through 23. Resets stay at that local hour across
  daylight-saving changes. A skipped hour moves forward through the gap; a repeated hour uses its first occurrence,
  with at most one reset per local day.
- `ctx.date.addMonths(date, months, timeZoneIdentifier)` adds an integer number of Gregorian calendar months to a
  valid JavaScript `Date`; use negative months to subtract. Both engines call Foundation Calendar with the specified
  IANA time zone, preserving local wall-clock time across DST and clamping month ends (January 31 plus one month is
  February 28, or February 29 in a leap year). Offsets are limited to ±120,000 months, and invalid dates, time zones,
  fractional offsets, or results outside JavaScript's Date range throw.
- `ctx.env.timeZone` is the host's current IANA time-zone identifier; zero-offset GMT aliases are normalized to `UTC`.
- `ctx.env.supportsMenuBarItems === true` means snapshots may include a compact multi-quota menu-bar summary.
- `ctx.env.supportsIconProvider === true` means snapshots may request built-in provider branding with `iconProvider`.
  Older hosts omit this flag; omit the snapshot field on those hosts to retain the manifest icon without a fetch error.
- `ctx.format.number(value, options?)`, `usd(value)`, and `monthDay(date)` provide deterministic formatting on both
  engines. Number options support `minimumFractionDigits` and `maximumFractionDigits`.
- `ctx.format.currency(value, currencyCode)` uses the same native `UsageFormatter` as the app, with `en_US` currency
  symbols and decimal half-even rounding. For USD, `49.585` becomes `$49.58`, `-0.0` becomes `-$0.00`, and `1e-7`
  becomes `$0.00`; CNY uses `CN¥`. No JavaScript `Intl` implementation is required.
- `ctx.jwt.decode(token)` decodes (but does not authenticate) a JWT JSON payload.
- `ctx.finiteNumber(value)` accepts finite numbers and nonblank strings that convert to finite numbers.
  Other inputs return `undefined`, including booleans, arrays and null.
- `ctx.pct(used, limit)` returns a finite percentage clamped to 0–100; non-positive limits map to 100.
- `ctx.isDetailLabel(value)` checks the native provider-detail label rules, including whitespace and Unicode character limits; it performs no I/O and returns false for non-strings.

User-plugin requests run in an ephemeral session with no ambient cookies, credential store, or URL cache. Redirects are
rejected, the default request timeout is 15 seconds, `Accept-Encoding: identity` is sent, compressed responses always fail, and response
bytes are capped at 1 MiB. By default, the host rejects non-2xx responses and automatically retries 408, 429, 500, 502,
503, and 504 once, using a numeric `Retry-After` delay or 1 second when absent, clamped to 10 seconds. With `http-status`,
the plugin receives `{status, headers, ...}` and owns classification, including non-numeric `Retry-After`, quota error bodies,
and vendor retry fields. Both paths share one delayed retry budget; cancellation stops the delay. Request URLs must match a declared, approved origin.

```js
capabilities: ["http-status"],
async fetchUsage(ctx) {
  const response = await ctx.http.getJSON("https://api.example.com/usage");
  if (response.status === 429) {
    const retryAfterSeconds = Number(response.headers["retry-after"] || 1);
    throw ctx.fail.rateLimited("Rate limited", { retryAfterSeconds });
  }
}
```

Declaring `http-status` changes the approval binding, so an installed plugin requires re-approval after adding it.
The same applies to `persistent-storage`. The host binds storage to the manifest's instance ID; scripts cannot select
another namespace or file path. App and CLI runtimes share `<resolved config directory>/plugin-storage/<id>.json`.
Writes are atomic, files use mode `0600`, and each operation reloads under a process-shared lock. A busy lock, corrupt
or incompatible file, or I/O failure throws; invalid files are never silently overwritten. Removing a plugin through
the app/CLI manager deletes its state and retires that runtime's storage access. Empty lock files remain for safe
cross-process locking. Removing the source file manually does not delete state. State is unencrypted: credentials,
cookies, and tokens belong in secure settings. Storage does not alter `ctx.cache` or the settings `persist` allowlist.

Bundled first-party providers that have cut over to JavaScript use the shared runtime's 20-second hung-script watchdog.
If a bundled strategy receives a nonpositive or nonfinite timeout, it uses that default. Positive provider-specific
budgets and the separate HTTP request limits still apply.
Default API plugin descriptors retain a strategy for each declared timeout, reusing its initialized runtime across
refreshes. Each fetch still reads current settings and credentials and requests fresh usage. Overlapping fetches use
separate temporary runtimes so one account cannot consume another account's fetch deadline. Web strategies keep
their existing source-specific lifecycle.
A timeout fails that refresh and discards the poisoned worker before returning the error, so an immediate retry starts
with a fresh context. Cancellation retires the worker in the same way. This is production-default and does not depend
on `CODEXBAR_JS_PROVIDERS`.
QuickJS enforces the watchdog in-engine with `JS_SetInterruptHandler`, caps the runtime heap at 64 MiB, and caps the
JavaScript stack at 2 MiB. The interrupt terminates evaluation on its confined thread; timed-out scripts do not leave an
abandoned evaluation thread behind. QuickJS out-of-memory and internal engine errors bypass JavaScript `catch` blocks;
ordinary host validation and request failures remain catchable. On Apple platforms,
`CODEXBAR_PLUGIN_ENGINE=jsc` selects the JavaScriptCore rollback
engine; the same rollback is available in **Settings → Debug → Provider Plugins** and takes effect after restarting
CodexBar. JavaScriptCore has no public interrupt API, so a timed-out rollback-engine context is discarded but its
abandoned evaluation thread can remain alive until process exit.

QuickJS worker jobs drain autoreleased host objects when they finish, preventing refresh temporaries from building up
across a plugin's lifetime. After each fetch, QuickJS collects unreachable JavaScript cycles before its worker goes idle;
live globals and `ctx.cache` values remain available for the next fetch. JavaScriptCore registration and completed-fetch
callbacks do not keep retired runtimes or contexts alive. Completed-fetch watchdogs copy the timeout value, allowing
retired runtimes to be released as soon as the fetch finishes.

## Snapshot result

Return at least one rate window, cost object, detail section, or non-empty identity field:

```js
return {
  primary: { title: "Requests", usedPercent: 25, resetsAt: new Date(), windowMinutes: 300 },
  secondary: { usedPercent: 40, resetsAt: "2026-08-10T00:00:00Z", windowMinutes: 10080 },
  tertiary: { usedPercent: 5 },
  extraWindows: [{ id: "daily", title: "Daily", window: { usedPercent: 12 } }],
  cost: { used: 8.5, limit: 20, currency: "USD", period: "This month", balance: 11.5 },
  identity: { email: "user@example.com", organization: "Acme", loginMethod: "API key", accountID: "123" },
  subscriptionRenewsAt: "2026-09-01T00:00:00Z",
  dataConfidence: "exact", // exact | estimated | percentOnly | unknown
  details: [{
    title: "Usage summary",
    rows: [{ label: "Requests", value: "1,240", secondaryValue: "Last 30 days" }],
    chart: {
      kind: "bars", // bars | line
      title: "Daily spend",
      unit: "USD",
      points: [{ label: "2026-08-01", value: 4.25 }],
    },
  }],
};
```

Percentages must be finite and are clamped to 0–100. Window minutes are positive integers. Cost requires finite `used`
and a three-letter uppercase currency. Dates are JavaScript `Date` values or ISO-8601 strings. Snapshot identity is
always scoped to the manifest's instance ID. Data confidence defaults to `unknown`. Details allow at most 8 sections, 24 rows per section, 120 chart points,
and 120 characters per detail string. Wrong types and limit violations fail the whole fetch instead of truncating it.

Detail bar charts show the hovered point’s label, formatted value, and unit. Units named `token` or `tokens` use the shared compact token formatter.

Standard windows (`primary`, `secondary`, and `tertiary`) may include an optional `title`. Generic menu cards and
`plugins fetch` text output use it instead of Primary, Secondary, or Tertiary. Titles are trimmed, limited to 256 UTF-8
bytes, and must be strings; omitted, null, or blank titles use the default label. JSON snapshots retain the title.

Snapshots may set `iconProvider` to a built-in provider ID (for example `claude`, `codex`, `antigravity`, or `zai`)
to use that provider's cached logo for the menu-bar brand icon and provider switcher. This is presentation metadata:
it does not change the plugin's name, identity, credentials, quotas, permissions, or menu-card heading. It loads no
external images. Missing/null values, or an unavailable bundled image, use the existing manifest SVG/monogram.
Unknown IDs and non-string values fail validation. An icon alone does not count as measured usage or identity.
Send the field only when the host advertises support:

```js
if (ctx.env.supportsIconProvider === true && selectedProvider !== "auto") {
  snapshot.iconProvider = selectedProvider;
}
return snapshot;
```

Returning to `auto` means omitting the field in the next snapshot, which restores the manifest icon even if the
percentage did not change. The option applies when the menu bar is configured to show the brand icon; it does not
replace the quota meter in meter-only mode.

For an aggregator, `menuBarItems` can show up to eight ordered logo/percentage pairs in the existing status item:

```js
if (ctx.env.supportsMenuBarItems === true) {
  snapshot.menuBarItems = [
    { title: "Claude", iconProvider: "claude", windowID: "claude-weekly" },
    { title: "Codex", iconProvider: "codex", windowID: "codex-weekly" },
  ];
}
```

Each `windowID` references an existing native `extraWindows` ID; the script chooses its intended quota explicitly.
Missing, unmeasured or unknown references show unavailable, never another quota. Genuine 0% remaining stays 0%.
Titles and references are limited to 120 characters. The summary is presentation metadata, not another usage source.
It appears in merged **Icon & percent** mode with this plugin selected; clicking the group opens the same plugin menu.
The app preserves the configured order, used/remaining preference, accessibility labels, template tinting and existing
status-item placement. Meter-only mode keeps its existing rendering. A nonempty summary takes precedence over the
plugin's resolved menu-bar layout and pauses that layout's countdown updates. Empty/omitted items restore the configured
layout, including its saved **Menu bar metric** selection and countdowns.
Scripts must omit the entire field on older hosts. Summary rendering caches unchanged frames and uses only bundled
provider images (or manifest fallback), without new timers, status items or network requests.

Plugin cards show `resetsAt` using the app's countdown or absolute-time preference. When no usable timestamp is
available, `resetDescription` supplies the reset text through the same formatter as built-in providers. A refresh
failure appears alongside the last successful usage until a subsequent refresh succeeds.

Primary, secondary, and tertiary bars derive a pace marker from an explicit `windowMinutes` and an active `resetsAt`.
The existing **Show pace** preference controls it. The marker follows the used/remaining display direction, while
its colour compares consumed usage with expected consumption: green when at or below pace, red when ahead.
On-track or exhausted usage and windows without usable timing metadata have no marker. No additional plugin field is
needed; detail rows retain their separate consumed `progress`/`pace` contract below.

Rate windows may include `quotaLimit` (a positive finite number) and `quotaUnit` (`credits`, `requests`, or an
ISO currency code) alongside `usedPercent`. Built-in provider cards use these units for monthly daily targets;
without an absolute allowance it retains percentage units. Do not invent an allowance or reset date.

Named extra windows accept an optional `usageKnown` boolean (default `true`). Set it to `false` for reset-only limits:
the window remains visible as **Unavailable**, and its placeholder `usedPercent` is not presented as measured usage.
Detail rows accept optional `progress` (a finite consumed fraction from 0 through 1) and `usageValue` (finite raw usage).
The host maps the fraction to native progress with `used: progress, total: 1`; `usageValue` is preserved independently.
An optional `pace` (a finite expected consumed fraction from 0 through 1) marks even consumption, for example elapsed
time divided by the window length. The bar uses the native pace tip: green while `progress` is at or below `pace`,
red once it runs ahead. Row `severity` controls the fill independently and does not change this comparison.
Omit `pace` to hide the tip. The app's existing **Show pace** preference also hides detail pace markers.
`pace` is ignored on rows without `progress`; invalid values fail the fetch.
An optional row `severity: "normal" | "warning" | "critical"` uses the system green, orange, or red accent;
warning and critical rows also show a labeled warning symbol. The plugin computes its own thresholds independently
of `progress`. Omit `severity` (or pass null) to keep the existing provider tint. Invalid values fail the fetch.
For example, a pool row can return `progress: used / total, severity: remaining < 20 ? "critical" :
remaining < 50 ? "warning" : "normal"`; progress remains consumed usage, not remaining usage.
Absent or null numeric fields leave existing text-only rows unchanged. A supplied `usageKnown` must be a boolean,
including when the window uses the nested `window` form; null is invalid.
An identity-only snapshot is useful for balance-only or zero-usage provider states and renders its available account,
organization, plan/login-method, and account-ID fields in the menu and CLI. A verified response with no displayable data
may return `{empty: true}` with optional identity. This creates no artificial rate window; every supplied field is still
validated. An empty object, an empty `identity` object, or metadata such as confidence and subscription dates without
displayable usage or identity remains invalid unless `empty: true` is explicitly declared.

## Statistics and sharing

`costUsage.entries[]` accepts optional nonnegative integer `cacheReadTokens` and `cacheWriteTokens`.
Both are subsets of the entry's inclusive `inputTokens`; their sum must not exceed it. The host
subtracts these counts from uncached input and exposes them as cache reads and cache creation in
daily and model breakdowns. Total tokens remain `inputTokens + outputTokens`. Omitted or null
cache counters remain unknown; an explicit zero remains known. Existing plugins need no changes.

Enabled, approved community plugins that already return `costUsage` also contribute to Usage & Spend,
token activity, and shared statistics. The existing unversioned contract and daily-window rules apply.
Each plugin is counted once under its own instance ID, independently of its `iconProvider` branding.
Plugins without `costUsage` contribute nothing. Sharing uses public manifest metadata, never plugin
account identity, settings, secrets, or paths. Failed refreshes and changed configuration invalidate
statistics until a successful refresh; the quota card keeps its existing last-known behavior.
Statistics consume publications from the normal plugin refresh cadence and manual provider refreshes.
Opening or refreshing Usage & Spend never fetches community plugins; successful quota-only results remain empty.

## External hooks

Installed user plugins appear in the existing Hooks provider picker. Rules can select the manifest ID or match any
provider. Successful, current app refreshes emit `usage_updated` with the existing primary and secondary payload.
`quota_low` uses primary and secondary threshold crossings; `quota_reached` uses a measured primary session window.
`quota_reset` uses the app's confirmed session/weekly reset detection: a session needs a declared cadence of at most
six hours, and a weekly lane needs an unambiguous seven-day cadence. A durationless primary can report depletion but
cannot report a session reset. Custom titles do not change the hook window identifiers.

Hooks retain the existing opt-in commands, privacy setting, and rate limiter. Failed, cancelled, and obsolete refreshes
never publish usage/quota hooks. Disablement, fetch-setting changes, plugin replacement, and deletion clear quota
baselines; display-only changes preserve depletion/reset baselines. As with built-ins, `quota_low` starts a fresh
crossing baseline after a configuration edit. These plugin events come from the macOS app; `hooks watch` keeps its
built-in-provider polling scope. See [configuration](configuration.md#external-event-hooks) for rule and payload details.

## Fetch result envelope

`fetchUsage` may return a bare snapshot or `{ usage, sourceLabel?, card?, persist? }`. The two forms cannot be mixed;
unknown result and top-level snapshot keys fail validation. Both engines apply the same mapper before any settings write.
Session iteration and candidate rejection work with either result form; the Swift `fetchUsage` and `fetchResult` entry
points both preserve the caller's cookie-session resolver and invalidator.
`sourceLabel` replaces the strategy's default label for that fetch and must contain 1–256 UTF-8 bytes without control
characters. `persist` is an object with at most 16 string values of 1–256 bytes; the descriptor must explicitly allow
every key. Null, arrays, wrong types, unknown keys, and cross-provider requests fail the entire result.

Card payloads are descriptor-owned, never arbitrary Swift decoding. OpenAI's `card.openAIAPIUsage` adapter accepts daily
cost, token, request, model, and line-item history for the existing native chart. It rejects unknown fields, bounds the
history to 366 buckets and 10,000 breakdown entries, and validates finite numbers, safe integer counts, names, and dates.
An optional `live` object contains `windowMinutes: 60`, Unix-second `startTime` and `fetchedAt`, and `buckets`
with `startTime` and `models` (`name`, `inputTokens`, `cachedInputTokens`, `outputTokens`, `requests`, optional `batchTokens` and
`batchRequests`). The batch fields default to 0 when missing, must be nonnegative integers, and must not exceed
`inputTokens + outputTokens` and `requests`, respectively. Batch API subsets are excluded only from rate-limit
utilization; charts and totals include all traffic. Both QuickJS
and JavaScriptCore validate this payload. It accepts at most 60 buckets and 200 models per bucket, sharing the
10,000-entry budget with daily breakdowns. Invalid live data drops only throughput; daily data remains valid.
The Swift window fetcher and plugin adapter share the same zero-filled minute grid and reporting frontier.
No other provider or user-installed plugin receives that adapter by declaring a card field.

Fireworks alone allows `persist: { ACCOUNT_SLUG: "discovered-slug" }`. The app/CLI writer rechecks ownership, applies the
provider's allowlist, and returns saved, unchanged, stale, or failed. Successful usage survives a stale or failed save
with a diagnostic. The runtime itself never writes config; a missing writer also reports a failed save. There is no
secret-write capability or arbitrary config-field access.

## TypeScript

`codexbar-plugin.d.ts` in `Sources/CodexBarCore/Resources/Plugins/` is the canonical authoring
contract for `defineProvider`, the `ctx` host API, manifests, and usage snapshots. Bundled plugins may use that contract
directly as `.ts` sources. `Scripts/regenerate-plugin-js.sh` transpiles them with the vendored Sucrase build into
committed sibling `.js` files; the runtime continues to load only those JavaScript files, so bundled TypeScript has no
runtime compilation cost. `make check` verifies both the TypeScript contract and generated-file freshness.

For bundled-plugin work, run `make format` after editing TypeScript so the committed JavaScript is regenerated. Do not
edit a generated sibling `.js` file directly.

TypeScript files are transpiled by the selected plugin engine with the bundled Sucrase 3.35.1 build using its
`typescript` transform. Use ordinary
type syntax but no module imports, JSX, decorators, or runtime TypeScript features that require module resolution.
Transpiled output is cached in `~/Library/Caches/CodexBar/plugins/` under a filename containing the SHA-256 of the source
and the Sucrase version. An unchanged file is a cache hit; any source or compiler-version change produces a new key.
After successfully compiling a new revision, CodexBar removes that file's superseded cache output. Already loaded
runtimes keep their own source in memory and continue running. Transpile failures preserve the previous cache output
and appear as that plugin's Settings error.

## Rotate saved secrets

Use `codexbar plugin secret set <plugin> <key> < secret-file` to rotate a declared `secure` setting, or
`codexbar plugin secret unset <plugin> <key>` to remove it. Values are accepted only from piped stdin,
never command arguments or interactive terminal input. Empty input is rejected; trailing line endings are removed.
Both commands support `--json` without exposing the value and refuse unsupported config schema versions or ambiguous target-plugin records.
They replace only a losslessly decoded plugin record, preserving every unrelated byte, including future fields and duplicate unrelated provider records. They use the app's private `config.json` store and
reject concurrent config changes with `config changed, retry`. The app reloads on its next config-file event and
rejects stale pending saves, including termination saves. Retry local edits after reloading a conflict.
CLI environment overrides continue to take precedence over saved secrets.

## Install, approve, run, and delete

1. Open **Settings → Plugins** and choose **Install…**, or copy one `.js`/`.ts` file into the providers directory.
2. CodexBar validates the source and manifest without network, file, cookie, or secret capabilities.
3. The approval sheet lists exact normalized origins, auth mode, capabilities, secure setting names, and cookie domains.
4. For loopback, IP-literal, or `.local` origins, type every normalized origin exactly before approval.
5. Enter manifest settings and enable the plugin. Its refresh result appears in its generic menu card.

Approval records live outside plugin files under `~/Library/Application Support/CodexBar/plugin-approvals.json`. A
change to instance ID, normalized origins, auth mode/header, secure setting names, capabilities, or cookie domains
invalidates approval before the next request. There is no bulk approval or import path.

Bundled first-party plugins do not use the interactive plugin-approval flow. The private-network HTTP policy is therefore
accepted for bundled code only for LLM Proxy, LiteLLM, Bifrost, and llmman, whose configured endpoints permit exactly those
targets. Other bundled providers fail manifest validation if they request that policy.

`codexbar plugins list` shows locally discovered plugins. `codexbar plugins fetch <id>` displays the same approval
fields and can approve only from an interactive terminal; redirected/headless input fails closed. Browser-cookie plugins
are app-only and fail closed in the CLI.

Every CLI command discovers user plugins before loading config, so `config providers` and `config dump` include
installed plugins. Unrelated app and CLI config writes preserve unavailable plugin records, including settings and
secrets, in their original positions. Missing files, discovery failures, and platforms without the plugin runtime do
not delete saved data. `config providers` labels these entries as `plugin (not loaded)`. Their opaque fields are
redacted in `config dump` unless `--show-secrets` is explicitly requested.
After discovery, entries using an unsupported future config format remain unchanged if an edit would lose data.

Delete from Settings with **Delete…**. CodexBar removes the plugin file, matching TypeScript cache output, approval,
per-instance settings and secrets, and per-instance usage history. Invalid plugin files are listed with their validation
error and can also be deleted.

## Security and limitations

User plugins share one process-lifetime base HTTP session with a stateless delegate. An explicit network proxy uses the shared routed-session factory with the same isolation. Each request has its own response
buffer and byte limit; completion or cancellation removes its state. The session retains no plugin runtime or client.
Cookies, caches, and credential storage remain disabled, redirects are refused, and both session timeouts remain 15 seconds.

Treat a plugin like code you run locally, even though its host capabilities are narrow. Read the manifest and source,
verify every origin, and avoid installing files from untrusted repositories. Approval grants the listed origin network
authority; DNS changes after approval are outside CodexBar's threat model. Secrets are never placed in URLs or logged,
redirects cannot forward authentication, and undeclared settings/cookies/origins fail closed.

Plugins support the macOS app plus the macOS and Linux CLIs. They are excluded from widgets and all built-in-provider-only
surfaces (status feeds, token accounts, OAuth, browser automation, storage probes, local cost scanners, and provider
specific payloads). Rendering is limited to generic snapshots and declarative details. There are no remote catalogs,
downloaded plugins/assets, custom SVGs, imports, arbitrary local I/O, or compatibility fallback from an unknown ID to a
built-in provider.

The authenticated web dashboard can explicitly opt into local plugin usage with `codexbar serve --user-plugins redacted`
or `--user-plugins full`. Sharing is off by default and independent of `--identity`; redacted mode uses opaque IDs and
numbered labels, while full mode also discloses plugin names and formatted text. Existing network approval remains
required. See [the dashboard disclosure contract](dashboard-api.md#optional-local-plugin-disclosure).

## Provider switcher tabs

Enabled user plugins get their own tab by default when **Merge Icons** is enabled; the manifest can omit `topLevel`.
The tab uses the manifest name and icon. Selecting it shows that plugin’s usage followed by any enabled plugins with
explicit `topLevel: false`, which keeps the appended-card placement under provider tabs and Overview. With Merge Icons
disabled, all plugins retain appended-card placement regardless of `topLevel`.

Plugin card headers use the same title style and insets as built-in providers. Branding stays in the switcher,
and the plugin source file remains visible in plugin settings.

A single plugin works without a redundant switcher, and multiple plugin tabs work even with no built-in providers
enabled. Refresh and Cmd-R refresh the selected plugin; each card’s refresh button targets that card. Completed
refreshes update visible plugin cards, and repeated requests for the same plugin share its in-flight refresh.
When a refresh fails, the card keeps the last successful usage and shows the error plus how long ago that usage was
captured. A later successful refresh clears both warnings.
Overview continues to summarize built-in providers. This setting changes placement only: it grants no additional host
capabilities and does not change network approval.

## Over-quota snapshots

`snapshotPolicy: {percent: "preserve-overage"}` explicitly preserves finite `usedPercent` values above 100 in all rate
windows, including extra windows. Negative values still become zero, and nonfinite/non-numeric values are rejected.
The default policy (`"clamp"`) remains 0–100. Notion opts in because its allowance endpoint reports meaningful overages;
`ctx.pct` remains clamped, so a preserving plugin computes its own ratio.

## Browser session cache

Bundled providers may declare `cookiePolicy: { selection: "request-url", cache: "nonpersistent" }` alongside
`browser-cookies` and `cookieDomains`. This policy imports declared domains together as one candidate per browser
profile. It never reads or writes the persistent cookie cache. The default `imports: "app-interactive"` requires a
user-initiated app refresh. `imports: "access-gated"` delegates import admission to the existing browser access gate,
including explicit CLI cookie refreshes and already-authorized, strictly no-UI background reads. Notion and ZoomMate
declare this policy to preserve their native source behavior. The caller's interaction and explicit-retry scope follow
the importer across engine callbacks; background calls do not gain interactive authorization. Manual headers remain
usable in the CLI; Off disables both sources.

With this policy, `ctx.browser.sessions(domain)` exposes only the candidate's `id`, source label, and origin.
The header and cookie records remain in Swift, and `ctx.browser.cookieHeader` is denied. Pass the candidate ID as
`cookieSession: session.id` in any GET or POST options. The host selects unexpired cookies for the request URL,
honors host-only/domain scope, Secure, and encoded path boundaries, and retains duplicate names in longest-path-first
order. Manual headers remain bound to their originating host. Unknown, rejected, or previous-fetch IDs fail closed;
scripts cannot combine this option with a Cookie or Host override.

The production transport uses an ephemeral session without ambient cookies, credentials, or response caching.
Same-origin HTTPS redirects reselect cookies for each hop through that same matcher; cross-origin redirects are
rejected. User-installed plugins cannot request these policies.

`cache: "validated-single-entry"` opts into one host-owned cache row for the whole profile, including paired hosts.
Imported candidates are not persisted until the script calls `ctx.browser.acceptCookie(domain, session)` at its
validation boundary: ZoomMate does so after a successful bootstrap, Notion after a successful allowance response.
The call cannot accept unknown, rejected, previous-fetch, or wrong-origin IDs. Cache writes and rejection compare
against the observed entry, so late requests cannot overwrite or erase a replacement session. Interactive cookie
refreshes stage the single replacement and commit it only when the refresh succeeds; failure leaves the old entry intact.
Legacy plain headers and paired `headersByHost` entries are read by the host and upgraded on validation. No cookies
are copied into plugin storage. Candidates expose an opaque `cacheKey`, derived from the canonical credential rather
than the per-fetch ID. For this persistence policy, `ctx.cache` is process-memory-only JSON state shared across runtime
instances within the provider namespace (128 entries, 128-byte keys, 16 KiB values, maximum 24-hour TTL). ZoomMate
uses that key to reuse readable-expiry bearers until 60 seconds before expiry; bearer tokens are never persisted.

`selection: "ranked-source-domains"` also requires an ordered `sourceDomains` list drawn from `cookieDomains`.
The host selects each cookie name from the highest-ranked source within one profile, binds the result to the declared
request host, and then uses the existing URL matcher. `requiredCookies` admits only candidates containing all listed
names. Notion ranks `app.notion.com`, `www.notion.com`, `notion.com`, `www.notion.so`, and `notion.so`, requiring `token_v2`.
Ranked source domains authorize that explicit legacy-to-current-host migration; scripts still receive no cookie values.

An optional `sessionFile: {tokenField: "tokenV2", cookieName: "token_v2"}` declares migration of the provider's existing
`<provider-id>-session.json` file. It cannot name an arbitrary path and requires ranked, single-origin, validated
persistence. The host reads this candidate first in background contexts, writes the compatible file after validation,
and conditionally clears the observed file when rejected. File write-back participates in interactive refresh commit
and rollback and never runs after a failed cookie-cache commit. Files retain owner-only permissions.

`missingCookies: "omit"` allows a declared HTTPS destination to receive a request with no matching cookie; the default
is `"reject"`. ZoomMate needs omission for bearer-only manual captures and failover to a sibling host lacking a leaf
cookie. This never forwards the first host's cookie to its sibling and never permits undeclared destinations.
Qwen Cloud's cross-origin dashboard navigation remains outside this contract.

Bundled plugins that declare multiple cookie domains use separate Keychain-backed cache scopes for each requested
domain under the default header policy. Single-domain plugins retain their existing provider cache.
Declare the request host and any shared parents, then ask for the request host. The broker treats a declared
parent of another cookie domain as a discovery scope only and refuses raw headers for it before cache access.
Use request-URL cookie selection for sites that need both hosts as destinations. Manual headers bypass the
cache and browser import, and Off fails before either is accessed.

Call `ctx.browser.rejectCookie(domain)` after the server rejects a session. The host checks the declared domain and
evicts only the cached entry observed by that fetch (each domain is pinned for the fetch lifetime); a newer session and other domains remain intact. Manual headers
are never erased. User plugins do not persist cookie headers; rejecting a candidate lets their iterator advance.

## Bundled provider examples

[Trae CN](traecn.md) uses the shared browser-session broker and two read-only JSON POSTs. Its short-lived
service token stays within one refresh; no native fetcher or parallel credential store is needed.

Bundled scripts own requests, error classification, and snapshot mapping; Swift supplies registration, settings, and credential/origin validation. These examples illustrate contracts that differ from the minimal plugin:

| Provider | Contract |
| --- | --- |
| [llmman](llmman.md) | `llmman.ts` reads loaded-model memory from the local `llmman serve` node report. Its API key is optional, so the script sends it without host-owned `auth`. |
| [Chutes](chutes.md) | `chutes.ts` preserves subscription context, allows empty usage, and fetches optional quota details on both engines. Swift supplies credentials and validated API origins. |
| [Abacus AI](abacus.md) | `abacus.ts` runs required credits GET and optional billing POST concurrently, with calendar-month pacing on both engines. Swift supplies Chrome-first validated sessions in lazy batches and a configured refresh budget capped at 90 seconds; at most five candidates are tried. |
| [ai&](aiand.md) | `aiand.ts` follows paired log cursors and sums decimal costs with integer arithmetic before display conversion. Empty windows omit cost; capped/incomplete pagination is estimated. |
| [DevPass](devpass.md) | `devpass.ts` reads billing-cycle and premium weekly credits from LLM Gateway's key-status API; Swift registers the provider and API-key setting. |
| [xKiro](xkiro.md) | `xkiro.ts` reads daily free tokens and UTC reset from the usage API; Swift registers the provider and API-key setting. |
| [Moonshot](moonshot.md) | `moonshot.ts` runs on both engines. Swift resolves the regional credential and `BASE_URL`; the script validates fixed International/China origins and uses `ctx.format.currency` for identity-only balance/deficit text. |
| [DeepInfra](deepinfra.md) | Both engines require both billing GETs, preserve prepaid deductions and monthly cents conversion, and retry transient failures once. |
| [ZenMux](zenmux.md) | Both engines require subscription quotas. Optional USD PAYG enrichment failures preserve quotas except for credential rejection and cancellation. |
| [Atlas Cloud](atlascloud.md) | Fixed-origin bearer GET returns the account balance as generic details without quota windows. Script classifies HTTP failures; the host bounds retries. |
| [Vercel AI Gateway](vercel.md) | Fixed-origin bearer GET returns team credits, optional Token Pass details, and a present 5-hour window as the primary quota; a named monthly quota is added when a positive grant and remaining credit are reported. Script classifies HTTP failures; the host bounds retries. |
| [GitKraken AI](gitkraken.md) | First-party bearer GET with optional organization scope returns generic weekly windows/details. |
| [Charm Hyper](hyper.md) | Declared-domain cookies read the signed-in Hyper dashboard; a secure API key reaches the fixed credits endpoint. TypeScript owns session preference, API fallback, errors, and HC balance parsing. |
| [Zed](zed.md) | Swift discovers editor settings and Keychain credentials. Opt-in browser billing uses only the declared `zed.dev` cookie session, never editor credentials. |
| [Aixy](aixy.md) | TypeScript maps key-scoped usage and budgets; the host validates the configured gateway origin and supplies the API key. |
| [Qwen Cloud](qwen-cloud.md) | `qwencloud-team.ts` discovers the billing selector and fetches Team credits through form POSTs. Native Qwen cookie selection supplies one opaque dashboard session; Individual remains native as the fallback. |
| [Raycast](raycast.md) | `ctx.browser.sessions` retries candidates for declared `raycast.com` / `www.raycast.com` domains. The broker prefers exact-host cookies over same-name parent cookies and excludes sibling/lookalike hosts. |
| [Muse (muse.ai)](museai.md) | `ctx.browser.sessions` for `muse.ai`, with `persistent-storage` holding the deploy-specific server-action ID. HTTP 400/404 triggers one rediscovery from the signed-in page's chunks; transient failures retain the cached ID. |

## Native adapters with declarative registration

Ollama's API-key strategy runs `ollama-api.ts` on both engines: a fixed-origin bearer GET reads the included allowance, reset, and purchased balance into the existing Monthly and Credits presentation. Cookie import and HTML parsing remain native. The public legacy catalog fetcher remains available for CodexBarCore API compatibility but is no longer used by provider refreshes.

Hugging Face, Nous, Fireworks, xAI, Venice, and Zed also declare `PluginProviderSpec` values. Hugging Face keeps its
serialized, retained script runtime and CLI-token reader. Nous keeps Hermes credential validation and diagnostics;
Fireworks keeps account-slug projection and its typed result-persistence policy. xAI shares the API-key and workspace
fields, with provider-owned team-ID validation. Venice and Zed share their cookie-field declarations while retaining
native source selection and app settings, including Zed's default-Off browser policy.

The spec accepts typed status-page, token-cost, settings-section, and plugin-result-policy options. These contracts are
also needed by the remaining OpenAI API, OpenRouter, Moonshot, and z.ai descriptors; their distinct branding, config
normalization, credit, and pacing contracts still require a separate migration. Native fetch-plan and credential
adapters remain provider-owned, as with ClinePass. A metadata migration must not replace a retained runtime or broaden
credential discovery merely to use the default script builder.

## Selected browser profiles

A bundled plugin can declare `cookiePolicy.store: "selected-profile"` with `selection: "request-url"`,
`cache: "nonpersistent"`, `imports: "access-gated"`, a nonempty `requiredCookies` list, and a `sessionURL` on
its single declared request host. Its `PluginProviderSpec.WebSource` registers a settings section with
`selectedProfileBrowsers`; the shared **Browser** and **Browser profile** pickers persist `browserID` and
the explicit `browserProfileID`. The first registered browser preserves legacy configurations without a
`browserID`; it does not select a profile. Unsupported browser IDs fail closed. Changing the browser clears
the profile selection, previous measurements, and pending fetches. Safari requires a concrete cookie file;
the importer's browser-wide placeholder is rejected.
There is no default profile, Manual header path, other-profile fallback, or cookie-cache read/write.
The single-browser `selectedProfileBrowser` initializer and property remain supported for source compatibility
with the public `CodexBarCore` API shipped in v0.73.0. New registrations use `selectedProfileBrowsers`; the legacy
property returns `nil` for registrations that support multiple browsers.

The host fingerprints the selected browser/profile and the applicable required cookies before fetching. After
success, failure, or cancellation it reads that same profile again under the background no-interaction gate.
Only matching, unambiguous live ownership authorizes publication or transient-error retention. Cookie values and
the digest stay in Swift; neither is exposed to the script, logs, or serialized usage. Preference cookies do not
change ownership. Changes are detected on refresh, not continuously. Unreadable or changed sessions fail closed.
Selected-profile responses omit `Cookie`, `Set-Cookie`, and `Set-Cookie2` headers from the script-facing response;
ordinary headers remain available. Response cookies are neither applied to the browser nor persisted by the host.

Providers without stable account identity can set `history: .unavailable` and `burnDownWidgetSelectable: false`
on the spec. Langdock uses these capabilities and does not backfill missing reset dates from prior sessions.
Providers with both widget capabilities disabled are omitted from widget files. Selected-profile usage is never
exported as a cloud account snapshot: its ownership can only be verified on the importing device.

## Search and research credit providers

[Tavily](tavily.md) reads account-plan, API-key, and pay-as-you-go credits through the public usage API;
[Linkup](linkup.md) reads its prepaid USD balance. Both use explicit API keys and the shared `PluginProviderSpec`.
[Exa](exa.md) reads selected-key monthly spend using a support-enabled Team Management service key and API key ID.
[TinyApi](tinyapi.md) reads aggregate available credits through its website session and the shared cookie host.
These plugins omit undocumented reset dates, credit-bucket splits, and live request-rate headroom.

## Spend-limit providers

[Munito](munito.md) reads today's and this month's spend against the organization's spend limits from the Admin API
with a bearer key that holds Read account data permission. The organization read is best-effort; missing or zero
limits keep the spend rows without a percentage window, and no reset time is guessed.

## Balance and today's spend providers

[OpenGateway](opengateway.md) reads team balance, model credits, key status, and key spending limits from one
bearer GET. A positive daily limit supplies exact today spend and the daily cost meter; otherwise today's spend is
estimated from locally persisted balance changes, and menu bar Cost today marks it as estimated.

[Architect Inference](architectinference.md) reads the exchange balance and cursor-pages today's receipts until
local midnight or a 10-page cap. Settled and credited receipts supply today's spend, tokens, and request count;
reserved and pending receipts stay out of the total, and a capped scan reports that it is partial.

## Generative media credit providers

[fal](fal.md) reads the account credit balance from the Platform API billing endpoint with a `Key`-scheme API key
that holds billing read access. A successful response without the credits block is reported as a temporary provider
outage rather than a parse failure, so the last good balance stays visible.

[FLORA](flora.md) reads one workspace's available USD balance and UTC month-to-date spend with a bearer API key
that holds billing permission. Its explicit workspace ID also supports keys whose workspace list is empty
because they lack read permission. Unavailable spend keeps its documented reason instead of becoming zero.

[Parallel](parallel.md) reads the prepaid credit balance through the shared cookie host with a session-cookie POST
to the platform dashboard's internal balance endpoint. Parallel API keys cannot read the balance, and its Account API
needs OAuth, so the provider is web-only. A changed response shape fails parsing instead of reporting zero.

[Higgsfield](higgsfield.md) reads the selected workspace’s plan credits with one bearer GET. Its native adapter
reads the existing Higgsfield CLI session and leaves sign-in, workspace selection and renewal to the CLI.

[Proton Lumo](lumo.md) reads the API credit balance with a Lumo Code file login or one manual AUTH cookie.
The adapter passes only the session UID and token as secrets. Lumo Code retains control of renewal.

---
summary: "Provider authoring guide: shared host APIs, provider boundaries, and how to add a new provider."
read_when:
  - Adding a new provider (usage + status + identity)
  - Refactoring provider architecture or shared host APIs
  - Reviewing provider boundaries (no identity leakage)
---

# Provider authoring guide

Goal: adding a provider should feel like:
- add one folder
- define one descriptor + strategies
- add one implementation (UI hooks only)
- done (tests + docs)

This doc describes the **current provider architecture** and the exact steps to add a new provider.

## Terms
- **Provider**: a source of usage/quota/status data (Codex, Claude, Gemini, Antigravity, Cursor, …).
- **Descriptor**: the single source of truth for labels, URLs, defaults, and fetch strategies.
- **Fetch strategy**: one concrete way to obtain usage (CLI, web cookies, OAuth API, local probe, etc.).
- **Host APIs**: shared capabilities we provide to providers (Keychain, browser cookies, PTY, HTTP, WebView scrape, token-cost).
- **Identity fields**: email/org/plan/loginMethod. Must stay **siloed per provider**.

## Architecture overview (now)
- `Sources/CodexBarCore`: provider descriptors + fetch strategies + probes + parsing + shared utilities.
- `Sources/CodexBar`: UI/state + provider implementations (settings/login/menu hooks only).
- Provider IDs are compile-time: `UsageProvider` enum (used for persistence + widgets).
- Provider wiring is descriptor-driven:
  - `ProviderDescriptor` owns labels, URLs, default enablement, and fetch pipeline.
  - `ProviderFetchStrategy` objects implement concrete fetch paths.
  - CLI + app both call the same descriptor/fetch pipeline.

Common building blocks already exist:
- PTY: `TTYCommandRunner`
- subprocess: `SubprocessRunner`
- cookie import: `BrowserCookieImporter` (Safari/Chrome/Firefox adapters)
- OpenAI dashboard web scrape: `OpenAIDashboardFetcher` (WKWebView + JS)
- cost usage: local log scanner (Codex + Claude)

Browser discovery policy belongs to the provider. Use `ChromiumLocalStorageDiscovery.defaultBrowsers` for
catalog-derived Chromium storage discovery; the shared traversal handles localStorage, sessionStorage, and
origin-filtered IndexedDB. Cookie imports use `ProviderBrowserCookieDefaults.defaultImportOrder`, the shared catalog
order. Keep that metadata non-nil on macOS so web providers can participate in `codexbar cookie refresh` and `--all`.
For app-only imports, have `cli.allowsBrowserCookieImport` consult the same policy as the web strategy. The CLI
reports these providers as skipped under `--all` and rejects explicit requests before the browser access gate.
`BrowserCookieAccessGate` keeps background and settings-triggered refreshes noninteractive. Chromium imports check
for cookies matching the provider's hosts before requesting Safe Storage; a manual action shares at most one
interactive Keychain read across all providers and browsers. Denials retain the six-hour browser and Chromium-family
cooldown, including manual retries; only `codexbar cookie refresh --allow-keychain-prompt` explicitly overrides it.
Session validation is lazy: stop at the first working browser and continue only after a missing or rejected session.
Plugin permission errors retain recovery advice for each blocked browser. A decryption denial supersedes a profile
denial only for that same browser; Safari points to Full Disk Access while Chromium profile denials point to
Files & Folders. A working session from another browser still wins over these permission errors.
Safari needs filesystem access (potentially Full Disk Access), while Firefox and Zen read unencrypted cookie stores;
none of those browsers needs a Safe Storage Keychain grant. Firefox and Zen detection checks visible folders
under `Profiles/` for `cookies.sqlite`, including custom profile names, without opening the database.
A denied or unavailable store remains skippable.
Restrict a provider to a browser subset only with a documented technical reason next to the code. WorkBuddy retains
Chrome because its sessions bind to the Chrome User-Agent supplied by the host; Devin reads Chromium local storage
rather than cookies. Preserve explicit browser/profile pickers and full-catalog preferred orderings.
Plugin cookie settings display the provider's catalog-derived supported-browser names and a Manual fallback. Use the
same `ctx.browser.supportedBrowsers` names in plugin sign-in guidance; never maintain a second browser-name list.

Provider behavior is descriptor-driven. Two flat first-party manifests form the closed bootstrap boundary:
`ProviderManifest` lists core descriptors and `ProviderImplementationManifest` lists app implementations. The registries
retain thread-safe `register(_:)` methods for future dynamic providers.

Runtime settings follow the same boundary. A provider owns its `ProviderSettingsSectionKey` and section payload in its
core folder, registers that key on its descriptor, and contributes the payload from its app implementation. The generic
`ProviderSettingsSnapshot` container performs the sole type-erased cast behind its constrained subscript; provider-local
accessors keep fetch strategies fully typed. App fetch contexts construct only the requested provider's section plus
the shared debug flags, reading current settings for each fetch. Providers that share a payload type still declare a
distinct key for each `ProviderInstanceID`, while providers with no runtime settings receive an empty section from the
descriptor default.

Credential and config behavior follows the descriptor boundary too. Providers with credentials register a Sendable
`ProviderCredentialAdapter` that owns config-to-environment projection, token resolution, token-account support,
diagnose classification, validation, and missing-credential messaging; a missing adapter means the provider has no
credential behavior. Typed settings-section registrations optionally expose cookie settings and a CLI credential
contribution, so the app, CLI, and plugin cookie broker consume the same provider-owned settings shape.
`codexbar diagnose` reports credential modes even when a request fails. Use the provider's credential
readers to recognize usable environment inputs and complete login pairs. A strategy being available does
not establish that credentials are configured. Include only fixed mode names in the summary.
Manual config-cookie support is declared by the settings-section registration or its credential environment
projection. Cookie settings opt in; selected-browser-profile settings do not. The CLI must not infer manual-cookie
support from a web source, because that source may only consume a selected profile.

Alibaba Coding Plan, Alibaba Token Plan and MiniMax treat a blocked redirect to a known HTTPS login host
as a rejected web session. Automatic lookup can discard the stale cache and retry. Explicit cookies stay
authoritative. Unrelated redirects and API-key calls keep their HTTP errors.

An explicitly selected Automatic cookie source leaves saved cookie accounts inactive in the app and CLI.
Omitting the source in configuration preserves the selected account. Selecting an account in Settings or
requesting it explicitly in the CLI still uses that account. API keys, OAuth and config folders are independent.

Provider errors opt into credential-expiry notifications through `ProviderAuthenticationFailure` in CodexBarCore.
Only the terminal failure begins an episode. Repeated failures stay silent until the same account recovers.

Automatic cookie traversal reads one browser at a time in the provider's existing order. Fetchers validate
its candidate sessions before requesting another browser; missing or rejected sessions retain fallback.
The plugin broker applies the same rule to both header and cookie-jar imports, while explicit browser/profile
selections remain isolated. Public exhaustive import APIs retain their array return types; live fetches consume
lazy candidates instead. The shared candidate retry runner checks cancellation before reading candidates and
before attempts, so a cancelled refresh stops traversal even after a retryable authentication failure.

Snapshot-backed spend sources keep a current-config publication even when a successful provider fetch explicitly
reports unavailable analytics. That settled state stays unavailable in Overview and Usage & Spend; it is not zero
spend and does not trigger an extra provider fetch when those surfaces fill missing data. Repeated unavailable
results do not advertise a recovery to the dashboard. Missing publications,
changed credentials or account scope, and failed refreshes that clear their publication still need a fetch.

### Provider architecture gatekeeper threat model

`ProviderArchitectureGatekeeperTests` is a drift tripwire against honest architecture mistakes by future contributors
and AI agents. Its scope is deliberately narrower than a Swift parser's: the lexical scanner detects dotted provider
case literals, including qualified, labeled, and multiline statements, and lowercase raw provider-ID string literals
in every single-statement position (including assignments, bare function arguments, dictionary keys and values, array
elements, and returns). It scans shipped Swift under `Sources/**` and `WidgetExtension/**`, with suppressions applied to
exact provider tokens rather than whole statements.

The following are out of scope by design:

- Dotted provider cases whose role requires real expression parsing, including implicit closure returns and
  closure-body dataflow. A line-and-statement lexical scan cannot model those positions honestly.
- String concatenation, reflection, and dynamic lookup. Their runtime values are not recoverable from literal-token
  matching.
- Provider literals nested inside the arguments of a suppressed call (for example a routing call passed into a logging
  call). Attributing a literal to the inner rather than the outer call requires expression-tree parsing.
- Multi-line block comments interleaved with an expression. Single-line `/* ... */` comments are blanked before
  scanning; comments spanning statement lines are treated as ending the scanned code for that line.
- `Tests/**`, where fixtures legitimately name providers, and non-Swift files, because this tripwire is scoped to
  shipped Swift architecture.

This is engineering scoping, not a claim of adversarial completeness: the gatekeeper is a lexical drift tripwire for
honest mistakes. If in-the-wild drift is ever observed slipping past it, the concrete upgrade path is to replace the
lexical policy scan with a SwiftSyntax-based implementation that can model expressions and dataflow.

## Provider descriptor (source of truth)

Introduce a single descriptor per provider:
- `id` (stable `UsageProvider`)
- display/labels/URLs (menu title, dashboard URL, status URL)
- UI branding (icon name, primary color, 2–3-color confetti palette); see the [palette audit](provider-palette.md) for sourced accents and contrast decisions.
- capabilities (supportsCredits, supportsTokenCost, supportsStatusPolling, supportsLogin)
- fetch plan (allowed `--source` modes + ordered strategy pipeline)
- CLI metadata (cliName, aliases, version provider)
- account behavior (e.g., `usesAccountFallback` for Codex auth.json)
- `nativeAppBundleIdentifiers`: exact provider-owned desktop app bundle IDs for the opt-in frontmost merged icon. The shared monitor matches only enabled providers and rejects ambiguous matches; general-purpose browsers and terminals must not claim a provider.

For snapshot-backed spend, `tokenCost.isUsageUnavailable` distinguishes missing analytics from confirmed empty history
when no cost projection exists. Balance providers such as DeepSeek and xAI declare this on their descriptors so a
successful balance fetch alone cannot establish zero spend. Both normal refreshes and direct publication use the same
shared publisher; pending local history retains the last published spend.

UI and settings should become descriptor-driven:
- no provider-specific branching for labels/links/toggle titles
- minimal provider-specific UI (only when a provider truly needs bespoke UX)

For detail-backed balances, set `presentation.menuBarBalanceDetailLabels` to the provider's ordered row labels.
The shared menu bar resolver uses the first reported row for Balance elements and, when no quota window exists,
automatic text. Keep real percentage windows intact; do not fabricate a quota for a credits-only account.
Providers that store a remaining prepaid amount in `ProviderCostSnapshot.balance` set
`presentation.menuBarBalanceUsesPrepaidCost`. The shared resolver formats it in the snapshot currency for Balance
elements and passes USD amounts to Balance remaining conditionals. Legacy menu bar text never shows it, so the
balance sits beside subscription quotas rather than replacing them.

Providers may return `.automaticCandidates` from `presentation.menuBarWindowResolver` to declare eligible
competing quotas. The shared app resolver ranks those windows by depletion forecast, then used percentage.
Return `.resolved` for authoritative selections such as ordered credit pools or product-specific fallback;
`.unhandled` lets Auto rank the standard lanes. Keep optional/model-only exclusions inside the descriptor.

## Setup declarations

`ProviderDescriptor.setup` owns static CLI setup guidance beside the provider. The default is `.unknown`;
do not infer required inputs from fetch modes or supported credential types. Declare alternative routes with stable
provider-local IDs, supported platforms, required inputs, and localized hints. Optional enrichment belongs in
`optionalCapabilities`. Declarations contain names only and must never resolve secrets, inspect authentication,
import browser data, start login, or fetch usage. See [the CLI setup contract](cli.md#configuration).
Set `presentation.legacyMenuBarShowsBalance` to `false` when legacy percentage, pace and reset-time modes
must retain their allowance metric. Explicit Balance elements still use the reported balance.

## Fetch strategies

A provider declares a pipeline of strategies, in priority order. Each strategy:
- advertises a `kind` (cli, web cookies, oauth, api token, local probe, web dashboard)
- declares availability (checks settings, cookies, env vars, installed CLI)
- fetches `UsageSnapshot` (and optional credits/dashboard)
- can be filtered by CLI `--source` or app settings

For direct HTTPS web requests, `hasDirectWebSource` checks the same credentials as the fetch strategy.
Keep it free of browser discovery and cache reads. The Linux CLI checks this before allowing a web source.
Auto can also use an available non-web strategy.

The pipeline resolves to the best available strategy, and falls back on failure when allowed.
Each run returns a `ProviderFetchOutcome` with **attempts + errors** for debug UI and CLI `--verbose`.
Strategies are available and stop after a fetch error by default, letting fetch-time validation report precise errors.
Override `isAvailable` for source/configuration guards and `shouldFallback` when another source may be tried.
If no strategy is available, the shared error names the provider and suggests checking the usage source and
sign-in details. Use the fetch plan's `unavailableMessage` for a more specific recovery step. The app localizes
this message when it displays the error. A failed fetch keeps its own error.

## Host APIs are explicit, small, testable
Expose a narrow set of protocols/structs that provider implementations can use:
- `KeychainAPI`: read-only, allowlisted service/account pairs
- `BrowserCookieAPI`: import cookies by domain list; returns cookie header + diagnostics
- `BrowserLocalStorageAPI`: read origin-scoped key/value snapshots across browser profiles
- `PTYAPI`: run CLI interactions with timeouts + “send on substring” + stop rules
- `HTTPAPI`: URLSession wrapper with domain allowlist + standard headers + tracing
- `WebViewScrapeAPI`: WKWebView lease + `evaluateJavaScript` + snapshot dumping
- `TokenCostAPI`: Cost Usage local-log integration (Codex/Claude today; extend later)
- `StatusAPI`: status polling helpers (Statuspage + Workspace incidents)
- `LoggerAPI`: scoped logger + redaction helpers

Rule: providers do not talk to `FileManager`, `Security`, or “browser internals” directly unless they *are* the host API implementation.

Provider-owned URLSession requests use `proxyData(for:delegate:)` (also used by `ProviderHTTPClient`) so
app and CLI proxy selection cannot bypass a provider's cookie, redirect or credential policy. Callback-based
clients use `ProviderNetworkProxy.session(for:copying:)` and invalidate any returned replacement after the
request. Redirect delegates that permit cross-origin navigation also check
`ProviderNetworkProxy.allowsRedirect(from:to:)` before forwarding. See [network proxy settings](configuration.md#network-proxy).

## Provider-specific code layout
- `Sources/CodexBarCore/Providers/<ProviderID>/`
  - `<ProviderID>Descriptor.swift` (descriptor + strategy pipeline)
  - `<ProviderID>Strategies.swift` (strategy implementations)
  - `<ProviderID>Probe.swift` / `<ProviderID>Fetcher.swift`
  - `<ProviderID>Models.swift`
  - `<ProviderID>Parser.swift` (if text/HTML parsing)
- `Sources/CodexBar/Providers/<ProviderID>/`
  - `<ProviderID>ProviderImplementation.swift` (settings/login UI hooks only)

## Minimal provider example (copy-paste)

```swift
import Foundation

public enum ExampleProviderDescriptor {
    public static let descriptor: ProviderDescriptor = Self.makeDescriptor()

    static func makeDescriptor() -> ProviderDescriptor {
        ProviderDescriptor(
            id: .example,
            metadata: ProviderMetadata(
                id: .example,
                displayName: "Example",
                sessionLabel: "Session",
                weeklyLabel: "Weekly",
                opusLabel: nil,
                supportsOpus: false,
                supportsCredits: false,
                creditsHint: "",
                toggleTitle: "Show Example usage",
                cliName: "example",
                defaultEnabled: false,
                isPrimaryProvider: false,
                usesAccountFallback: false,
                dashboardURL: nil,
                statusPageURL: nil),
            branding: ProviderBranding(
                iconStyle: .init(provider: .example),
                iconResourceName: "ProviderIcon-example",
                color: ProviderColor(red: 0.2, green: 0.6, blue: 0.8),
                confettiPalette: [
                    ProviderColor(hex: 0x3399CC),
                    ProviderColor(hex: 0x66C2FF),
                ]),
            tokenCost: ProviderTokenCostConfig(
                supportsTokenCost: false,
                noDataMessage: { "Example cost summary is not supported." }),
            fetchPlan: ProviderFetchPlan(
                sourceModes: [.auto, .cli],
                pipeline: ProviderFetchPipeline(resolveStrategies: { _ in [ExampleFetchStrategy()] })),
            cli: ProviderCLIConfig(
                name: "example",
                versionDetector: nil))
    }
}

struct ExampleFetchStrategy: ProviderFetchStrategy {
    let id: String = "example.cli"
    let kind: ProviderFetchKind = .cli

    func fetch(_: ProviderFetchContext) async throws -> ProviderFetchResult {
        let usage = UsageSnapshot(
            primary: .init(usedPercent: 0, windowMinutes: nil, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            updatedAt: Date(),
            identity: nil)
        return self.makeResult(usage: usage, sourceLabel: "cli")
    }

}
```

## Guardrails (non-negotiable)
- Identity silo: never display identity/plan fields from provider A inside provider B UI.
- Privacy: default to on-device parsing; browser cookies are opt-in and never persisted by us beyond WebKit stores.
- Reliability: providers must be timeout-bounded; no unbounded waits on network/PTY/UI.
- Numeric parsing: preserve each source's rounding contract, then use failable integer conversion to reject
  unrepresentable counts. Comparing with `Double(Int.max)` is insufficient because that boundary rounds upward.
- Degradation: prefer cached data over flapping; show clear errors when stale.

## Hosted relay eligibility

Hosted relays and upstream aggregators need enough public evidence for maintainers and users to evaluate the trust
boundary:

- An identifiable legal operator and jurisdiction.
- Verifiable authorization to resell or provide the advertised upstream access; operator self-assertion alone is not
  sufficient.
- A public operating track record that supports ongoing reliability, security, and maintenance review.

An integration can be restored when missing operator or authorization evidence becomes available.

## Adding a new provider

Adding a first-party provider currently requires all of these registration points:

1. Create `Sources/CodexBarCore/Providers/<Name>/` with the descriptor, fetch strategies, and core settings or
   credential types.
2. Create `Sources/CodexBar/Providers/<Name>/` with the app implementation and any app settings contribution or UI.
3. Add one stable case, in the intended bootstrap order, to `UsageProvider` in
   `Sources/CodexBarCore/Providers/Providers.swift`.
4. Run `Scripts/regenerate-provider-manifests.sh`. Do not edit `ProviderManifest.swift`,
   `ProviderImplementationManifest.swift`, or `ProviderInstanceIDAliases.generated.swift` directly. The generator also
   refreshes `docs/provider-ids.md`, which is linked from `docs/configuration.md`.
5. Add `Sources/CodexBar/Resources/ProviderIcon-<id>.svg` and reference it from the descriptor's branding.
6. Unless the descriptor sets `widgetSelectable: false`, add the matching case and literal
   `caseDisplayRepresentations` entry to the WidgetKit `ProviderChoice` `AppEnum`. AppIntents extracts this table
   statically, so widget display representations cannot be derived at runtime. `WidgetProviderChoiceTests` keeps the
   literal table synchronized with selectable descriptor metadata and display names.
   Also add a literal case and display entry to `BurnProviderChoice` for every provider, including providers with
   `burnDownWidgetSelectable: false`; its stable ID table is separate from runtime widget eligibility.
7. Add focused tests for the provider's parser/snapshot mapping, strategy availability and fallback, credential or
   settings projection, and CLI aliases/source validation as applicable.
8. Add or update the user-facing provider entry in `docs/providers.md`, including authentication and data-source
   guidance. Add a dedicated provider document when the integration needs more detail.

If the provider has runtime settings, add its section key and payload beside the descriptor, pass the key as the
descriptor's `settingsSection`, and return a typed contribution from the app implementation. No central settings file
or builder switch changes are needed.

If the provider has credential behavior, define its credential adapter beside the descriptor. Register token-account
metadata and config validation there, and register any cookie/settings projection through the descriptor's typed
settings section; do not add provider cases to the generic config, diagnose, CLI, or plugin broker consumers.

Descriptor-owned metadata derives icon-style identity, log-category construction, display and compact labels, default
enablement, fetch/CLI metadata, config capabilities, menu-bar metric capabilities, and icon validation. Generated
manifests derive their order from `UsageProvider`; the provider architecture gatekeeper reports missing descriptor,
implementation, icon, settings-section, or widget registrations by provider ID. The WidgetKit case and display table
remain deliberate literal exceptions because AppIntents requires statically extractable declarations.

## UI notes (Providers settings)
Providers with opt-in filesystem roots return `ProviderSettingsDirectoryListDescriptor` values from
`settingsDirectoryLists(context:)`. The shared row owns the directory picker and add/remove controls;
providers retain responsibility for path interpretation and scan scope.

Current: checkboxes per provider.

Preferred direction: table/list rows (like a “sessions” table):
- Provider (name + short auth hint)
- Enabled toggle
- Status (ok/stale/error + last updated)
- Auth source (CLI / cookies / web / oauth) when applicable
- Actions (Login / Diagnose / Copy debug log)

This keeps the pane scannable once we have >5 providers.

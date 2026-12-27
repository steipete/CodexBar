---
summary: "Mistral provider: browser cookie setup, billing usage, included API/Vibe allowances, and credits."
read_when:
  - Configuring Mistral usage
  - Debugging Mistral billing or Vibe usage requests
  - Adjusting Mistral cost, credit, or monthly-plan display
---

# Mistral Provider

CodexBar reads Mistral billing usage and subscription allowances with the Mistral web session from
`admin.mistral.ai`. It also fetches credit balance and falls back to the console Vibe endpoint when the subscription
page does not expose a Vibe allowance.

## Setup

1. Open **Settings -> Providers**.
2. Enable **Mistral**.
3. Sign in to [Mistral Admin](https://admin.mistral.ai/organization/usage) in a supported browser.
4. Leave Cookie source on **Automatic**, or switch to **Manual** and paste a `Cookie:` header from a request to
   `admin.mistral.ai`.

Manual cookies must include an `ory_session_*` cookie. A `csrftoken` cookie enables fallback Vibe requests that
require the `X-CSRFTOKEN` header.

On Linux, browser import is unavailable. For browser-backed billing, set the provider's `cookieSource` to
`manual` and its `cookieHeader` to the pasted header in `~/.config/codexbar/config.json`. For allowances
without cookies, configure an API key and use Auto or API.

Automatic import follows the shared supported-browser order. Safari requires Full Disk Access.
The shared access gate bounds Keychain prompts. Automatic import reads only unexpired cookies from
the documented Mistral domains. If no session works, CodexBar reports blocked browsers and the
permissions they need. A working session takes precedence over permission errors.

When Mistral is enabled, the app checks for `vibe` on PATH and then in `~/.local/bin` during version detection.
It runs `vibe --version` once per detection pass. Usage refreshes in the app do not run Vibe.

## Data Sources

CodexBar requests the current UTC month, subscription allowances, and credits from Mistral Admin:

- `GET https://admin.mistral.ai/api/billing/v2/usage?month=<month>&year=<year>`
- `GET https://admin.mistral.ai/subscription` (best-effort included API and Vibe allowances)
- `GET https://admin.mistral.ai/api/billing/credits` (best-effort credit balance)

If the subscription page has no Vibe allowance and a CSRF token is available, CodexBar makes a bounded best-effort
fallback request:

- `GET https://console.mistral.ai/api-ui/trpc/billing.vibeUsage?...`

For the console request, CodexBar forwards only the `csrftoken` and `ory_session_*` cookies. Other
`admin.mistral.ai` cookies stay origin-bound.

## Display

- **Included API** shows the subscription allowance's used percentage, used / total / remaining amount, and reset time.
  The menu and metric picker use the app language for this label. Widgets use their own language.
- The optional **Monthly Plan** window shows the separate Vibe Code allowance with the same details.
- API spend is computed from billed units (`value_paid`, falling back to `value`) and the pricing table. Each unit takes
  the price with the same event type, metric, group, API zone, and service tier; the table lists one metric under
  several of these, and audio-second and priority prices are far higher than standard token prices. Token totals
  and daily buckets use consumed units (`value`, falling back to `value_paid`), so plan-covered usage still counts.
  Legacy tables that omit both API zone and service tier use the unqualified price for the same event type, metric, and group.
- Token totals include API completions, Le Chat, and Vibe Code completions from the billing usage response.
- Daily usage buckets feed the inline usage dashboard.
- The provider card can show credit balance when the credits endpoint returns it.
- Allowance amounts derive from Mistral's reported percentage and allowance size, independently of billed API spend. Zero or malformed allowances are omitted without discarding a valid sibling allowance.
- The Automatic menu bar selection shows API spend when available; Included API and Monthly Plan select their respective quota percentages.
- Token-cost history is supported through the billing web session; no local log scan is used.
- Unrepresentable billing token totals fail parsing instead of crashing. Display-only model rankings omit an
  overflowing total while retaining valid cost data.
- Final input, cached, and output totals allow signed adjustments in any lane while rejecting totals outside the
  supported integer range.

## Widgets

Usage widgets follow the **Menu bar metric** picker in Mistral's provider settings. The picker appears in every menu bar
style, so Critters and Meter bars users can still pick the widget allowance. Choosing a percentage metric pins
Mistral’s layout against later global layout edits. Without a percentage, the picker changes only the stored metric
and keeps following the global layout:

- **Automatic** and **Included API** show only the API allowance, preserving the existing default.
- **Monthly Plan** shows only the Vibe allowance, falling back to Included API when the plan is missing or unknown.

Automatic shows API spend in the menu bar when billing data is available. Changing the metric updates widget rows from the existing snapshot,
without another request. After a failed refresh, widgets reselect from the last published usage snapshot and keep its
original measurement time, including across repeated metric changes. This in-memory source is cleared when provider
or account ownership is invalidated. Burn Down eligibility still requires a known window duration and reset.

## CLI Usage

```bash
codexbar usage --provider mistral --verbose
```

Text output includes both Included API and the optional Monthly Plan, each with its percentage, reset date when
available, and used / total / remaining amounts. Amounts are shown as detail, never as a reset time. This uses the
existing snapshot; no additional requests are made. JSON output is unchanged: the Monthly Plan remains in
`extraRateWindows` with the ID `mistral-monthly-plan`.

### Allowances with an API key or Mistral Vibe CLI

With `MISTRAL_API_KEY` set, `apiKey` configured for the Mistral provider, or an existing local **Mistral Vibe CLI**
login (OIDC session in macOS Keychain `ai.mistral.vibe.oidc` / `$VIBE_HOME/oidc_tokens.json`, `$VIBE_HOME/.env`,
or macOS Keychain `ai.mistral.vibe`), run:

```bash
codexbar usage --provider mistral --source api
```

This works without browser cookies, including on Linux, and does not spawn the `vibe` binary. It reads the current API
and Vibe allowances from Mistral's [Beta Billing API](https://docs.mistral.ai/api/endpoint/beta/billing) (resolving
the OIDC organization/workspace via `/v1/users/me/workspaces` when not cached in the token). API keys must grant
`see_org_inference_usage`. API and Vibe CLI results show allowances only. Billed spend, credit balance, and token
history require a billing web session.

**Auto** tries the web session first. If it fails or cookies are **Off**, Auto uses a configured key or local Vibe CLI
login unless a saved cookie account is selected. Cancelling a refresh stops both paths. If both sources fail, CodexBar
keeps the web recovery instructions unless Mistral rejected the key or the Vibe CLI OIDC session expired/was rejected.
On Linux, Auto skips automatic browser import when a key or Vibe CLI login is available and reports any billing request
failure.

**Web** uses only the session. **API / Vibe CLI** uses only the key or Vibe CLI login and cannot be combined with a
saved cookie account.

You can switch **Usage source** (`Auto`, `API / Vibe CLI`, `Web`), set **Cookie source** to **Off**, or enter an
optional **API key** directly in **Settings -> Providers -> Mistral**, or store the key from the CLI with
`codexbar config set-api-key --provider mistral --stdin`. A command-line `--source api` override applies only to that
command. Persisting `"source": "api"` in Mistral's shared config also selects API / Vibe CLI allowances in the app and
leaves saved cookie accounts inactive. Selecting a saved cookie account in the app returns to Web; editing an inactive
saved account does not change the selected source.

## Troubleshooting

### "No Mistral session cookies found"

Sign in to [Mistral Admin](https://admin.mistral.ai/organization/usage) in a supported browser, then refresh.

### "Mistral cookie header is invalid"

In manual mode, paste a full `Cookie:` header from an `admin.mistral.ai` request. The header must include an
`ory_session_*` cookie.

### "Mistral session expired or invalid"

Mistral answers an expired `ory_session_*` cookie with a redirect to `auth.mistral.ai/self-service/login`. CodexBar
treats that redirect like HTTP 401/403: in Automatic mode it clears the cached cookie and tries the browser sessions
again. If every browser session is expired too, sign in to Mistral Admin again.

### Included allowance, credits, or Vibe plan usage are missing

Subscription allowances, credits, and Vibe usage are best-effort; if an optional source fails, CodexBar keeps
valid billing usage. If billing returns an unavailable endpoint (404/410), a server error, or an unreadable report,
CodexBar keeps usable allowances or credits from the same browser session instead. Missing spend and token history
stay unavailable, never zero. If no supplemental data is usable, the refresh still fails; rejected sessions retain
normal browser recovery. Authentication and rate-limit errors do not trigger these supplemental requests.

## Related Files

- `Sources/CodexBarCore/Providers/Mistral/MistralProviderDescriptor.swift`
- `Sources/CodexBarCore/Providers/Mistral/MistralBudgetFetchStrategy.swift`
- `Sources/CodexBarCore/Providers/Mistral/MistralVibeCredentialResolver.swift`
- `Sources/CodexBarCore/Providers/Mistral/MistralUsageFetcher.swift`
- `Sources/CodexBarCore/Providers/Mistral/MistralSubscriptionBudgetParser.swift`
- `Sources/CodexBarCore/Providers/Mistral/MistralModels.swift`
- `Sources/CodexBarCore/Providers/Mistral/MistralCookieImporter.swift`
- `Sources/CodexBar/Providers/Mistral/MistralProviderImplementation.swift`

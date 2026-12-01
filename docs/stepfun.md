---
summary: "StepFun provider data sources and China/international routing for Step Plan rate limits and subscription plan name."
read_when:
  - Adding or tweaking StepFun rate limit parsing
  - Updating StepFun login flow
  - Documenting new provider behavior
---

# StepFun provider

StepFun (阶跃星辰) is a web-based provider. Usage data comes from the Step Plan rate limit API,
authenticated via an Oasis-Token obtained through a username + password login flow or an existing browser session.

## Data sources

1. **Authentication**:
   - **Region**: Choose China mainland (`platform.stepfun.com`) or International (`platform.stepfun.ai`).
     Existing installations default to China mainland. The selected region controls the dashboard, browser-cookie
     domain, login/refresh endpoints, usage endpoints, and token-cache isolation.
   - **Auto mode (default UI)**: Settings shows an **Open StepFun Platform** button. The button opens the
     `account-overview` page on the selected region's platform; CodexBar then imports the existing browser session cookie.
   - **Legacy username/password**: Existing `STEPFUN_USERNAME` + `STEPFUN_PASSWORD` or saved configuration
     remains supported for backward compatibility. The Auto settings keep the username/password fields so existing
     users can update or clear credentials that remain active.
   - **Manual mode**: Paste an Oasis-Token directly in Settings → Providers → StepFun.
   - **Environment variables**: `STEPFUN_USERNAME` + `STEPFUN_PASSWORD`, or `STEPFUN_TOKEN`.
   - **Browser session recovery (Auto only)**: Import the `Oasis-Token` cookie for the selected region's
     `platform.stepfun.com` or `platform.stepfun.ai` host through the shared browser order when configured credentials
     are missing, stale, or fail during acquisition.
     Each candidate is validated against the Step Plan API and uses the normal token-refresh flow before it is
     rejected. Only validated tokens are cached. Manual and Off modes never import browser sessions.

2. **Rate limit endpoint**
   - China: `POST https://platform.stepfun.com/api/step.openapi.devcenter.Dashboard/QueryStepPlanRateLimit`
   - International: `POST https://platform.stepfun.ai/api/step.openapi.devcenter.Dashboard/QueryStepPlanRateLimit`
   - Request headers: `Cookie: Oasis-Token=<token>`, `Content-Type: application/json`
   - Response fields:
     - `five_hour_usage_left_rate` — remaining fraction for the 5-hour window (e.g. `0.99781543`)
     - `weekly_usage_left_rate` — remaining fraction for the weekly window
     - `five_hour_usage_reset_time` — reset timestamp (string or integer)
     - `weekly_usage_reset_time` — reset timestamp (string or integer)
     - `plan_family` — plan family identifier; `2` = credit-based subscription (e.g. Mini, Pro).
       For credit plans the rate-window fields above are `0` (no window configured).
     - `plan_credit_rate_limit` — credit usage object (present for `plan_family: 2`):
       - `subscription_credit_left_rate` — remaining subscription credit fraction (e.g. `0.9641`)
       - `subscription_credit_reset_time` — credit refill/reset timestamp
       - `topup_credit_left_rate` — remaining top-up credit fraction
       - `credit_buckets` — array of `{ credit_total, credit_residual, expire_at, next_reset_at }`

3. **Plan status endpoint**
   - China: `POST https://platform.stepfun.com/api/step.openapi.devcenter.Dashboard/GetStepPlanStatus`
   - International: `POST https://platform.stepfun.ai/api/step.openapi.devcenter.Dashboard/GetStepPlanStatus`
   - Same auth headers as above
   - Response → `subscription.name` → plan name (e.g. "Plus", "Mini")
   - If this request fails, usage data is still displayed without a plan name.

## Usage details

- **Rate-window plans** (`plan_family` absent or ≠ 2):
  - **Primary window** (top bar): 5-hour rate limit (300 minutes).
  - **Secondary window** (bottom bar): weekly rate limit (10 080 minutes).
  - `usedPercent` is computed as `(1.0 - left_rate) × 100`.
- **Credit-based plans** (`plan_family: 2`, e.g. Mini, Pro):
  - **Primary window** (top bar): labeled **Credit**, showing the combined credit balance weighted from `credit_buckets`
    residual/total values when available.
  - Without bucket sizes, uses `subscription_credit_left_rate` (or `topup_credit_left_rate` when
    no subscription rate exists); the independent percentages cannot be safely added.
  - No secondary window — credit plans don't have 5h/weekly rate-limit windows.
  - Credit plans with no balance data yet display no quota windows until a credit balance is available.
  - Missing or zero reset timestamps remain unknown: no reset line or monthly pace is invented for those balances.
  - `usedPercent = (1.0 - credit_left_rate) × 100`.
- Plan name is shown as the `loginMethod` label in the menu card (e.g. "Plus").
- When auth source is set to **Off**, no background refreshes occur.
- Token expiry attempts refresh first. Browser candidates use the same refresh path, and credential-acquisition failures fall through to the validated browser-session fallback.
- The `Oasis-Webid` header/cookie must match the token's `device_id` claim. For tokens obtained
  via Auto login the device_id is the app's own; for browser-imported tokens it is derived from
  the refresh-token JWT payload.

## Key files

- `Sources/CodexBarCore/Providers/StepFun/StepFunRegion.swift` (China/international URL and cache routing)
- `Sources/CodexBarCore/Providers/StepFun/StepFunProviderConfig.swift` (legacy token migration and region config)
- `Sources/CodexBarCore/Providers/StepFun/StepFunProviderDescriptor.swift` (descriptor + web fetch strategy)
- `Sources/CodexBarCore/Providers/StepFun/StepFunCookieImporter.swift` (browser session import and validation)
- `Sources/CodexBarCore/Providers/StepFun/StepFunUsageFetcher.swift` (login flow + HTTP client + JSON parser)
- `Sources/CodexBarCore/Providers/StepFun/StepFunSettingsReader.swift` (env var resolution)
- `Sources/CodexBar/Providers/StepFun/StepFunProviderImplementation.swift` (settings fields + activation logic)
- `Sources/CodexBar/Providers/StepFun/StepFunSettingsStore.swift` (SettingsStore extension)
- `Tests/CodexBarTests/StepFunUsageFetcherTests.swift`
- `Tests/CodexBarTests/StepFunCookieImporterTests.swift`
- `Tests/CodexBarTests/StepFunProviderImplementationTests.swift`
- `Tests/CodexBarTests/StepFunRegionTests.swift`

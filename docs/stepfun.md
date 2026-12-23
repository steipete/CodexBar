---
summary: "StepFun provider data sources: username + password login for Step Plan rate limits and subscription plan name."
read_when:
  - Adding or tweaking StepFun rate limit parsing
  - Updating StepFun login flow
  - Documenting new provider behavior
---

# StepFun provider

StepFun (阶跃星辰) is a web-based provider. Usage data comes from the Step Plan rate limit API,
authenticated via an Oasis-Token obtained through a username + password login flow.

## Gateway region

In **Settings → Providers → StepFun → Gateway region**, select the site where you signed in.
The app and CLI use the same StepFun config entry. Set `stepfunRegion` to `cn` for China mainland
(`platform.stepfun.com`, the default) or `intl` for International (`platform.stepfun.ai`).
Leave the existing `region` field alone. It holds the manual Oasis-Token.

Login, token refresh, quota and plan requests use the selected host and its `oasis-appid`
(`10300` for China mainland or `20700` for International). There is no cross-site retry.
Each region has its own login cache. Changing the region keeps the saved password bound to its
original site until you replace it. Older saved passwords belong to China mainland. For an international
password, select International before entering it in Settings. The app records `stepfunPasswordRegion`
as `intl` alongside that password. Use a token from the selected site, including for token accounts
and environment variables. A conflicting token `app_id` stops the request before it leaves the device.
If `STEPFUN_TOKEN` belongs to the other site, Auto stops before trying an environment password
whose region is unknown. Replace or unset the token before using that login.
Environment credentials apply to the selected gateway. Before switching sites, replace or unset
`STEPFUN_USERNAME` and `STEPFUN_PASSWORD` as well. Only saved passwords carry a region binding.

## Data sources

1. **Authentication** — Three methods (in priority order):
   - **Auto mode**: Username + password entered in Settings → Providers → StepFun.
     CodexBar performs a 3-step login flow to obtain an Oasis-Token:
       1. `GET /` → `INGRESSCOOKIE`
       2. `POST …/RegisterDevice` → anonymous token
       3. `POST …/SignInByPassword` → authenticated Oasis-Token
     The token is cached in Keychain-backed `CookieHeaderCache` and reused until it expires.
     In Settings, changing the username retires both regional sessions. Changing the password retires
     only the selected gateway's session. An older login finishing later cannot reactivate a retired
     session. Cancelling a token refresh keeps the cache and stops password fallback.
   - **Manual mode**: Paste an Oasis-Token directly in Settings → Providers → StepFun.
   - **Environment variables**: `STEPFUN_USERNAME` + `STEPFUN_PASSWORD`, or `STEPFUN_TOKEN`.

   The macOS and Linux CLI use direct HTTPS for both Auto and Web. No browser import is needed.
   `STEPFUN_TOKEN` accepts a raw token or a cookie header containing `Oasis-Token`. In Auto, an empty
   token value leaves the environment login available. Manual uses the selected Token Account or the
   pasted token, and Off disables fetching even when a Token Account is saved.

   The CLI reads the same saved username and password as the app. `codexbar config set-cookie --provider stepfun`
   switches to Manual without overwriting the password. If you used an older CLI to set a token alongside a
   username, set the token again. The old shared field cannot safely distinguish that token from a password.
   Clearing the username also clears the saved password. Switching away from Manual keeps an older
   standalone Oasis-Token in the token field.

2. **Rate limit endpoint**
   - `POST /api/step.openapi.devcenter.Dashboard/QueryStepPlanRateLimit`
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

   International responses can also report `subscription_credit_left_rate` at the top level.

3. **Plan status endpoint**
   - `POST /api/step.openapi.devcenter.Dashboard/GetStepPlanStatus`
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
- Token expiry triggers automatic re-login (cache is cleared and the 3-step flow runs again).
- The `Oasis-Webid` header/cookie must match the token's `device_id` claim. For tokens obtained
  via Auto login the device_id is the app's own; for browser-imported (Manual) tokens it is
  derived from the refresh-token JWT payload.

## Key files

- `Sources/CodexBarCore/Providers/StepFun/StepFunProviderDescriptor.swift` (descriptor + web fetch strategy)
- `Sources/CodexBarCore/Providers/StepFun/StepFunUsageFetcher.swift` (login flow + HTTP client + JSON parser)
- `Sources/CodexBarCore/Providers/StepFun/StepFunSettingsReader.swift` (env var resolution)
- `Sources/CodexBar/Providers/StepFun/StepFunProviderImplementation.swift` (settings fields + activation logic)
- `Sources/CodexBar/Providers/StepFun/StepFunSettingsStore.swift` (SettingsStore extension)
- `Tests/CodexBarTests/StepFunUsageFetcherTests.swift`

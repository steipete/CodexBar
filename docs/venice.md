---
summary: "Venice API balance and optional browser subscription-credit details."
read_when:
  - Updating Venice authentication or credit presentation
---

# Venice

Auto and API use the configured Venice API key. They read `https://api.venice.ai/api/v1/billing/balance`,
which requires an Admin key. When that endpoint rejects the key (HTTP 401 or 403), CodexBar reads the
key's own balance from `https://api.venice.ai/api/v1/api_keys/rate_limits`, so inference keys work too.
That endpoint reports USD and DIEM balances but no DIEM epoch allocation, so allocation progress needs an Admin key. Select **Web** to read subscription credits from a signed-in
Venice browser session. Web imports cookies in the shared browser order; **Manual** accepts a Venice Cookie header.
**Off** prevents cookie import and web requests, including when a manual header remains saved.

Saved API accounts remain stored but do not own implicit Web requests. Switching back to Auto or API restores
the selected API account. Explicit CLI account selection (`--account`, `--account-index`, or `--all-accounts`)
uses that API account even when Web is configured.

A spendable USD or DIEM balance without an epoch allocation has no limit to measure against. CodexBar shows it as an
amount, without a usage bar, and the menu bar **Auto %** and **Balance** elements show that amount. CLI JSON has no
`usage.primary` in this case; read the **Balance** row in `usage.details` instead of `usage.primary.resetDescription`. For the same reason
`codexbar guard --provider venice` exits `69` (`window-unavailable`) in this case; see [CLI](cli.md). A DIEM epoch
allocation keeps its percentage, and guard still measures it.

If the API blocks consumption, CodexBar keeps the exhausted indicator and still shows a fetched balance as a neutral
currency amount. It prefers the reported consumption currency, falls back to the other known balance, and preserves
zero and negative balances. Blank currency amounts are treated as missing. A known balance does not imply that API calls are available; the unavailable-balance
message is reserved for responses that omit both balances. API balance text appears directly, without a reset-time prefix.

The web source requests `https://outerface.venice.ai/api/user/session` and reads the returned token's
subscription-credit claims. For Clerk sign-ins, it reads `__session` or `__session_<suffix>` from `venice.ai`
and sends its value as `Authorization: Bearer`, without a Cookie header. The unsuffixed session takes priority.
Legacy `__venice-auth.session-token` cookies (including numbered chunks) remain supported and take priority
when both families are present. Manual mode accepts these same session cookies in a pasted Cookie header.
Other Clerk cookies, including the longer-lived `__client` credential on `clerk.venice.ai`, are not used.

Clerk session cookies expire after about 60 seconds and refresh only while a Venice tab is active. Keep a
signed-in `venice.ai` tab active while refreshing Web usage; after expiry, reopen the tab and retry. Manual
mode needs a newly copied session cookie. Web does not mint fresh Clerk tokens for unattended background
refresh. Auto/API with a configured API key remains available for API balance reporting.

Web shows available subscription and total credits,
spending this cycle compared with the monthly refill, the bank cap, and the next refill date when reported.
These private dashboard fields may change.

Monthly refill is not a spending limit: banked credits can remain after spending exceeds one refill. Web data
therefore appears as credit details, without an exhausted quota percentage or an inferred subscription-renewal
date. Identity from API keys is never attached to browser credit data. Missing or expired sessions ask for sign-in;
a rejected browser profile can fall through to another signed-in profile.

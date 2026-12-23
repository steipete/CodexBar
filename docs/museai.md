---
summary: "Muse provider: muse.ai Free, Power, and Maximum weekly usage from browser session cookies."
read_when:
  - Configuring muse.ai usage tracking
  - Debugging muse.ai session cookies or server-action discovery
---

# Muse (muse.ai) Provider

[Muse](https://muse.ai) is Meta's personal agent. Its Free, Power, and Maximum plans share one weekly token allowance.
This is separate from [Muse Code](muse.md), which reads the `muse` CLI login.

Sign in at `muse.ai` in a supported browser for **Automatic** import, or choose **Manual** and paste a Cookie header.
Automatic import follows SweetCookieKit's default browser order, including Aside, Opera, and Opera Neon as of 0.5.5.
The Cookie source description and missing-session message list the supported browsers directly from that catalog.
Existing profile and Keychain access checks still apply. **Off** disables cookie access. For browsers outside the
catalog, choose **Manual** and paste a Cookie header from a signed-in `muse.ai` request.
CLI cookie refresh supports both `codexbar cookie refresh --provider museai --allow-keychain-prompt` and `--all`.
On Linux, use a manual Cookie header; no browser integration or Muse Code CLI login is needed. CodexBar shows the weekly
percentage, reset time, plan, tokens left (paid plans), renewal date, and any additional (top-up) tokens.

muse.ai has no usage API. `museai.js` posts the settings dialog's Next.js server action (`fetchSubscriptionAction`) with
`Sec-Fetch-*` headers and the browser's `text/plain;charset=UTF-8` content type. The action ID changes on each deploy,
so the plugin stores the ID only after a successful subscription response. On HTTP 400, 404 or 409 it searches the signed-in page's chunks
for the new ID, and otherwise follows the lazy module that preloads settings and searches that module's chunks. A redirect to `auth.muse.ai` or a
403 means that session expired, and the plugin tries the next browser session before reporting it. An HTTP 200 landing
page whose rendered `prelude.user.kind` is `loggedOut` also expires that session before discovery. This uses the site's
authentication state rather than a deploy-specific chunk or module name; escaped React flight data is supported.

Discovery recognizes both `_next/static/chunks/` and `_next/static/immutable/chunks/`, including the lazy settings
loader. Discovery fetches at most 192 page chunks and 32 settings chunks per loader, in batches of at most eight, within the host's
fetch deadline. Static chunks receive no session cookies. After a stale ID, the plugin discovers and retries once;
if the replacement action also fails, it clears the stale ID and reports that the subscription action changed.
Website changes beyond the supported loader format produce a clear parse error rather than an unbounded scan.
Timeouts, rate limits, and server errors do not trigger action discovery or discard the cached action ID.

The subscription response reports percentages, not raw weekly token totals. Paid-plan token text is preserved
from the website. Additional token balances are separate from weekly usage; if their label is absent, their
micro-dollar amount is converted to USD rather than displayed as a token count.

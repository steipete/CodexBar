---
summary: "Higgsfield plan credits for the billing workspace selected in the Higgsfield CLI."
provider_id: higgsfield
provider_name: Higgsfield
provider_auth: oauth
provider_source: Higgsfield CLI session for the selected workspace’s remaining credits and plan.
plugin_scope: One bearer GET for the selected workspace on both engines. Swift reads the existing CLI session and leaves renewal to Higgsfield.
read_when:
  - Setting up Higgsfield
  - Checking a missing or expired Higgsfield session
---

# Higgsfield

Install the [Higgsfield CLI](https://github.com/higgsfield-ai/cli#install), sign in and check your billing workspace.

```sh
higgsfield auth login
higgsfield workspace status
higgsfield account status
```

If you need to select a workspace, run `higgsfield workspace list` followed by `higgsfield workspace set <id>`.
Enable **Higgsfield** in Settings → Providers, or run `codexbar usage --provider higgsfield`.
The provider is off by default. Both `auto` and `oauth` use the same session.

The balance is in [Higgsfield plan credits](https://higgsfield.ai/creator-hub/help-center/integrations/how-do-i-access-higgsfield-via-cli).
The separate developer API has its own USD wallet. CodexBar shows the available credits and the plan when returned.
The balance endpoint supplies no allowance or credit reset date. By default, CodexBar shows the reported
balance without a percentage or countdown.

## Optional credit estimate

In **Settings → Higgsfield**, enter all three values for the workspace selected in the CLI.

1. **Monthly credits** is the full allowance shown on the [Subscription page](https://higgsfield.ai/me/settings/subscription).
2. **Extra credits** is the current unspent total from packs, promotions and automatic refills. Enter `0` if
   there are none. Use plain numbers without grouping separators and a period for fractions.
3. **Credit reset date** is the next day you expect fresh credits, in `YYYY-MM-DD` format within the next
   31 days. Only enter a date you know. [Annual billing and credit resets can differ](https://higgsfield.ai/creator-hub/help-center/plans/when-does-my-subscription-renew).

At each refresh, CodexBar subtracts the extra credits from the reported balance and divides the result by
the allowance. For example, 105.5 credits with 30.5 extra credits and a 100-credit allowance leaves
75 plan credits (75%). **Balance** still shows 105.5. The usage window and countdown are estimates.
The app and CLI share the workspace settings. They never send these inputs to Higgsfield.

Update extra credits after purchases, refills or expirations, and check all fields after a plan change.
An unreported change to extras can skew the estimate. A refresh falls back to the reported balance if
a field is blank or invalid, the plan portion is outside the allowance, or the reset day has started
in your local time zone. Enter the next date for each new cycle. Clear all three fields to remove
the saved estimate for the current workspace.

## Session and request

CodexBar reads the bearer access token and expiry from `~/.config/higgsfield/credentials.json` and the selected
`workspace_id` from `~/.config/higgsfield/config.json`. An explicit `HIGGSFIELD_WORKSPACE_ID` takes precedence.
An invalid override stops the refresh. CodexBar never launches a subprocess, copies the session to
CodexBar settings, uses the refresh token or imports browser cookies. If your session expires, sign in again with
`higgsfield auth login` and refresh CodexBar.

The bundled plugin sends one GET to
`https://fnf-api-gw.higgsfield.ai/fnf/developer/v2alpha/account/balance` with the selected UUID in
`hf-workspace-id`. The host supplies the bearer header. The script reads numeric `credits` and optional
`subscription_plan_type` and ignores `email`. A missing or malformed balance fails the refresh.

This is the first-party CLI backend verified with Higgsfield CLI 1.2.2. Its alpha route and local file formats
can change. To check a discrepancy, compare with `higgsfield account status --json` in the same workspace.
Redact personal data before sharing output.

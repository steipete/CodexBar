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
It does not infer a credit limit, percentage or renewal date.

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

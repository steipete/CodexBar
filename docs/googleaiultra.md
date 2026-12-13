---
summary: "Show the shared monthly Google AI Ultra coding-agent allowance using the Hermes Agent CLI."
provider_id: googleaiultra
provider_name: Google AI Ultra
provider_auth: cli
provider_source: Shared monthly coding-agent allowance and reset from the signed-in Hermes Agent CLI.
read_when:
  - Setting up or troubleshooting Google AI Ultra
  - Distinguishing the shared coding-agent allowance from Gemini or Antigravity limits
---

# Google AI Ultra

[Google's pilot](https://aistudio.google.com/docs/google-ai-plan-in-other-apps) gives eligible personal Ultra
subscribers a monthly allowance shared across participating coding agents and models. Google lists the pilot
through January 9, 2027. [Gemini](gemini.md), [Antigravity](antigravity.md) and
[Google Developer Program](googledeveloper.md) measure separate limits.

## Setup

1. Install [Hermes Agent](https://hermesagent.com/docs/guides/google-gemini) with the
   [official Google plugin](https://github.com/NousResearch/hermes-official-plugins/blob/b39209a8450d8c67adcc25a6f988574574681da1/google/usage.py)
   and sign in to Google AI Ultra in Hermes. Plugin version 1.1.0 supports account usage.
2. On macOS, check the command below in Terminal before enabling the provider. The
   [Hermes Google plugin](https://github.com/NousResearch/hermes-official-plugins/blob/b39209a8450d8c67adcc25a6f988574574681da1/google/account_store.py#L426-L440)
   can request Keychain access, including during a background refresh. Resolve any access prompts in Hermes.
3. Enable **Google AI Ultra** in CodexBar under **Settings → Providers**.

On refresh CodexBar runs the [Hermes usage command](https://hermesagent.com/docs/reference/cli-commands#hermes-usage)
with the active Hermes profile:

```sh
hermes usage --provider google-ai-ultra --json
```

Hermes handles authorization, token renewal and the quota request. CodexBar never reads Hermes credentials,
runs authentication commands or connects to Google for usage. It runs the CLI with closed stdin, a private
working directory, a 90-second timeout and a 1 MiB output limit. Overlapping refreshes share one run.
Background requests follow the normal CodexBar refresh interval. A manual refresh can request a new reading sooner.

## What the card shows

CodexBar displays the **Monthly allowance** window and optional reset. It uses Hermes's `used_percent`
and `fetched_at` timestamp. The JSON report supplies no verified account identity or per-model breakdown.
Missing, expired or malformed reports never count as zero usage.

If usage is unavailable, run the command above in a terminal to check the active profile. If Hermes reports
no usage endpoint, update Hermes and its Google plugin. If signed out, sign back in through Hermes.
To check what CodexBar sees, run `codexbar usage --provider googleaiultra --json`. The aliases
`google-ai-ultra` and `ai-ultra` also work.

---
summary: "Show the shared monthly Google AI Ultra coding-agent allowance using the Hermes Agent or OMP CLI."
provider_id: googleaiultra
provider_name: Google AI Ultra
provider_auth: cli
provider_source: Shared monthly coding-agent allowance and reset from the signed-in Hermes Agent or OMP CLI.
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

Check your CLI in Terminal, then enable **Google AI Ultra** under **Settings → Providers**.
CodexBar tries Hermes first and falls back to OMP if Hermes is missing or fails. To use only one CLI,
set `HERMES_CLI_PATH` or `OMP_CLI_PATH` to its absolute path. Hermes takes precedence if both are set.
If the Hermes executable has moved, CodexBar also looks for Hermes on PATH.

### Hermes Agent

1. Install [Hermes Agent](https://hermesagent.com/docs/guides/google-gemini) with the
   [official Google plugin](https://github.com/NousResearch/hermes-official-plugins/blob/b39209a8450d8c67adcc25a6f988574574681da1/google/usage.py)
   and sign in to Google AI Ultra in Hermes. Plugin version 1.1.0 supports account usage.
2. On macOS, check the command below in Terminal before enabling the provider. The
   [Hermes Google plugin](https://github.com/NousResearch/hermes-official-plugins/blob/b39209a8450d8c67adcc25a6f988574574681da1/google/account_store.py#L426-L440)
   can request Keychain access, including during a background refresh. Resolve any access prompts in Hermes.

On refresh CodexBar runs the [Hermes usage command](https://hermesagent.com/docs/reference/cli-commands#hermes-usage)
with the active Hermes profile:

```sh
hermes usage --provider google-ai-ultra --json
```

### OMP (Oh My Pi)

Use `/login` in [OMP 19.6.0 or later](https://github.com/can1357/oh-my-pi/blob/main/docs/providers.md)
to sign in to Google AI Ultra. Check the report in Terminal.

```sh
omp usage --provider google-ai-ultra --json --no-extensions
```

Without a CLI path override, `OMP_PROFILE` (or `PI_PROFILE` if unset) selects OMP when installed.
CodexBar runs OMP once for that profile or the default. It never searches other profiles.
Use a dedicated profile with one Ultra account. CodexBar reports an error if OMP returns multiple Ultra accounts.
OMP 19.8.11 can refresh other providers in the same profile before filtering the output.

The CLI handles authorization, renewal and quota requests. CodexBar never reads CLI credentials,
runs authentication commands or connects to Google for usage. It runs the CLI with closed stdin, a private
working directory, a 90-second timeout and a 1 MiB output limit. Google AI Ultra follows CodexBar’s normal
refresh schedule and coalescing rules.

## What the card shows

CodexBar displays the **Monthly allowance** window and optional reset. It uses Hermes's `used_percent`
and `fetched_at`, or OMP's monthly `amount.used` (`usedFraction` fallback), `fetchedAt` and optional email.
Missing, expired or malformed reports never count as zero usage.

If Hermes reports no usage endpoint, update its Google plugin. If OMP fails, update OMP and check `/login`.
To check what CodexBar sees, run `codexbar usage --provider googleaiultra --json`. The aliases
`google-ai-ultra` and `ai-ultra` also work.

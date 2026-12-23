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

CodexBar reads the allowance from either **Hermes Agent** or **OMP (oh-my-pi)**. When both are installed,
CodexBar tries Hermes first and falls back to OMP automatically unless `OMP_CLI_PATH`, `OMP_PROFILE`, or
`PI_PROFILE` selects OMP directly.

### Option 1: Hermes Agent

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

### Option 2: OMP

1. Install OMP and sign in to Google AI Ultra with `/login google-ai-ultra`.
2. On macOS, check the command below in Terminal before enabling the provider so any Keychain access prompts
   for OMP's credential store are resolved first:

```sh
omp usage --provider google-ai-ultra --json --no-extensions
```

3. Enable **Google AI Ultra** in CodexBar under **Settings → Providers**.

When `OMP_PROFILE` (or `PI_PROFILE`) is set, CodexBar passes `--profile <name>` and queries only that profile.
When unset (for example from the macOS menu-bar app), CodexBar tries the default OMP profile first and, if
unsigned, checks initialized named profiles under `~/.omp/profiles/`. Set `OMP_CLI_PATH` or `HERMES_CLI_PATH`
to override binary discovery.

The signed-in CLI handles authorization, token renewal and the quota request. CodexBar never reads Hermes or
OMP credentials, runs authentication commands or connects to Google for usage. It runs the CLI with closed
stdin, a private working directory, a 90-second timeout and a 1 MiB output limit. Google AI Ultra follows
CodexBar’s normal refresh schedule and coalescing rules.

## What the card shows

CodexBar displays the **Monthly allowance** window and optional reset. It uses Hermes's `used_percent` and
`fetched_at` timestamp, or OMP's monthly limit `amount.used` (`usedFraction` fallback), `fetchedAt`, and
optional `metadata.email`. Missing, expired or malformed reports never count as zero usage.

If usage is unavailable, run the matching command above in a terminal to check your active profile. If Hermes
reports no usage endpoint, update Hermes and its Google plugin; if OMP fails, update OMP and check
`/login google-ai-ultra`. To check what CodexBar sees, run `codexbar usage --provider googleaiultra --json`.
The aliases `google-ai-ultra` and `ai-ultra` also work.

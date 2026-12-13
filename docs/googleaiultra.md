---
summary: "Show the shared monthly Google AI Ultra allowance from a Hermes Agent CLI export."
provider_id: googleaiultra
provider_name: Google AI Ultra
provider_auth: local
provider_source: Shared monthly coding-agent allowance and reset from a local Hermes Agent usage report.
plugin_scope: Both engines read the monthly window from a user-exported Hermes CLI report with no network access.
read_when:
  - Setting up or updating the Google AI Ultra allowance
  - Distinguishing the shared coding-agent allowance from Gemini or Antigravity limits
---

# Google AI Ultra

[Google's pilot](https://aistudio.google.com/docs/google-ai-plan-in-other-apps) gives eligible personal Ultra
subscribers a monthly allowance shared across participating coding agents and models. Google lists the pilot
through January 9, 2027. [Gemini](gemini.md), [Antigravity](antigravity.md) and
[Google Developer Program](googledeveloper.md) measure separate limits.

## Export usage from Hermes Agent

1. Sign in to Google AI Ultra in [Hermes Agent](https://hermesagent.com/docs/guides/google-gemini).
   Use a Hermes version with account usage support and the
   [official Google plugin](https://github.com/NousResearch/hermes-official-plugins/blob/b39209a8450d8c67adcc25a6f988574574681da1/google/usage.py)
   (version 1.1.0 includes this support).
2. Enable **Google AI Ultra** in CodexBar. Under **Settings → Providers → Google AI Ultra**, choose
   **Copy update command** and run it in your terminal. You can also run the following in Bash or Zsh.

```sh
(umask 077 && mkdir -p "$HOME/.codexbar" && cd "$HOME/.codexbar" &&
  tmp=$(mktemp googleaiultra.XXXXXXXX) && trap 'rm -f "$tmp"' EXIT &&
  hermes usage --provider google-ai-ultra --json > "$tmp" && mv -f "$tmp" googleaiultra.json)
```

3. Refresh CodexBar or run `codexbar usage --provider googleaiultra --json`. The aliases `google-ai-ultra` and
   `ai-ultra` also work. Repeat the export for each new reading.

The [Hermes usage command](https://hermesagent.com/docs/reference/cli-commands#hermes-usage)
runs under your selected Hermes profile. If it reports no usage endpoint, update Hermes and its official
Google plugin. If the report says usage is unavailable, check the sign-in and plan in Hermes and export again.

## What CodexBar reads

CodexBar reads only `~/.codexbar/googleaiultra.json` under `HOME`. Refreshing rereads the last export and
keeps its `fetched_at` timestamp. CodexBar never starts Hermes, reads its credentials, or sends a quota request.
Remove the export when switching accounts. The report contains no verified account identity or model shares.

The bundled plugin accepts the Google provider's **Monthly allowance** window. Hermes already reports
`used_percent`. An absent `resets_at` leaves the reset unknown. Once a reported reset passes, export a new
reading. An unavailable or invalid report never counts as zero usage.

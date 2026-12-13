---
summary: "Google AI Ultra allowance for coding agents: Hermes Agent sign-in reuse and the monthly allowance endpoint."
provider_id: googleaiultra
provider_name: Google AI Ultra
provider_auth: oauth
provider_source: Hermes Agent Google sign-in for the monthly Google AI Ultra allowance shared by coding agents.
plugin_scope: Fixed-origin bearer GET for the remaining monthly allowance, its reset, and per-model usage shares on both engines.
read_when:
  - Debugging the Google AI Ultra allowance shown for Hermes Agent, OpenCode, Pi, or other eligible coding agents
  - Explaining why CodexBar asks to run `hermes auth refresh google-ai-ultra` instead of renewing the token
  - Explaining how this allowance differs from Gemini, Antigravity, and Google Developer Program quotas
---

# Google AI Ultra Provider

Google AI Ultra subscribers can [use their plan in other
apps](https://aistudio.google.com/docs/google-ai-plan-in-other-apps): eligible coding agents such as Hermes Agent,
OpenCode, OpenClaw, Pi, and Amp sign in with Google and draw on a separate monthly allowance. Google describes it as
one pool shared by every eligible app and model, with no effect on the limits of the Gemini app, Google AI Studio, or
Antigravity. This provider shows that pool.

It is a different quota from the ones the other Google providers read:

| Provider | Quota |
| --- | --- |
| Google AI Ultra (this page) | Monthly allowance for coding agents signed in with a Google AI plan |
| [Gemini](gemini.md) | Gemini CLI and Gemini app limits |
| [Antigravity](antigravity.md) | Antigravity model quota |
| [Google Developer Program](googledeveloper.md) | Monthly Google Cloud credits |

## Authentication

Google issues tokens for this allowance only to approved apps, so CodexBar runs no sign-in of its own and stores no
Google secrets. It reads the sign-in of Hermes Agent and never starts Hermes:

1. Sign in once with Hermes Agent: `hermes auth add google-ai-ultra`.
2. Hermes writes the short-lived access token to `~/.hermes/credentials/google_accounts.json`. Its refresh token and
   signing key live in the system credential vault or, where Hermes uses file storage, in the same file.
3. CodexBar reads only the active account's access token from that file on every refresh.

The provider menu and Settings → Providers → Google AI Ultra offer **Sign in with Hermes Agent**, which opens
`hermes auth add google-ai-ultra` in your terminal.

Overrides:

- `HERMES_HOME`: Hermes home when it runs from a custom root or profile. It is exclusive: when set, `~/.hermes` is
  never consulted. A named profile (`<root>/profiles/<name>`) without its own Google account uses the root profile's
  sign-in, as Hermes does.
- `GOOGLE_AI_ULTRA_ACCESS_TOKEN`: use this access token instead of the Hermes file. When Google rejects it, export a
  fresh one or unset it; renewing the Hermes sign-in does not change an override.

Hermes does not keep credentials inside a Git repository or inside the project folder it was started from. For such
a home it writes the account file to `~/.config/hermes/credentials/<hash>/google_accounts.json`, where the hash is
the first 16 hex digits of the SHA-256 of the resolved home path. CodexBar reads a home inside a repository only from
there, and uses that location as the fallback for any other home.

The allowance belongs to the Google account, not to a machine. A sign-in on the Mac running CodexBar shows the same
pool that agents on other machines draw from.

### Why CodexBar never renews the token

Google access tokens last about an hour, and only Hermes Agent can renew them. CodexBar stays out of that, as the
[Nous](nous.md) provider does:

- The refresh token is bound to a signing key and may be replaced on each use, so a second client using it could end
  the Hermes sign-in. CodexBar never reads it or the key.
- Running Hermes' renewal command in the background is not harmless either. Hermes may write the renewed secrets to
  the system credential vault, which can raise a system prompt nobody asked for, and a forced renewal also clears
  Hermes' own cooldown for an account that ran into its limit.
- With several Google accounts, the command needs to be told which one to renew. That choice belongs to Hermes.

So when the stored token has expired, the provider makes no request and shows what to do:

- Hermes renews the token by itself the next time it uses a Google model, and the card follows on its next refresh.
  While Hermes is in use, the card therefore stays current.
- To renew it right away, run `hermes auth refresh google-ai-ultra`. With several Google accounts, add the account
  as `hermes auth list google-ai-ultra` shows it.

Google ends the whole sign-in after at most seven days; `hermes auth add google-ai-ultra` is then needed again.
Settings shows the date.

## Data Source

Each refresh makes one read-only request, the same one Hermes Agent uses for its `/usage` block:

```text
GET https://generativelanguage.googleapis.com/v1alpha:getUsagePerUserQuota
Authorization: Bearer <access token>
```

```json
{
  "remainingPercentage": 62.4,
  "resetTime": "2027-01-01T08:00:00Z",
  "modelUsages": [{ "modelId": "gemini-3.1-pro", "usedPercentage": 87.5 }]
}
```

- **Monthly allowance** is `100 − remainingPercentage`, with `resetTime` as the reset and the month before it as the
  window. Google reports percentages only; CodexBar does not convert them to tokens, requests, or money.
- **Share of usage by model** lists `modelUsages` entries above zero. Each value is that model's share of what has been
  used so far, not a per-model limit.

The access token is sent only to `generativelanguage.googleapis.com`. HTTP 401 names the recovery that fits the
token's source (the Hermes refresh command, or replacing the override), 403 points at the plan, and a response
without a numeric `remainingPercentage` fails instead of showing zero.

## CLI

```bash
codexbar usage --provider googleaiultra
```

`google-ai-ultra` and `ai-ultra` are accepted as aliases.

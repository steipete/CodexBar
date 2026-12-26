---
summary: "Personal Fireworks Nexus trial, monthly and five-hour limits."
provider_id: fireworks_nexus
provider_name: Fireworks Nexus
provider_source: Personal Nexus API key for five-hour sessions and trial or monthly limits.
plugin_scope: Fixed-origin bearer requests for a personal Nexus plan and its single seat on both engines.
read_when:
  - Configuring Fireworks Nexus alongside Fireworks platform spend
  - Debugging personal Nexus quota windows
---

# Fireworks Nexus

Enable **Fireworks Nexus** in Settings → Providers and paste a key from [Nexus](https://nexus.fireworks.ai/home).
For the CLI, set `FIREWORKS_NEXUS_API_KEY` or pipe the key into
`codexbar config set-api-key --provider fireworks_nexus --stdin`. Run `codexbar usage --provider fireworks_nexus`.

You can enable [Fireworks](fireworks.md) alongside Nexus. Each has its own API key, refresh state and menu entry.
Nexus never reads the platform API key or its saved account slug.

In **Icon & Percent**, choose **Plan** to follow the trial or monthly allowance even when the five-hour
session ends. The usage card labels that allowance **Trial** or **Monthly**.

The built-in ID uses an underscore, which local plugin IDs cannot contain. Existing local plugins named
`fireworksnexus`, `fireworks-nexus` or `nexus` keep their own configuration and approvals. There is no
short CLI alias or automatic transfer of local plugin secrets. The Burn Down picker excludes Nexus because
the longer window moves between slots as sessions open and close.

## Personal plans

The provider uses read-only requests to `https://api.fireworks.ai/v1/accounts`. It requires a single coding-only
account, a current personal plan in `nexusPlans`, and one unambiguous user. It reads the seat's
`users/{user}/nexusPlanUsage` resource. Team and Enterprise billing are outside this provider's scope.

The current level identifies Pro, Max or Ultra. A future `passEndTime` marks a trial.
The five-hour session appears while a rolling window is open. The longer window uses the service's actual
start and end times, including shorter trial periods. A canceling plan shows an expiry instead of a renewal.
The returned percentages measure plan usage and give no dollar balance.

See [Nexus plans](https://docs.fireworks.ai/nexus/plans) and
[Fireworks API schemas](https://docs.fireworks.ai/gateway.openapi.yaml) for the usage window fields.

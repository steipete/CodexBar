---
summary: "Fireworks Nexus Pass session and monthly usage."
provider_id: fireworks_nexus
provider_name: Fireworks Nexus
provider_source: Nexus API key for the current 5-hour session and monthly Pass usage.
plugin_scope: Fixed-origin bearer reads of Fireworks account/user resolution, nexusPlanUsage, and optional nexusPlans.
read_when:
  - Configuring Fireworks Nexus usage
  - Debugging Fireworks Nexus plan usage responses
---

# Fireworks Nexus

[Fireworks Nexus](https://nexus.fireworks.ai) is Fireworks AI's coding-agent product. Its accounts, plans, and API
keys are separate from the Fireworks platform (app.fireworks.ai); a platform key does not carry a Nexus plan, and a
Nexus key does not work for platform features such as deployments or fine-tuning.

Enable **Fireworks Nexus** in Settings → Providers and save a Nexus API key created at
[nexus.fireworks.ai/settings/api-keys](https://nexus.fireworks.ai/settings/api-keys), or set
`FIREWORKS_NEXUS_API_KEY` (alias: `NEXUS_API_KEY`) for the CLI. The provider is disabled by default and uses the
shared API-key settings field. Its underscore ID is reserved for the bundled provider, so local plugin IDs and their
saved configuration are not claimed on upgrade. CodexBar does not read the Nexus CLI's Keychain item or run the Nexus
CLI.

## Requests and windows

The bundled plugin sends read-only bearer requests to `https://api.fireworks.ai` only:

1. `GET https://api.fireworks.ai/verifyApiKey` resolves the key's account ID and developer email from
   `x-fireworks-account-id` and `x-fireworks-developer-email`.
2. `GET https://api.fireworks.ai/v1/accounts/{account}/users?filter=email="…"&pageSize=2` resolves the single user
   resource for that key.
3. `GET https://api.fireworks.ai/v1/accounts/{account}/users/{user}/nexusPlanUsage` returns the plan usage:
   - `monthly` is the monthly Pass window (**Monthly**), with `usedPercent`, `startTime`, and `endTime`.
   - `rollingWindow` is the 5-hour session window (**Session**). It is explicitly `null` until a session is live and is
     omitted from the snapshot rather than shown as a measured 0%; an omitted `rollingWindow` field is treated as a
     partial malformed response.
   - `overageStatus` supplies the optional **Extra usage** section when it is active or disabled.
4. `GET https://api.fireworks.ai/v1/accounts/{account}/nexusPlans?pageSize=10` is an optional request that supplies the
   in-force plan tier and level (**Plan**). Only an `ACTIVE` or `CANCELING` plan is shown; ended or unrecognized plans
   are omitted. Its failure leaves the usage windows visible without a plan row.

Window lengths come from each window's `startTime` and `endTime`. When the in-force plan reports a future
`passEndTime`, the longer allowance is labeled **Trial** and its `passEndTime` is reported as the subscription expiry
instead of a monthly renewal; a paid `currentPeriodEndTime` reports renewal (or expiry for a `CANCELING` plan). If the
optional plan metadata is unavailable or malformed, the measured usage windows still render with the default
**Monthly** label. The macOS menu-bar selector uses the stable label **Plan** for this allowance while the usage
card keeps **Trial** or **Monthly**. The API reports percentages only; the snapshot declares `percentOnly` confidence
and does not invent dollar allowances. The account ID, user ID, and email stay in memory for URL construction and are never
displayed, logged, or included in errors. Server response bodies are not echoed in error messages.

Without a saved or environment key, the CLI reports `Set a Nexus API key in Settings or FIREWORKS_NEXUS_API_KEY.`
instead of a generic unavailable-source message.

HTTP 401 is an expired or rejected key, 403/404 on plan usage explains that the key has no active Nexus plan and links
to the plan page, 429 is a rate limit, and 5xx responses are provider failures. Malformed, partial, negative, or non-finite percentages and invalid window
timestamps fail closed.

## Operator and provenance

Fireworks Nexus and `api.fireworks.ai` are operated by **Fireworks AI, Inc.** (United States), as identified in the
[Fireworks AI site footer](https://fireworks.ai/) and the official [Nexus plans documentation](https://docs.fireworks.ai/nexus/plans).
This is a first-party Fireworks product, not a hosted relay or upstream aggregator.

The endpoint shapes come from the official Nexus documentation and the Nexus CLI's own gateway reads. The plugin is
fixture-tested on QuickJS and JavaScriptCore and verified live on 2026-12-30 against a Nexus Pro account: the CLI
reported the current session and monthly Pass percentages, reset times, plan tier, and extra usage status.

## Key files

- `Sources/CodexBarCore/Providers/FireworksNexus/FireworksNexusProviderDescriptor.swift` (descriptor and settings)
- `Sources/CodexBarCore/Resources/Plugins/fireworks_nexus.ts` (HTTP requests and parsing)
- `Sources/CodexBar/Resources/ProviderIcon-fireworks_nexus.svg` (monochrome provider mark)

---
summary: "Moonshot / Kimi Open Platform data sources, regional key routing, and balance endpoint."
read_when:
  - Adding or tweaking Moonshot balance parsing
  - Updating Moonshot / Kimi API key handling
  - Documenting Moonshot / Kimi API provider behavior
---

# Moonshot / Kimi Open Platform provider

Moonshot / Kimi Open Platform is API-only. Balance is reported by `GET /v1/users/me/balance`,
so CodexBar only needs a valid API key to show the current account balance.

The bundled TypeScript plugin is authoritative on QuickJS and JavaScriptCore. Swift resolves the region and its bound
credential before passing the selected API origin to the plugin. Identity-only snapshots and `ctx.format.currency`
preserve native USD/CNY balance and deficit text, including decimal half-even rounding and negative zero.

## Rationale

Kimi API docs use the Moonshot API surface for current Kimi models: examples read
`MOONSHOT_API_KEY` and call `https://api.moonshot.ai/v1`, including the Kimi K2.6
quickstart. This provider is therefore named after the account and billing surface,
not a specific Kimi model version.

CodexBar uses the official Moonshot account and billing surface rather than unofficial
third-party Kimi relays.

## Data sources

1. **API key** stored in `~/.codexbar/config.json` or supplied via `MOONSHOT_API_KEY` / `MOONSHOT_KEY`.
   CodexBar binds saved keys to the selected regional host. Switching regions does not send the saved key to
   the other host; switch back or replace it with a key issued for the newly selected region.
2. **Region**
   - International: `https://api.moonshot.ai/v1/users/me/balance`
   - China mainland: `https://api.moonshot.cn/v1/users/me/balance`
   - Configure with Settings → Providers → Moonshot → API region or `MOONSHOT_REGION`.
   - The dashboard, availability and `diagnose` follow the same region as balance requests.
   - Without a region selection, a saved key uses International. Clearing it restores environment
     selection. An explicit region choice survives clearing the key.
   - Environment keys default to International. Set `MOONSHOT_REGION=china` alongside a China-issued key.
3. **Balance endpoint**
   - Request headers: `Authorization: Bearer <api key>`, `Accept: application/json`
   - An unsuccessful response reports the API code and scode even when balance data is missing or null.
   - A successful response contains `available_balance`, `voucher_balance`, and `cash_balance`.

## Usage details

- The menu card shows the available balance.
- Balances and deficits use the selected API region's currency: USD for International and CNY for China mainland. Amounts are displayed as returned by the API, without currency conversion.
- If `cash_balance` is negative, the card also surfaces the deficit.
- There is no session or weekly window — Moonshot / Kimi API does not expose per-window quota via API.
- Settings config takes precedence over environment variables when both are present.

## Key files

- `Sources/CodexBarCore/Providers/Moonshot/MoonshotProviderDescriptor.swift` (descriptor + fetch strategy)
- `Sources/CodexBarCore/Resources/Plugins/moonshot.ts` (HTTP request, JSON validation, and balance projection; generated `moonshot.js` ships)
- `Sources/CodexBarCore/Providers/Moonshot/MoonshotSettingsReader.swift` (env var resolution)
- `Sources/CodexBar/Providers/Moonshot/MoonshotProviderImplementation.swift` (settings field + activation logic)
- `Sources/CodexBar/Providers/Moonshot/MoonshotSettingsStore.swift` (SettingsStore extension)

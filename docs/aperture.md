---
summary: "Tailscale Aperture quota buckets and estimated personal spend."
provider_id: aperture
provider_name: Tailscale Aperture
provider_source: Tailscale identity and a configured HTTPS URL for personal quotas and estimated spend.
plugin_scope: Read-only ConnectRPC calls to the configured HTTPS endpoint, with no API key or browser access.
read_when:
  - Configuring Tailscale Aperture usage
  - Debugging Aperture quota or spend data
---

# Tailscale Aperture

[Tailscale Aperture](https://tailscale.com/aperture) is an AI gateway. CodexBar shows your personal quota and estimated
spend, not the total for your team or tailnet.

1. Connect to the tailnet that can access your Aperture gateway.
2. In **Settings → Providers**, enable **Tailscale Aperture**. It is off by default.
3. Set **Aperture HTTPS URL** to your gateway URL. Do not add credentials, a query, or a fragment.
   CodexBar uses your Tailscale connection for access. It does not ask for an API key.

For the CLI:

```sh
APERTURE_BASE_URL=https://aperture.example.com codexbar usage --provider aperture
```

The plugin sends three read-only ConnectRPC requests to the configured endpoint. Each uses `POST` with JSON:

- `aperture.chat.v1.ChatService/GetMe` identifies the current user.
- `aperture.chat.v1.ChatService/GetPersonalUsage` reads the user's daily and per-model estimates. The request
  specifies the local time zone so daily totals follow local midnight.
- `aperture.chat.v1.ChatService/GetMyQuotas` reads the user's quota buckets.

The **Quota** bar shows the bucket with the highest reported utilization. The details show the other quota buckets,
estimated personal spend, per-provider estimates where model attribution is known, and recent daily spend. Missing daily
history is not counted as zero. These are usage estimates, not invoice totals.

**Usage Dashboard** opens the configured gateway URL. The bundled plugin does not send prompts, generate completions,
read browser cookies, or use the CodexBar token-cost store.

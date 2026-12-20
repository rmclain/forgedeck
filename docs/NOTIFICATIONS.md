# Apprise Push Notifications

ForgeDeck can push notifications to a stateful **Apprise API** server ([appriseit.com](https://appriseit.com)) whenever plans finish, an overnight queue completes, or an agent is blocked and waiting on you. Because Apprise acts as a notification router, you keep destination credentials (ntfy, Pushover, Discord, Slack, Telegram, email, and 130+ other services) centralized on your Apprise server and route messages with Apprise tags.

## Setup

Open **Settings › Notifications** (`⌘,`):

1. Turn on **Send push notifications through Apprise**.
2. Enter your **Apprise API URL** — the base URL of your Apprise API server (without `/cfg/...` or `/notify/...`), for example:
   - `https://apprise.your-tailnet.ts.net` (Tailscale HTTPS or any HTTPS host)
   - `http://localhost:8000` (plain HTTP is allowed only on loopback hosts per ForgeDeck's `URLPolicy`)
3. Enter your **Config key** and press **Save**. This is the stateful configuration ID `<KEY>` from your Apprise UI URL (`https://<apprise-host>/cfg/<KEY>`, commonly `apprise`). ForgeDeck sends `POST {baseURL}/notify/{configKey}`.
4. If your Apprise server requires authentication, choose **Bearer token** or **HTTP Basic (user:password)**, enter the secret, and press **Save**.
5. Set **Default tags** (for example `forgedeck`) so Apprise matches your tagged URLs, then press **Send Test**.

## Events

Each event can be toggled independently in **Settings › Notifications → Events**:

| Event | Event tag | Apprise `type` | When it fires |
| --- | --- | --- | --- |
| **Plan finished** | `plan-finished` | `success` | All chosen steps of a plan finish and pass any enabled verification and automatic review gates (or removing the last open step finishes an executing plan). |
| **Manually clicking Mark Done** | `plan-finished` | `success` | Optional sub-toggle (off by default) to also notify when you manually mark a plan Done. |
| **Overnight queue finished** | `queue-finished` | `success` | The last plan in the active overnight queue finishes and the queue empties. Includes the list of completed plans. |
| **Agent blocked or waiting on you** | `agent-waiting` | `warning` | An agent genuinely needs human input: unanswered questions/blockers after ForgeMaster and autonomous helpers cannot resolve them, human-only safety boundaries, usage limits set to ask, repeated check failures, or a task process exiting without a checkpoint. |

## Routing with Apprise Tags

ForgeDeck constructs the JSON `tag` field by combining active tag sources (comma-separated = **OR** in Apprise; spaces inside a single tag clause stay as **AND**):

1. **Default tags** from **Settings › Notifications** (e.g. `forgedeck`).
2. **Per-product Apprise tags** from a product's **Settings** tab → **Notifications → Apprise tags** (e.g. `client-ops, urgent`).
3. **Product slug** (when **Include product slug and per-product tags** is enabled), such as `my-app`.
4. **Event tag** (when **Include event tag** is enabled): `plan-finished`, `queue-finished`, `agent-waiting`, or `test`.

If all tag sources are empty and both automatic tag toggles are off, ForgeDeck omits `tag` so Apprise delivers to untagged/default URLs under that config key.

You can mute notifications for any individual product from that product's **Settings** tab → **Notifications → Mute Apprise notifications**.

### Example Apprise server configuration

```text
# Catch-all for every ForgeDeck event via self-hosted ntfy over HTTPS with a tk_ access token:
forgedeck=ntfys://:tk_your_token@ntfy.your-tailnet.ts.net/forgedeck_notifications

# Route high-attention agent waits to Pushover:
agent-waiting=pover://user_key@app_token

# Route a specific client product to a Slack channel:
client-portal=slack://TokenA/TokenB/TokenC/#client-updates
```

In ForgeDeck, check **Example tag** under **Settings › Notifications → Routing Tags** (and **Plan tag** on each product's **Settings** tab) to see the exact `tag` string that will be sent.

## Security and Privacy

- **Keychain-only secrets:** The Apprise config key (`apprise-config-key`) and optional `Authorization` secret (`apprise-auth-secret`) are stored only in the macOS Keychain (`com.forgedeck.vault`). They are never written to `portfolio.json`, `cache.json`, `audit.jsonl`, or configuration exports (exports record credential placeholders instead).
- **URL validation:** Every Apprise API URL is checked by `URLPolicy.validate` (HTTPS required everywhere except loopback; embedded `user:pass@` URL credentials are rejected; cross-host redirects and HTTPS-to-HTTP downgrades are blocked).
- **Payload redaction:** Titles, step summaries, reasons, and server error details are scrubbed through `Redactor` before sending or logging.
- **No demo or automated noise:** Demo products (`isDemo`) and automated snapshot/test runs never send live notifications.
- **Audit trail:** Deliveries and failures are recorded in `audit.jsonl` as `notify.apprise` / `notify.apprise.test` with event name, routing tag, and outcome (never secret values). Failed deliveries also appear in the Overseer log.

## Troubleshooting

- **HTTP `424` ("One or more notifications could not be sent"):** ForgeDeck reached Apprise API and matched your config key, but Apprise could not deliver downstream. Check your Apprise container logs:
  - **Tag mismatch:** If Apprise logs `(Tags: test)` when your config line is tagged `forgedeck=`, enter `forgedeck` in **Default tags** (the gray text shown initially is only a placeholder).
  - **ntfy URL syntax:** Use `ntfys://` (not `ntfy://`) for HTTPS/Tailscale hosts, and prefix `tk_` access tokens with a colon (`ntfys://:tk_...@host/topic`) or pass `?token=tk_...`.
- **`HTTPS is required for every host except localhost`:** Use your HTTPS or Tailscale Serve URL (`https://...ts.net`) or `http://localhost:<port>`.

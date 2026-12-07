# Remote access to llama.cpp on the GX10

## Intent

Friends who are off site use the llama.cpp server on the Asus Ascent GX10
(today `10.22.7.1:8080`, moving to `10.22.4.1`; not managed by Kubernetes) from any OpenAI-compatible
client, with nothing to install.

## Goals, non-goals, anti-goals

- Goal: `https://llm.shimmerlabs.xyz/v1` reaches llama-server; each friend has a
  personal API key that can be revoked alone.
- Non-goal: moving llama.cpp into Kubernetes, a web login, usage quotas,
  rate limits.
- Anti-goal: an open WAN port, or any path that gives a friend reach into
  the LAN.

## Constraints found

- `llama-server` already answers on port 8080 and already rejects requests
  without a key (`401 Invalid API Key`). `/health` is open by design.
- The LAN is flat, so cloudflared pods reach `10.22.7.1` directly.
- The `preview` tunnel (`charts/preview-tunnel`) is locally managed: its
  ingress rules live in git, and it serves any hostname whose CNAME points
  at it.
- `shimmerlabs.xyz` has no wildcard record (on purpose, see LEARNINGS.md),
  so `llm` needs its own CNAME. Universal SSL covers the one-level name.
  The Access app on `*.glyphix.ai` does not apply to this hostname.
- `charts/cilium/templates/lb-ip-pool.yaml` offers `10.22.7.1` as a
  LoadBalancer address. The GX10 holds that address through a dnsmasq
  static host on OPNsense (`ai`, MAC `50:bb:b5:a1:ea:34`). No Service uses
  a `10.22.7.x` address today.

## Approaches

1. **Cloudflare tunnel + API keys (chosen).** No client install, no WAN
   port, home IP hidden. Prompts are decrypted at Cloudflare; a response
   that sends no bytes for about 100 s is cut, so long generations must
   stream.
2. WireGuard on OPNsense. Nothing public and no third party, but every
   friend installs a VPN and one wrong firewall rule exposes the flat LAN.
3. OPNsense port forward. Rejected: plain HTTP llama-server on the raw
   internet.

Alan chose 1.

## Design

1. **Tunnel rule** (`charts/preview-tunnel/values.yaml`): add
   `llm.shimmerlabs.xyz -> http://10.22.4.1:8080` before the wildcard
   rule. cloudflared takes the first match. Claude's call:
   reuse the `preview` tunnel instead of a new tunnel on the GX10; the cost
   is that llama access stops when the cluster is down.
2. **Move the GX10 off the pool** (OPNsense dnsmasq host `ai`): change the
   reserved address from `10.22.7.1` to `10.22.4.1` (Claude's call: an
   unused /24, in line with `10.22.1.x` Proxmox and `10.22.2.x` servers),
   then renew the lease on the GX10. The pool file does not change.
3. **DNS record** (Cloudflare dashboard, manual, Alan): proxied CNAME
   `llm` in `shimmerlabs.xyz` to
   `ff3551dd-95a0-48ac-a2c1-3ea48a7519de.cfargotunnel.com`. Do not use
   `cloudflared tunnel route dns`: the local cert is scoped to another
   zone. Once this record exists the API key is the only lock on the
   public URL.
4. **Keys** (GX10, manual, Alan): start llama-server with
   `--api-key-file`, one key per line, one line per friend. Removing a line
   and restarting revokes that friend. Verify the flag on the installed
   build first.

## Client: Codex

Friends use Codex as the harness. Codex speaks only the Responses API
(`wire_api = "chat"` was removed); llama-server serves `/v1/responses` by
converting to chat completions. The tunnel passes it unchanged. Each friend
adds a `[model_providers.<id>]` entry with `base_url`, `env_key` and
`wire_api = "responses"`. Verify the installed llama.cpp build has
`/v1/responses` and `--sse-ping-interval` (keeps the stream alive under
Cloudflare's 100 s limit while a long prompt is processed).

## Left to the builder

- Whether to rename the chart, now that it carries more than previews.
  Default: no, add a comment.
- Check: `curl https://llm.shimmerlabs.xyz/v1/models` gives 401 without a key
  and 200 with one; a streamed completion longer than 100 s finishes.

# Hermes Agent Deployment — Design

## Purpose

Deploy [NousResearch/hermes-agent](https://github.com/NousResearch/hermes-agent) — a self-hosted AI agent with persistent memory, skills, and chat-platform gateways — into the k3s home lab, backed by DeepSeek's OpenAI-compatible API as its LLM. Reachable via Slack and WhatsApp, plus a web dashboard and its own OpenAI-compatible API endpoint on the LAN.

A Claude.ai Pro/Max subscription cannot serve as a backend credential here — subscription auth only works through Anthropic's own clients (claude.ai, Claude apps, Claude Code CLI/Agent SDK), not as a passthrough API key for third-party agent frameworks. DeepSeek requires its own API key, unrelated to any Claude subscription.

## Image provenance (critical)

`NousResearch/hermes-agent`'s own README documents only an install-script or build-from-source workflow, with no mention of a prebuilt registry image. A public Docker Hub image at `docker.io/nousresearch/hermes-agent` does exist and is in fact referenced by the official docs at `hermes-agent.nousresearch.com/docs/user-guide/docker` (same domain as the trusted install script), and the `nousresearch` Docker Hub org also hosts other genuine Nous Research projects (`psyche-client`, `psyche-website-backend`, `psyche-gateway-node`) — so the org itself is very likely legitimate, not a squatted namespace.

However, the `hermes-agent` repo specifically within that org is attributed to Hub user `definitelynotcthulhu` and has `is_automated: false` — it's manually `docker push`ed, not built by Docker Hub from the public GitHub source. There's no reproducible, CI-verified link between the image's contents and any specific audited commit; anyone relying on it is trusting that one account's local build process, not the published source.

**We still don't use it — not because it's believed malicious, but because our own build gives strictly better provenance for no extra cost.** We build our own image from the official source repo at a pinned commit SHA.

## Repos involved

- **`~/own/github/docker-images`** (separate repo, currently just a README) — gains a `hermes-agent/` subdirectory with a Dockerfile-build GitHub Actions workflow. It checks out `NousResearch/hermes-agent` at a pinned commit SHA (not `main`), builds the repo's own `Dockerfile` **as-is, unmodified**, and pushes to `ghcr.io/hazim1093/hermes-agent:<sha>` (private). No wrapper layer — tooling is added at deploy time instead (see below).
- **`home-lab`** (this repo) — gains `kubernetes/apps/hermes/`, a raw-manifest app (Pattern A), which only references the resulting image tag. It does not build anything.

## Tooling & runtime dependencies

Hermes's default execution mode (`terminal.backend: local`) runs skill/tool-call subprocesses directly in the `gateway` container, with `HOME` set to `/opt/data/home/` — a path that is already inside the PVC mounted at `/opt/data`. This has two consequences:

- **User-space installs persist automatically, no extra volume needed.** Anything a skill installs respecting `$HOME` (pip `--user`, pipx, npm with a user prefix, etc.) lands under `/opt/data/home/` and survives pod restarts/redeploys via the existing PVC.
- **System-level installs (`apt-get` etc. into `/usr`, `/usr/local`) reset on every restart** unless placed somewhere persistent. Rather than baking them into the image, they're installed once by an **init container** into `/opt/data/tools/` — inside the same existing PVC — so the install cost is paid once, not on every rollout, and the image itself stays a faithful, unmodified build of upstream.

**Known tools**: `git`, `curl`, `jq`, `kubectl`. An `install-tools` init container (same image as the main containers, so its Debian/apt userland matches exactly — avoids glibc/library-version mismatches) runs before `gateway`/`dashboard` start:
1. Checks for a marker file `/opt/data/tools/.installed`; if present, exits immediately (no-op on every restart after the first).
2. Otherwise: `apt-get install git curl jq ca-certificates`, downloads a static `kubectl` binary, copies each binary plus its `ldd`-resolved shared-library dependencies into `/opt/data/tools/{bin,lib}`, `chown -R`s the result to the runtime UID (10000, since the main containers run non-root), then writes the marker file.

The main containers' startup command is wrapped in a shell (`sh -c 'export PATH=/opt/data/tools/bin:$PATH LD_LIBRARY_PATH=/opt/data/tools/lib:$LD_LIBRARY_PATH; exec gateway run'`, similarly for `dashboard`) so the installed tools are on `PATH` without needing to know or override the image's baked-in `PATH` value directly. Anything else a skill turns out to need gets added by extending the init container's install list — no image rebuild required.

## Architecture

One `hermes` namespace under `kubernetes/apps/hermes/`:

- **One Deployment, two containers, sharing one PVC:**
  - `gateway` — runs `["gateway", "run"]`; hosts the OpenAI-compatible API server and the Slack/WhatsApp platform connectors. Calls out to DeepSeek's API.
  - `dashboard` — runs `["dashboard", "--host", "0.0.0.0", "--no-open"]`; serves the web UI.
  - Both containers mount the same PVC at `/opt/data` (config, memory, skills, sessions, WhatsApp Baileys pairing state). Colocating them in one pod avoids ReadWriteOnce multi-node mount conflicts and matches how upstream's own `docker-compose.yml` colocates them via a shared volume on one host.
- **PVC**: `local-path` storage class (matches repo convention), `ReadWriteOnce`. Holds all Hermes state so memory/skills/sessions/WhatsApp pairing survive restarts and redeploys.
- **Two Services**: `hermes-gateway` (API port) and `hermes-dashboard` (dashboard port). Exact default ports get confirmed from the built image at implementation time rather than assumed here.
- **imagePullSecrets**: private GHCR pull secret, same pattern as `screener/pull-secret.yaml`.

## Data flow

Slack/WhatsApp message → `gateway` container → DeepSeek OpenAI-compatible API (`OPENAI_BASE_URL=https://api.deepseek.com/v1`, `OPENAI_API_KEY`) → response relayed back to the chat platform. Dashboard container independently reads/writes the same `/opt/data` state for the web UI.

## Secrets (`kubernetes/apps/hermes/secret.yaml`, SOPS-encrypted)

- `OPENAI_API_KEY` / `OPENAI_BASE_URL` — DeepSeek key and endpoint
- `API_SERVER_KEY` — auth token for Hermes's own OpenAI-compatible gateway (required once exposed beyond localhost)
- `SLACK_BOT_TOKEN` (+ any other Slack app credentials required) and `SLACK_ALLOWED_USERS`
- `WHATSAPP_ALLOWED_USERS`
- Dashboard BasicAuth credentials (see Exposure below)

## Exposure & auth

- **Dashboard**: `HTTPRoute` at `hermes.${LOCAL_DOMAIN}` (Flux-substituted, same convention as `screener.${LOCAL_DOMAIN}`), fronted by a Traefik `Middleware` doing BasicAuth — the dashboard stores API keys, and upstream explicitly warns against exposing it on a LAN without auth.
- **Gateway API**: `HTTPRoute` at `hermes-api.${LOCAL_DOMAIN}`, protected by `API_SERVER_KEY` (already mandatory to enable the API server at all).
- Both routes use `internal-wildcard-cert` via the shared Traefik Gateway, same as every other component.

## WhatsApp pairing (one-time manual step, not GitOps-able)

The WhatsApp Baileys bridge requires an interactive QR-code scan on first link. After the Deployment is running, run `kubectl exec -it deploy/hermes -c gateway -- <pairing command>` once and scan the QR from a phone. The resulting session is written to the PVC, so it persists across future rollouts — this step is not repeated unless the PVC is wiped.

## Verification plan

1. `flux get kustomizations` shows `hermes` reconciled, pod `Running`.
2. One-time `kubectl exec` for WhatsApp QR pairing.
3. Send a test message via Slack and via WhatsApp; confirm a DeepSeek-backed response comes back through each.
4. Hit `https://hermes.${LOCAL_DOMAIN}` — confirm BasicAuth prompt, then dashboard loads.
5. Hit `https://hermes-api.${LOCAL_DOMAIN}` with `API_SERVER_KEY` — confirm an OpenAI-compatible completion succeeds.

## Out of scope

- Microsoft Teams / Google Chat gateways (documented in upstream but not requested here).
- Multi-node HA for the Deployment (single-node k3s home lab; PVC is RWO by design).

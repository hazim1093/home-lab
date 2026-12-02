# Hermes Workspace Deployment — Design

## Purpose

Deploy [outsourc-e/hermes-workspace](https://github.com/outsourc-e/hermes-workspace) as a mobile+web PWA client for the existing `hermes-agent` deployment, attached to the already-running `hermes-gateway` and `hermes-dashboard` services rather than running a second agent instance.

## Why not hermes-webui (already deployed)

`hermes-webui` runs `hermes-agent` in-process — it imports the agent's Python code directly and executes chat turns itself, which is why it needed the `agent-src` volume mount and its own copy of `hermes-secrets` (provider API keys) wired in separately from the `hermes` deployment. `hermes-workspace` is a thin Node.js frontend against `hermes-gateway`'s OpenAI-compatible `/v1/chat/completions` API and `hermes-dashboard`'s config/sessions/skills APIs over plain HTTP — no agent source, no duplicate provider credentials, no in-process execution. This avoids every failure mode hit while wiring up `hermes-webui`. Both deployments coexist; this is additive, not a replacement.

## Image provenance

Checked (2026-08-16): `outsourc-e/hermes-workspace` — 6.4k stars, 10+ real contributors, MIT license, real CI (`ci.yml`, `docker-publish.yml`, `security.yml`), pushed within the last week. No red flags matching the patterns found elsewhere in this ecosystem (unverified single-account namespace, inflated pull counts with zero upstream acknowledgment). No known defect requiring a custom build, unlike `hermes-agent` (unverifiable Docker Hub image) or `hermes-webui` (missing `-e` install flag). Use the published `ghcr.io/outsourc-e/hermes-workspace` image directly rather than building our own — building from source here would be duplicated effort with no corresponding risk it mitigates.

Pin by digest, not `:latest` (repo convention — see `hermes-agent`/`hermes-webui` kustomize `images:` overrides): `ghcr.io/outsourc-e/hermes-workspace@sha256:bf0fd5e65c4ec45b7f772630946b60b1b4424b586eeba08ba3afa54da43990fa` (digest of `:latest` as of 2026-08-16, source commit `15fa9cd706` / release `v2.3.0`).

## Connection to existing services

- `HERMES_API_URL=http://hermes-gateway.hermes.svc.cluster.local:8642`
- `HERMES_DASHBOARD_URL=http://hermes-dashboard.hermes.svc.cluster.local:9119`
- `HERMES_API_TOKEN` = same value as `hermes-secrets/API_SERVER_KEY` (the gateway's existing auth key — same secret `hermes-webui` already reads via `HERMES_WEBUI_GATEWAY_API_KEY`)

No provider API keys (`DEEPSEEK_API_KEY` etc.) needed in this deployment — `hermes-gateway` already has them via its existing `envFrom: hermes-secrets`.

## Auth & network

- `HOST=0.0.0.0` (required for Traefik to reach it) + `HERMES_PASSWORD` (required whenever `HOST` isn't loopback — the app refuses to start on `0.0.0.0` without one). New secret, same pattern as `hermes-webui-auth`.
- `COOKIE_SECURE` left unset (defaults on in production) — TLS is terminated at Traefik with a real cert, so Secure cookies work correctly, unlike the plain-HTTP LAN case the upstream docs warn about.
- `TRUST_PROXY=1` — sits behind Traefik, needs real client IPs for its rate-limiting/local-request classification.

## HermesWorld — disable it

`.env.example` reveals a "HermesWorld" multiplayer feature, **enabled by default**, that opens an outbound WebSocket to a third-party-hosted Cloudflare Worker (`wss://hermes-playground-ws.myaurora-agi.workers.dev`) not controlled by us or by Nous Research. Unrelated to core chat functionality. Set `VITE_HERMESWORLD_ENABLED=0` to disable — no reason for a self-hosted home-lab deployment to phone out to an unrelated third party by default.

## Deployment pattern

Pattern A (`kubernetes/apps/hermes/`, raw manifests) — same directory as the existing `hermes` and `hermes-webui` components, consistent with how this app dir already groups multiple Deployments under one `kustomization.yaml`. No new Flux Kustomization needed.

Namespace: `hermes` (existing). Hostname: `hermes-workspace.${LOCAL_DOMAIN}`, port 3000, HTTPS via `traefik-gateway`/`websecure`, same as `hermes-webui`.

Health check: no dedicated `/health` endpoint exists (the image's own `HEALTHCHECK` just curls `/`). Gatus condition should accept both `200` and `302` (redirect to login when `HERMES_PASSWORD` is set and the request is unauthenticated).

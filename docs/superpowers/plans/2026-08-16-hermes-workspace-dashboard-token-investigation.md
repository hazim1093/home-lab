# Investigation: Real token-based dashboard auth for hermes-workspace

> Standalone context doc — written to be read/used in a separate session, not a
> continuation of the deployment work. Covers *whether and what* to investigate,
> not *how to contribute upstream*.

## Background

`hermes-workspace` (PWA client, `ghcr.io/outsourc-e/hermes-workspace`) is deployed
in this repo at `kubernetes/apps/hermes-workspace/`, talking to `hermes-gateway`
and `hermes-dashboard` (both in the `hermes` namespace, image
`ghcr.io/hazim1093/hermes-agent` — **our own fork/build**, not a stock upstream
image).

Chat works (gateway auth, bearer token, fine). Dashboard-backed features inside
`hermes-workspace` (kanban board, sessions, memory, jobs, skills, MCP, conductor)
do not, and structurally cannot while the dashboard has its own login gate
(`HERMES_DASHBOARD_BASIC_AUTH_*`) enabled. As a stopgap (2026-08-16), we disabled
that gate and moved auth to the Traefik layer instead (`hermes-basic-auth`
Middleware, protects `hermes.${LOCAL_DOMAIN}` at the edge) — see
`kubernetes/apps/hermes/deployment.yaml` and `middleware.yaml`. That fixes our
deployment but leaves the dashboard's own process ungated to anything already
inside the cluster.

## Root cause (confirmed by reading the actual source, not guessing)

- `hermes-workspace`'s only dashboard-auth mechanism: on startup / token refresh,
  it does an unauthenticated `fetch(HERMES_DASHBOARD_URL + '/')` and scrapes
  `window.__HERMES_SESSION_TOKEN__` out of the returned HTML via regex
  (`DASHBOARD_TOKEN_REGEX` in its bundled `router-*.js`). It then uses that
  scraped value as a Bearer token on subsequent `/api/*` calls to the dashboard.
  There is no other credential path in its code or `.env.example` — confirmed by
  grepping the built bundle for `BASIC_AUTH`/`DASHBOARD_USER`/`DASHBOARD_PASS`
  (no matches) and reading the upstream `.env.example` comment: "Workspace
  scrapes the dashboard's ephemeral session token from the root HTML
  automatically."
- `hermes-agent`'s dashboard (`hermes_cli/web_server.py`, `_serve_index`) only
  emits `window.__HERMES_SESSION_TOKEN__` when the OAuth/basic-auth gate
  (`app.state.auth_required`) is **off**. When gated, that branch is skipped
  entirely — no exceptions, no fallback — "the SPA reads identity from
  `/api/auth/me` over cookie auth instead" (a browser-only flow `hermes-workspace`
  has no equivalent of).
- `hermes-agent` *does* have a generic, real service-account-token auth seam
  (`hermes_cli/dashboard_auth/token_auth.py` + `register_token_route()`), proven
  out by the shipped `drain` plugin (`plugins/dashboard_auth/drain/`): a
  per-agent shared secret, constant-time compared, fails closed on weak
  secrets. But it only gates specific registered routes for bearer-token access
  — it does not, and structurally cannot as currently wired, make `_serve_index`
  emit a session token, because that emission is unconditionally skipped when
  gated. Wiring a new token provider through the existing seam authenticates
  API calls fine but doesn't solve the root-HTML-scrape step `hermes-workspace`
  depends on first.

## Update (2026-08-16, later same day): the "disable the gate" stopgap is not viable

We tried the obvious stopgap — comment out `HERMES_DASHBOARD_BASIC_AUTH_*` so
the dashboard runs ungated internally, keep a Traefik-layer `basicAuth`
Middleware as the external gate. This does not work, confirmed by reading
`hermes_cli/web_server.py` directly and by the resulting live crash-loop:

```python
def should_require_auth(host: str, allow_public: bool = False) -> bool:
    """
    Truth table:
      host == loopback   -> False (no auth)
      host != loopback   -> True  (gate engages)
    ...
    allow_public (the legacy --insecure escape hatch) NO LONGER disables the
    gate ... This closes the unauthenticated-public-dashboard hole behind the
    June 2026 hermes-0day MCP-persistence campaign ...
    """
    return host not in _LOOPBACK_HOST_VALUES
```

`auth_required` is **hardcoded** to the bind host — `0.0.0.0` always forces it
`True`, independent of which/whether providers are configured. A second,
independent startup guard refuses to even start the process if `auth_required`
is `True` and no provider is registered ("no unauthenticated public-bind
option"). This was a deliberate post-incident hardening, not an oversight.

Consequence: there is no configuration of the current `hermes-agent` build
that yields a non-loopback, ungated dashboard. And loopback (127.0.0.1) binds
are only reachable from inside the same pod's network namespace — a
Kubernetes Service can never route to it — so Traefik / `hermes-workspace` /
Gatus could never reach a loopback-bound dashboard regardless. We reverted to
the original `HERMES_DASHBOARD_BASIC_AUTH_*` env (dashboard back up, Traefik
Middleware kept as a second layer, no functional change from where we
started).

**This raises the bar for the "narrower, single-fork-only" alternative listed
below**: it can no longer be scoped to just `_serve_index`'s token-injection
branch. It would also have to patch `should_require_auth()` / the startup
guard itself to recognize a token-only provider as sufficient to both (a) pass
the startup check and (b) leave `auth_required` in a state where session-token
injection still happens for token-authenticated requests specifically — i.e.
a genuinely new third auth mode, not a tweak to an existing one. That's a
bigger, more security-sensitive change than originally scoped (this code path
exists specifically because of a prior real-world incident), which matters
for the "is this worth it" judgment call this doc is meant to support.

## The option: patch both sides for a real token flow

Two codebases, both realistically patchable since one is our own fork
(`hazim1093/hermes-agent`) and the other is MIT-licensed with real upstream CI
(`outsourc-e/hermes-workspace`):

1. **`hermes-agent` side**: add a new `dashboard_auth` token provider (mirroring
   `drain`'s shape) for a "workspace" service principal, PLUS modify
   `_serve_index` (or add a sibling endpoint) so a request that arrives
   already `token_authenticated` gets a token/identity payload back — not
   necessarily by resurrecting `window.__HERMES_SESSION_TOKEN__` (that's a
   loopback-only legacy mechanism per the code comments), but by giving
   `hermes-workspace` something equivalent to what the browser's `/api/auth/me`
   cookie flow gets today.
2. **`hermes-workspace` side**: replace the HTML-scrape (`fetchDashboardToken`)
   with a real bearer-token exchange against whatever new endpoint/shape #1
   produces — e.g. present `HERMES_API_TOKEN` (already configured, already a
   shared secret) directly as a dashboard credential instead of trying to
   mint a session token by scraping markup.

This is real feature work spanning two codebases we don't fully control the
release cadence of (one's a fork we maintain, one's upstream OSS) — not a
config change.

## Open questions to investigate (this is the actual work of "investigating")

- **Scope of routes**: which dashboard endpoints does `hermes-workspace`
  actually call beyond `/`? (`dashboardFetch$1` in its bundle gates on
  `/api/*` minus a public-paths allowlist — `/api/sessions`,
  `/api/plugins/kanban/*`, `/api/plugins/kanban/assignees`, `/api/tasks/assignees`,
  `/api/status`, `/api/config/*`, `/api/dashboard/themes`, `/api/dashboard/plugins`
  were all seen in the bundle grep on 2026-08-16 — needs a full pass, not just
  what surfaced incidentally.)
- **What should the new credential look like?** Reuse `HERMES_API_TOKEN`
  (already shared with the gateway) vs. mint a distinct
  `HERMES_DASHBOARD_TOKEN` the way `drain` mints a distinct
  `HERMES_DASHBOARD_DRAIN_SECRET` per agent. The `drain` plugin's own docstring
  argues for per-purpose secrets (blast-radius containment) — worth weighing
  against the simplicity of reusing one token.
- **Does `hermes-workspace` upstream even want this?** It's their auth
  integration surface; a PR that changes their dashboard-token contract is a
  design conversation with maintainers, not a drive-by patch. Needs their
  input on whether HTML-scraping is intentional-and-load-bearing for some
  other deployment shape (e.g. plain loopback, no gateway) before assuming
  it's just an oversight for gated dashboards.
- **Is there a simpler middle ground?** E.g., a *narrower* patch that only
  special-cases the root-HTML injection when `token_authenticated` is true,
  without touching `hermes-workspace` at all — reuses the existing
  `window.__HERMES_SESSION_TOKEN__` scrape workspace already does, just makes
  `_serve_index` willing to emit it for token-authed requests. Smaller diff,
  stays entirely inside our own fork, no upstream coordination needed. Worth
  scoping before committing to the full two-repo patch.
- **Maintenance cost**: every `hermes-agent` upstream rebase we do (we're
  tracking a moving fork) now needs to carry this patch too, on top of the
  existing custom-build reasons already tracked in
  `docs/superpowers/specs/2026-08-16-hermes-workspace-design.md`.

## Update (2026-08-17): this is a known, tracked upstream bug — with a real patch already written

Checked `outsourc-e/hermes-workspace`'s own issue tracker before assuming we'd
need to write this fix ourselves. We don't — or at least, someone already has:

- **[#625](https://github.com/outsourc-e/hermes-workspace/issues/625)** —
  "Dashboard session token not found in root HTML", open since June 2026,
  still active (last comment ~2026-08-11). Multiple independent
  Docker-Compose users hit exactly our symptom, not a k8s-specific issue.
  A comment confirms the root cause identically to what we found by reading
  source ourselves: *"When `hermes dashboard` is bound to `0.0.0.0`...
  `auth_required=True`... `window.__HERMES_SESSION_TOKEN__` is intentionally
  not injected... the SPA is supposed to use cookie-based auth instead."*
  Another: *"the new version of hermes-agent force[s] basic authentification
  for the dashboard, please update the workspace!"*
- **[#650](https://github.com/outsourc-e/hermes-workspace/issues/650)** —
  related, open, scrape also fails on a 302 response specifically.
- Current practical workaround in the wild (per a user in #625's thread):
  don't run the dashboard alongside workspace at all — chat-only. That's the
  state our deployment is in today.

**A real fix already exists, just unmerged:**

- **[PR #661](https://github.com/outsourc-e/hermes-workspace/pull/661)**
  "fix(gateway): add cookie-based dashboard auth for agent v0.17.0+" — open
  since 2026-06-28, tight diff (105 additions / 2 deletions / 3 files).
  Adds exactly the flow hermes-agent's own frontend already uses (confirmed
  from our image's source, see the `#59274` reference below): `POST
  /auth/password-login` with `HERMES_DASHBOARD_BASIC_AUTH_USERNAME`/
  `PASSWORD` → cache the returned `hermes_session_at` cookie → send it
  instead of a Bearer token on dashboard API calls, with a 401-triggered
  cache-clear-and-retry. Falls back to the old HTML-scrape for older agent
  versions, so it's not a breaking change for anyone else. Notably it reuses
  the *exact* env vars our `hermes-dashboard-internal-auth` secret already
  provides — no new secret needed on our side.
  `mergeable: false` as of 2026-08-17 (stale, needs a rebase — this repo has
  heavy churn, issue/PR numbers past 750).
- [PR #692](https://github.com/outsourc-e/hermes-workspace/pull/692) — same
  problem, independent open PR since 2026-07-06.
- [PR #683](https://github.com/outsourc-e/hermes-workspace/pull/683) — an
  earlier attempt at the same fix, closed in favor of #661 ("cleaner
  approach"), and its author separately commented *"Abandoning
  hermes-workspace — too buggy"* — a data point on maintenance responsiveness
  worth weighing, not just code quality.
- **[#59274](https://github.com/NousResearch/hermes-agent/issues/59274)**
  (upstream `hermes-agent`, not `hermes-workspace`) confirms the dashboard's
  OWN first-party web frontend made this same transition already — moved off
  `window.__HERMES_SESSION_TOKEN__` onto cookie auth in commit
  `3e24b16f56604...` — so the cookie-login endpoint isn't a workaround we'd
  be inventing, it's the actively-maintained, intended auth path on the
  `hermes-agent` side. `hermes-workspace` is the party that hasn't caught up.

### What this means for scope

The earlier framing in this doc ("patch two codebases, including
`hermes-agent`'s security-hardened startup guard") was more pessimistic than
necessary. **`hermes-agent` needs no changes at all** — its cookie-based login
API already exists, works, and is the maintained path. The entire fix is
`hermes-workspace`-side, and a close-to-complete community patch (#661)
already exists; PR #661 will need modest cherry-picking to run today.

Given the existing `docker-images`-repo build pattern already used for
`hermes-agent` (checkout a pinned upstream commit, build its own Dockerfile
unmodified, push to `ghcr.io/hazim1093/...`), the realistic path if we decide
to pursue this is the same pattern applied to `hermes-workspace`: build from
`outsourc-e/hermes-workspace` at PR #661's branch (or a rebased version of
it) instead of from `main`, rather than writing a patch from scratch. That's
a materially smaller lift than "contribute a new auth mode across two
projects" — it's "build our own image from an existing, scoped, three-file
diff, after resolving its rebase conflict." Still worth deciding deliberately
rather than doing reflexively — it moves us from "run the vendor's published
image" (current, lower-maintenance posture per the original design spec) to
"track a fork of a third-party project's fork-worthy branch," which is its
own ongoing cost independent of the patch's size.

## Not covered here

How to actually submit patches, licensing/CLA mechanics, or fork-maintenance
workflow — this doc is scoped to *should we, and what would it take*, per the
request that spawned it.

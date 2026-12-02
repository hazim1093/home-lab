# Obsidian LiveSync — CouchDB sync hub over Tailscale

**Date:** 2026-09-19
**Status:** Design approved, pending implementation plan
**Scope:** Spec 1 of 2. This spec delivers working note sync to all devices. Spec 2 (separate, later) covers materializing a plain-markdown vault on the lab and mirroring it into a Cryptomator vault for disaster recovery.

## Goal

Replace Apple Notes with Obsidian, backed by a self-hosted CouchDB sync hub in the k3s lab, reachable from any device — including an iPhone away from home — with end-to-end encryption and no internet-facing database.

Success means: edit a note on the laptop, open Obsidian on the iPhone over cellular, see the edit; and the document stored in CouchDB is ciphertext.

## Non-goals

- Plain-file vault on the lab, Cryptomator, and cloud backup — spec 2.
- AI retrieval, embeddings, Copilot plugin configuration — client-side, no lab component.
- LiveSync Customization Sync (plugins/themes/settings) — enabled only after note sync is proven stable.
- General remote access to other lab services over Tailscale. The operator makes this easy to add later, but this spec exposes only CouchDB.

## Constraints

- Single-node k3s (`mini-pc-01`, 192.168.0.30). Only storage class is `local-path`, so every PVC is a directory on that one disk.
- Repository is public. All credentials go through SOPS/age before commit.
- The lab standardizes on Gateway API (HTTPRoute) via Traefik. The Tailscale operator does not support Gateway API (verified: no `gateway.networking.k8s.io` rules in its ClusterRole, no Gateway CRDs). This spec therefore introduces the repo's first `Ingress` object.

## Architecture

```
Obsidian (iPhone / laptop, anywhere)
  → tailnet (WireGuard)
  → ts-ingress proxy pod         TLS termination, Let's Encrypt cert for couchdb.<tailnet>.ts.net
  → Service couchdb-svc-couchdb:5984  (ClusterIP)
  → CouchDB StatefulSet (1 replica)
  → PVC (local-path) on mini-pc-01
```

CouchDB is `ClusterIP`-only. There is no HTTPRoute, no MetalLB address, no PiHole DNS entry and no internal-CA certificate. The tailnet is the only route in, from the LAN as well as from outside it.

**One URL everywhere.** Every device points at `https://couchdb.<tailnet>.ts.net`. Tailscale connects directly over the LAN when at home, so there is no throughput penalty, and this avoids trusting the internal CA on iOS and avoids a second CORS origin. The accepted trade-off: a device with Tailscale off does not sync.

## Components

Both follow Pattern B (`kubernetes/components/` + own Flux Kustomization).

### New files

```
kubernetes/components/tailscale-operator/
  namespace.yaml      tailscale
  secret.yaml         SOPS → operator-oauth {client_id, client_secret}
  helmrelease.yaml    tailscale/tailscale-operator 1.102.4
  kustomization.yaml

kubernetes/components/couchdb/
  namespace.yaml      couchdb
  secret.yaml         SOPS → couchdb-credentials
  helmrelease.yaml    couchdb/couchdb 4.6.3 (app 3.5.1)
  ingress.yaml        ingressClassName: tailscale
  kustomization.yaml
  README.md           client setup + post-deploy curl commands

kubernetes/components/flux-system/repos/tailscale.yaml
kubernetes/components/flux-system/repos/couchdb.yaml
kubernetes/components/flux-system/apps/tailscale-operator.yaml
kubernetes/components/flux-system/apps/couchdb.yaml
```

### Existing files edited

| File | Change |
|---|---|
| `flux-system/repos/kustomization.yaml` | add `tailscale.yaml`, `couchdb.yaml` |
| `flux-system/apps/kustomization.yaml` | add `tailscale-operator.yaml`, `couchdb.yaml` |
| `grafana-alloy/helmrelease.yaml` | add CouchDB metrics scrape; drop `couchdb` namespace from the log pipeline |

Both Flux Kustomizations carry the `decryption: { provider: sops, secretRef: { name: sops-age } }` block, matching `flux-system/apps/gatus.yaml`. `couchdb` declares `dependsOn: [tailscale-operator]`.

## Tailscale operator

Chart `tailscale/tailscale-operator` 1.102.4 from `https://pkgs.tailscale.com/helmcharts`.

OAuth credentials are **not** passed as `oauth.clientId` / `oauth.clientSecret` Helm values, because HelmRelease values are stored in plaintext in a ConfigMap. Instead the chart's documented alternative is used: a precreated Secret named `operator-oauth` in the `tailscale` namespace with keys `client_id` and `client_secret`, with the `oauth` values left empty.

`installCRDs: true`, `operatorConfig.defaultTags: ["tag:k8s-operator"]` (chart defaults, stated explicitly).

### Ingress

```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: couchdb
  namespace: couchdb
spec:
  ingressClassName: tailscale
  defaultBackend:
    service:
      name: couchdb-svc-couchdb
      port:
        number: 5984
  tls:
    - hosts: ["couchdb"]
```

The tailnet hostname derives from `tls.hosts[0]`, not from a rule host. `couchdb-svc-couchdb` is the chart's client Service (the chart also renders a headless Service, `couchdb-couchdb`, which is not the target).

## CouchDB

Chart `couchdb/couchdb` 4.6.3 (CouchDB 3.5.1) from `https://apache.github.io/couchdb-helm`.

### Values

| Value | Setting | Reason |
|---|---|---|
| `clusterSize` | `1` | Single node; avoids the 3-replica cluster-setup path |
| `createAdminSecret` | `false` | Chart-generated credentials cannot be SOPS-managed |
| `extraSecretName` | `couchdb-credentials` | Points the StatefulSet and setup job at the SOPS secret |
| `autoSetup.enabled` | `true` | Runs `finish_cluster` and creates `_users`, `_replicator`, `_global_changes`; LiveSync fails without them |
| `persistentVolume` | `enabled: true`, `storageClass: local-path`, `size: 20Gi` | LiveSync databases grow; leaves compaction headroom |
| `prometheusPort.enabled` | `true` | Exposes `/_node/_local/_prometheus` on 17986; the chart opens this port in its NetworkPolicy |
| `ingress.enabled` | `false` | Ingress is a raw manifest — the chart's `tls` block expects a `secretName`, but Tailscale issues its own certificate |
| `livenessProbe.timeoutSeconds` | `5` | Chart default of `1` is tight for an `exec` + `curl` probe on a mini PC |
| `readinessProbe.timeoutSeconds` | `5` | Same |

The chart **fails to template** unless `couchdbConfig.couchdb.uuid` is set. It must be generated once and then never changed: CouchDB identifies a server by its uuid and replication checkpoints are keyed to it, so changing it forces every client to re-replicate from scratch. The uuid is a server identifier, not a secret, and lives in the HelmRelease.

### `couchdbConfig` → `local.ini`

```ini
[couchdb]
single_node = true
max_document_size = 50000000
uuid = <generated once, then fixed>

[chttpd]
require_valid_user = true
max_http_request_size = 4294967296
enable_cors = true
bind_address = any

[chttpd_auth]
require_valid_user = true

[httpd]
WWW-Authenticate = Basic realm="couchdb"
enable_cors = true

[cors]
origins = app://obsidian.md,capacitor://localhost,http://localhost
credentials = true
headers = accept, authorization, content-type, origin, referer
methods = GET,PUT,POST,HEAD,DELETE
```

The three CORS origins are Obsidian desktop, iOS and Android. All three are included even though Android is not in use today.

With `require_valid_user = true` the chart switches its probes to an authenticated `exec` curl, so pod readiness works without any anonymous exemption. `/_up` is therefore **not** exempted, and nothing anonymous can reach CouchDB.

The chart's default NetworkPolicy allows ingress on 5984 from any pod in the cluster (and 17986 when the Prometheus port is enabled). k3s enforces NetworkPolicy. This is accepted: 5984 requires valid credentials, and the alternative would mean maintaining a selector for the operator-managed proxy pods.

### Credentials

`couchdb-credentials` (SOPS, namespace `couchdb`) holds:

- `adminUsername`, `adminPassword`, `cookieAuthSecret`, `erlangCookie` — read by the chart (verified key names in `statefulset.yaml` and `job.yaml`).
- `livesyncUsername`, `livesyncPassword` — not read by the chart; stored here so all CouchDB credentials live in one decryptable place.

**Obsidian uses the non-admin `livesync` account, not the admin account.** The admin account stays lab-side for Fauxton and maintenance. The `livesync` user is created as a document in `_users` and granted `members` access to the notes database via that database's `_security` document. CouchDB users are documents, not configuration, so this is a post-deploy step rather than a Helm value. Consequence of a lost or stolen phone: an attacker gets one end-to-end-encrypted database, not server administration.

The LiveSync **E2EE passphrase is not in this repository**. It is a client-side secret entered per device. Losing it makes the CouchDB contents permanently unreadable, and spec 2's backup does not mitigate this — that backup stores the decrypted vault, which only exists while some client can still decrypt. The passphrase must be recorded in a password manager before it is entered into Obsidian.

## Observability

**Metrics.** Alloy gains a `discovery.kubernetes` + `prometheus.scrape` pair for CouchDB port 17986, mirroring the existing `kube_state_metrics` block. Primary value is spotting runaway database growth, which LiveSync is prone to.

**Health checks are deliberately out of scope.** Gatus discovers endpoints from HTTPRoutes and CouchDB has none, so it would need a static endpoint; with `require_valid_user = true` that endpoint would need either credentials or an anonymous `/_up` exemption. Neither is worth it for this spec. Revisit if sync outages prove hard to notice.

**Logs are excluded from Grafana Cloud.** Alloy currently forwards every pod's logs to Grafana Cloud, a third party. CouchDB request logs contain database names and document IDs, and LiveSync maps note titles to document paths. Two mitigations, both applied:

1. A drop rule in `discovery.relabel "pod_logs"`:

   ```
   rule {
     source_labels = ["__meta_kubernetes_namespace"]
     regex         = "couchdb"
     action        = "drop"
   }
   ```

2. **Path Obfuscation enabled in the LiveSync plugin**, which hashes document paths so titles are not recoverable from identifiers. This is off by default and must be enabled at initial setup, before any notes are written.

## Rollout order

Several steps hard-block later ones, so order is part of the design.

1. Tailnet console prerequisites: ACL `tagOwners`, HTTPS Certificates, MagicDNS, OAuth client.
2. Populate `operator-oauth` with the real OAuth values via `sops`.
3. Ship `tailscale-operator`. Verify: operator pod Running; `tailscale-operator` device present in the tailnet.
4. Ship `couchdb` **without** `ingress.yaml`. Verify: pod Ready; `autoSetup` job Complete; `_users` and `_replicator` exist.
5. Add `ingress.yaml`. Verify: proxy pod in `tailscale` namespace; `couchdb` device registers; certificate issues; `curl https://couchdb.<tailnet>.ts.net/_up` from a tailnet device returns 200 with credentials.
6. Create the notes database, the `livesync` user and the `_security` document.
7. Configure Obsidian on the desktop, with Path Obfuscation and E2EE enabled at setup. Then use **Copy setup URI** to onboard the iPhone — it transfers URL, database name, credentials and passphrase as one encrypted string.
8. Round-trip a test note in both directions, then inspect the document in Fauxton and confirm the body is ciphertext.

Step 8 is the acceptance test. The ciphertext check is what actually proves E2EE is active; sync working proves nothing about encryption.

## Verification approach

This is infrastructure: there is no unit test layer, and TDD does not apply. Verification is command output at each rollout step above — pod status, job completion, an authenticated HTTP response over the tailnet, and a visual check of a stored document.

## Risks and failure modes

| Risk | Handling |
|---|---|
| Proxy device never appears or certificate never issues | Almost always missing ACL `tagOwners` or HTTPS Certificates not enabled. Both are console-side and precede deployment. |
| `autoSetup` job fails | Requires `service.enabled: true` and a valid `adminPassword` in the secret. Flux `wait: true` surfaces this as a failed Kustomization rather than a silently half-configured server. |
| Database growth | LiveSync accumulates revisions. Metrics scrape exists to catch this; remediation is CouchDB compaction, and LiveSync's "Rebuild database" as the reset hatch. |
| Single-node `local-path` PVC | Until spec 2 lands, every LiveSync client holds a complete vault, so a desktop client is the de facto backup. A desktop client must therefore be kept syncing — setting up only the iPhone would leave no second copy. |
| uuid changed accidentally | Forces full re-replication on every client. The uuid is committed and must be treated as immutable. |

## Follow-on

Spec 2 covers the plain-file vault on the lab and encrypted cloud backup. Note that materializing a plain vault does **not** require running Obsidian in a VNC container: `livesync-bridge` replicates a LiveSync CouchDB database to a filesystem headlessly and understands the E2EE passphrase. This should be evaluated first in that spec.

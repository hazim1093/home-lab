# Obsidian LiveSync CouchDB Sync Hub — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deploy a CouchDB sync hub into the k3s home lab, reachable only over Tailscale with a real `ts.net` TLS certificate, so Obsidian's Self-hosted LiveSync plugin can sync an end-to-end-encrypted vault to every device including an iPhone on cellular.

**Architecture:** Two Flux components under `kubernetes/components/` (Pattern B, each with its own Flux Kustomization). The Tailscale Kubernetes operator watches an `Ingress` with `ingressClassName: tailscale` and provisions a tailnet proxy that terminates TLS. CouchDB runs as a single-replica StatefulSet on a `local-path` PVC, `ClusterIP`-only — the tailnet is the only route in. Credentials are SOPS/age encrypted and already committed.

**Tech Stack:** Flux CD v2, Helm (`tailscale-operator` 1.102.4, `couchdb` 4.6.3 / CouchDB 3.5.1), Kustomize, SOPS + age, Grafana Alloy.

**Spec:** `docs/superpowers/specs/2026-09-19-obsidian-livesync-couchdb-design.md`

## Global Constraints

- **This repository is PUBLIC.** No real secrets, no real domain names, no public IPs in plaintext. Use `<TAILNET>` style placeholders in docs and comments. Real values go through SOPS.
- **Never run `kubectl apply`.** This is a GitOps repo. Changes reach the cluster only via Flux reconciling committed files. `kubectl get` / `logs` / `describe` are fine for verification.
- **Never run `git commit` automatically.** Each task ends with a staging step and a suggested commit message; the repo owner runs the commit. Do not commit on the owner's behalf unless explicitly asked in that moment.
- **No unit test layer exists.** This is YAML infrastructure. The TDD cycle maps onto: run a validation command that **fails** before the change, make the change, run it again and see it **pass**. Where the only real verification is cluster-side, the task says so plainly rather than inventing a test.
- CouchDB server uuid is fixed at `38d5b014336934659356407ae44c3224`. It is not a secret. **Never change it** — replication checkpoints are keyed to it, and changing it forces every client to re-replicate from scratch.
- Chart versions are pinned as exact strings so Renovate manages upgrades.
- Secrets are already generated and encrypted. Do not regenerate them: `kubernetes/components/couchdb/secret.yaml` and `kubernetes/components/tailscale-operator/secret.yaml` both exist and are encrypted.

## File Structure

| File | Responsibility |
|---|---|
| `components/tailscale-operator/namespace.yaml` | `tailscale` namespace |
| `components/tailscale-operator/secret.yaml` | **exists, encrypted** — `operator-oauth` |
| `components/tailscale-operator/helmrelease.yaml` | operator chart + values |
| `components/tailscale-operator/kustomization.yaml` | component resource list |
| `components/couchdb/namespace.yaml` | `couchdb` namespace |
| `components/couchdb/secret.yaml` | **exists, encrypted** — `couchdb-credentials` |
| `components/couchdb/helmrelease.yaml` | CouchDB chart + `local.ini` config |
| `components/couchdb/ingress.yaml` | tailnet exposure + TLS hostname |
| `components/couchdb/kustomization.yaml` | component resource list |
| `components/couchdb/README.md` | operator-facing runbook pointer |
| `flux-system/repos/tailscale.yaml` | HelmRepository |
| `flux-system/repos/couchdb.yaml` | HelmRepository |
| `flux-system/apps/tailscale-operator.yaml` | Flux Kustomization + SOPS decryption |
| `flux-system/apps/couchdb.yaml` | Flux Kustomization + SOPS decryption + dependsOn |
| `components/grafana-alloy/helmrelease.yaml` | **modify** — metrics scrape, log exclusion |

Task order matters: the operator must be running and healthy before the CouchDB Ingress can be satisfied, and CouchDB must be healthy before the Ingress is added at all (Task 4 deliberately ships CouchDB without it).

---

### Task 1: Tailscale operator component

**Files:**
- Create: `kubernetes/components/tailscale-operator/namespace.yaml`
- Create: `kubernetes/components/tailscale-operator/helmrelease.yaml`
- Create: `kubernetes/components/tailscale-operator/kustomization.yaml`
- Create: `kubernetes/components/flux-system/repos/tailscale.yaml`
- Create: `kubernetes/components/flux-system/apps/tailscale-operator.yaml`
- Modify: `kubernetes/components/flux-system/repos/kustomization.yaml`
- Modify: `kubernetes/components/flux-system/apps/kustomization.yaml`
- Existing (do not touch): `kubernetes/components/tailscale-operator/secret.yaml`

**Interfaces:**
- Consumes: nothing.
- Produces: an `IngressClass` named `tailscale` (controller `tailscale.com/ts-ingress`) that Task 5 depends on. A Flux Kustomization named `tailscale-operator` in namespace `flux-system`, which Task 4's `dependsOn` references by that exact name.

**Prerequisite (human, not automatable):** Steps 2–5 of `docs/obsidian-livesync-manual-steps.md` must be done first — ACL `tagOwners`, MagicDNS + HTTPS Certificates, OAuth client created, and the real OAuth values pasted into the encrypted `operator-oauth` secret. Without these the operator pod will start but never register a device. Confirm with the repo owner before starting this task.

- [ ] **Step 1: Verify the component does not yet build**

Run:
```bash
cd /Users/hazim/own/github/home-lab
kustomize build kubernetes/components/tailscale-operator
```
Expected: FAIL — `must build at directory` / missing `kustomization.yaml`. This is the "failing test" for this task.

- [ ] **Step 2: Create the namespace**

`kubernetes/components/tailscale-operator/namespace.yaml`:
```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: tailscale
```

- [ ] **Step 3: Create the HelmRepository**

`kubernetes/components/flux-system/repos/tailscale.yaml`:
```yaml
apiVersion: source.toolkit.fluxcd.io/v1
kind: HelmRepository
metadata:
  name: tailscale
  namespace: flux-system
spec:
  interval: 24h
  url: https://pkgs.tailscale.com/helmcharts
```

- [ ] **Step 4: Create the HelmRelease**

`kubernetes/components/tailscale-operator/helmrelease.yaml`:
```yaml
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata:
  name: tailscale-operator
  namespace: tailscale
spec:
  interval: 12h
  chart:
    spec:
      chart: tailscale-operator
      version: "1.102.4"
      sourceRef:
        kind: HelmRepository
        name: tailscale
        namespace: flux-system
      interval: 12h
  values:
    # OAuth credentials come from the pre-created SOPS secret `operator-oauth`
    # in this namespace. Leaving oauth.* empty is the chart's documented path
    # for that; setting them here would store them in a plaintext ConfigMap.
    oauth:
      clientId: ""
      clientSecret: ""
    installCRDs: true
    operatorConfig:
      defaultTags:
        - "tag:k8s-operator"
      resources:
        requests:
          memory: 64Mi
          cpu: 25m
        limits:
          memory: 256Mi
```

- [ ] **Step 5: Create the component kustomization**

`kubernetes/components/tailscale-operator/kustomization.yaml`:
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - namespace.yaml
  - secret.yaml
  - helmrelease.yaml
```

- [ ] **Step 6: Create the Flux Kustomization**

`kubernetes/components/flux-system/apps/tailscale-operator.yaml`:
```yaml
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata:
  name: tailscale-operator
  namespace: flux-system
spec:
  interval: 10m0s
  path: ./kubernetes/components/tailscale-operator
  prune: true
  sourceRef:
    kind: GitRepository
    name: flux-system
  wait: true
  healthChecks:
  - apiVersion: helm.toolkit.fluxcd.io/v2
    kind: HelmRelease
    name: tailscale-operator
    namespace: tailscale
  decryption:
    provider: sops
    secretRef:
      name: sops-age
```

- [ ] **Step 7: Register both files in their parent kustomizations**

In `kubernetes/components/flux-system/repos/kustomization.yaml`, append to `resources`:
```yaml
- tailscale.yaml
```

In `kubernetes/components/flux-system/apps/kustomization.yaml`, append to `resources`:
```yaml
- tailscale-operator.yaml
```

- [ ] **Step 8: Run the validation that failed in Step 1**

Run:
```bash
kustomize build kubernetes/components/tailscale-operator > /dev/null && echo "component OK"
kustomize build kubernetes/components/flux-system/repos > /dev/null && echo "repos OK"
kustomize build kubernetes/components/flux-system/apps > /dev/null && echo "apps OK"
```
Expected: all three print OK. The component build will emit the SOPS-encrypted secret unchanged — that is correct; Flux decrypts it, not Kustomize.

- [ ] **Step 9: Confirm the encrypted secret is still encrypted**

Run:
```bash
grep -c "ENC\[" kubernetes/components/tailscale-operator/secret.yaml
```
Expected: a non-zero count. If this is `0`, a plaintext secret is about to be committed to a public repo — stop and re-encrypt.

- [ ] **Step 10: Stage and report**

```bash
git add kubernetes/components/tailscale-operator/ \
        kubernetes/components/flux-system/repos/tailscale.yaml \
        kubernetes/components/flux-system/repos/kustomization.yaml \
        kubernetes/components/flux-system/apps/tailscale-operator.yaml \
        kubernetes/components/flux-system/apps/kustomization.yaml
```

Suggested commit message (**the repo owner runs the commit**):
```
feat(tailscale): add Tailscale Kubernetes operator
```

---

### Task 2: Verify the operator reconciles in-cluster

**Files:** none — this task is verification only.

**Interfaces:**
- Consumes: the `tailscale-operator` Flux Kustomization from Task 1.
- Produces: confidence that Task 5's Ingress will have a controller to satisfy it.

This task exists as its own gate because everything downstream is wasted effort if the operator cannot authenticate to the tailnet, and that failure is invisible from the YAML alone.

- [ ] **Step 1: Wait for Flux to reconcile**

Run:
```bash
flux get kustomization tailscale-operator
```
Expected: `READY: True`. If it is stuck, the commit may not be pushed yet — confirm with the repo owner.

- [ ] **Step 2: Confirm the operator pod is Running**

Run:
```bash
kubectl get pods -n tailscale
```
Expected: an `operator-*` pod in `Running` state, `1/1` ready.

- [ ] **Step 3: If it is not Running, read the logs**

Run:
```bash
kubectl logs -n tailscale deployment/operator --tail=50
```
Common causes, in order of likelihood:
- `401`/`invalid credentials` → the OAuth values in `operator-oauth` are still the `<PASTE_...>` placeholders, or were pasted wrong. Fix via `sops kubernetes/components/tailscale-operator/secret.yaml`.
- `requested tags are invalid or not permitted` → the tailnet ACL is missing `tagOwners` for `tag:k8s-operator`. Fix in the Tailscale admin console.

- [ ] **Step 4: Confirm the IngressClass exists**

Run:
```bash
kubectl get ingressclass tailscale
```
Expected: one row with controller `tailscale.com/ts-ingress`.

- [ ] **Step 5: Confirm the device registered**

Ask the repo owner to check the Tailscale admin console → **Machines** for a device named `tailscale-operator`.

This cannot be checked from the cluster. Do not proceed to Task 3 until it is confirmed — a missing device here means the Ingress in Task 5 will silently never get a certificate.

---

### Task 3: CouchDB component (without Ingress)

**Files:**
- Create: `kubernetes/components/couchdb/namespace.yaml`
- Create: `kubernetes/components/couchdb/helmrelease.yaml`
- Create: `kubernetes/components/couchdb/kustomization.yaml`
- Create: `kubernetes/components/flux-system/repos/couchdb.yaml`
- Create: `kubernetes/components/flux-system/apps/couchdb.yaml`
- Modify: `kubernetes/components/flux-system/repos/kustomization.yaml`
- Modify: `kubernetes/components/flux-system/apps/kustomization.yaml`
- Existing (do not touch): `kubernetes/components/couchdb/secret.yaml`

**Interfaces:**
- Consumes: the Flux Kustomization named `tailscale-operator` from Task 1 (referenced in `dependsOn`).
- Produces: a `ClusterIP` Service named `couchdb-svc-couchdb` on port `5984` in namespace `couchdb`, which Task 5's Ingress targets by that exact name. Also a Prometheus endpoint on port `17986`, which Task 6 scrapes.

The Ingress is deliberately **not** created in this task. Ship CouchDB, prove it is healthy, then expose it. Debugging a broken database through a broken proxy is much harder than debugging them one at a time.

- [ ] **Step 1: Verify the component does not yet build**

Run:
```bash
kustomize build kubernetes/components/couchdb
```
Expected: FAIL — missing `kustomization.yaml`.

- [ ] **Step 2: Create the namespace**

`kubernetes/components/couchdb/namespace.yaml`:
```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: couchdb
```

- [ ] **Step 3: Create the HelmRepository**

`kubernetes/components/flux-system/repos/couchdb.yaml`:
```yaml
apiVersion: source.toolkit.fluxcd.io/v1
kind: HelmRepository
metadata:
  name: couchdb
  namespace: flux-system
spec:
  interval: 24h
  url: https://apache.github.io/couchdb-helm
```

- [ ] **Step 4: Create the HelmRelease**

`kubernetes/components/couchdb/helmrelease.yaml`:
```yaml
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata:
  name: couchdb
  namespace: couchdb
spec:
  interval: 12h
  chart:
    spec:
      chart: couchdb
      version: "4.6.3"
      sourceRef:
        kind: HelmRepository
        name: couchdb
        namespace: flux-system
      interval: 12h
  values:
    clusterSize: 1

    # Credentials come from the SOPS-encrypted couchdb-credentials secret.
    createAdminSecret: false
    extraSecretName: couchdb-credentials

    # Creates _users / _replicator / _global_changes. LiveSync fails without them.
    autoSetup:
      enabled: true
      defaultDatabases:
        - _global_changes

    persistentVolume:
      enabled: true
      storageClass: local-path
      size: 20Gi
      accessModes:
        - ReadWriteOnce

    service:
      enabled: true
      type: ClusterIP
      externalPort: 5984
      targetPort: 5984

    ingress:
      enabled: false

    prometheusPort:
      enabled: true
      bind_address: "0.0.0.0"
      port: 17986

    # require_valid_user switches the chart's probes to an authenticated exec
    # curl; 1s is too tight for that on this hardware.
    livenessProbe:
      enabled: true
      timeoutSeconds: 5
    readinessProbe:
      enabled: true
      timeoutSeconds: 5

    resources:
      requests:
        memory: 256Mi
        cpu: 100m
      limits:
        memory: 1Gi

    couchdbConfig:
      couchdb:
        # Immutable. Changing this forces every client to re-replicate.
        uuid: 38d5b014336934659356407ae44c3224
        single_node: true
        max_document_size: 50000000
      chttpd:
        bind_address: any
        require_valid_user: true
        max_http_request_size: 4294967296
        enable_cors: true
      chttpd_auth:
        require_valid_user: true
      httpd:
        WWW-Authenticate: 'Basic realm="couchdb"'
        enable_cors: true
      # Obsidian desktop, iOS, Android respectively.
      cors:
        origins: app://obsidian.md,capacitor://localhost,http://localhost
        credentials: true
        headers: accept, authorization, content-type, origin, referer
        methods: GET,PUT,POST,HEAD,DELETE
```

- [ ] **Step 5: Create the component kustomization**

`kubernetes/components/couchdb/kustomization.yaml`:
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - namespace.yaml
  - secret.yaml
  - helmrelease.yaml
```

Note `ingress.yaml` is absent on purpose — Task 5 adds it.

- [ ] **Step 6: Create the Flux Kustomization**

`kubernetes/components/flux-system/apps/couchdb.yaml`:
```yaml
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata:
  name: couchdb
  namespace: flux-system
spec:
  interval: 10m0s
  path: ./kubernetes/components/couchdb
  prune: true
  sourceRef:
    kind: GitRepository
    name: flux-system
  wait: true
  dependsOn:
    - name: tailscale-operator
  healthChecks:
  - apiVersion: helm.toolkit.fluxcd.io/v2
    kind: HelmRelease
    name: couchdb
    namespace: couchdb
  decryption:
    provider: sops
    secretRef:
      name: sops-age
```

- [ ] **Step 7: Register both files in their parent kustomizations**

In `kubernetes/components/flux-system/repos/kustomization.yaml`, append to `resources`:
```yaml
- couchdb.yaml
```

In `kubernetes/components/flux-system/apps/kustomization.yaml`, append to `resources`:
```yaml
- couchdb.yaml
```

- [ ] **Step 8: Verify the chart actually templates with these values**

This is the step that catches the chart's hard requirement for an explicit uuid. Run:
```bash
cd /tmp
helm repo add couchdb https://apache.github.io/couchdb-helm 2>/dev/null
helm repo update couchdb
helm template couchdb couchdb/couchdb --version 4.6.3 \
  --set clusterSize=1 \
  --set createAdminSecret=false \
  --set extraSecretName=couchdb-credentials \
  --set couchdbConfig.couchdb.uuid=38d5b014336934659356407ae44c3224 \
  --set couchdbConfig.chttpd.require_valid_user=true \
  --set prometheusPort.enabled=true \
  | grep -E "^kind:|name: couchdb-svc-couchdb"
```
Expected: renders without error, and lists `NetworkPolicy`, `ServiceAccount`, `ConfigMap`, two `Service`s and a `StatefulSet`.

Confirm the client Service is named exactly `couchdb-svc-couchdb` — Task 5's Ingress hardcodes it. The other Service, `couchdb-couchdb`, is the headless one and is **not** the target.

- [ ] **Step 9: Run the validation that failed in Step 1**

Run:
```bash
cd /Users/hazim/own/github/home-lab
kustomize build kubernetes/components/couchdb > /dev/null && echo "component OK"
kustomize build kubernetes/components/flux-system/repos > /dev/null && echo "repos OK"
kustomize build kubernetes/components/flux-system/apps > /dev/null && echo "apps OK"
grep -c "ENC\[" kubernetes/components/couchdb/secret.yaml
```
Expected: three OKs and a non-zero `ENC[` count.

- [ ] **Step 10: Stage and report**

```bash
git add kubernetes/components/couchdb/ \
        kubernetes/components/flux-system/repos/couchdb.yaml \
        kubernetes/components/flux-system/repos/kustomization.yaml \
        kubernetes/components/flux-system/apps/couchdb.yaml \
        kubernetes/components/flux-system/apps/kustomization.yaml
```

Suggested commit message (**the repo owner runs the commit**):
```
feat(couchdb): add CouchDB sync hub for Obsidian LiveSync
```

---

### Task 4: Verify CouchDB is healthy

**Files:** none — verification only.

**Interfaces:**
- Consumes: the `couchdb` Flux Kustomization from Task 3.
- Produces: a confirmed-healthy CouchDB with system databases present, which Task 5 exposes and Task 7 configures.

- [ ] **Step 1: Wait for Flux**

Run:
```bash
flux get kustomization couchdb
flux get helmrelease -n couchdb
```
Expected: both `READY: True`.

- [ ] **Step 2: Confirm the pod is Ready**

Run:
```bash
kubectl get pods -n couchdb
kubectl get pvc -n couchdb
```
Expected: `couchdb-couchdb-0` at `1/1 Running` (or `2/2` if a sidecar is present), and a `Bound` PVC.

If the pod is Running but never Ready, the probes are failing. Read them:
```bash
kubectl describe pod -n couchdb couchdb-couchdb-0 | tail -30
```
A failing authenticated probe usually means the `couchdb-credentials` secret keys are named wrong. The chart reads exactly `adminUsername`, `adminPassword`, `cookieAuthSecret`, `erlangCookie`.

- [ ] **Step 3: Confirm the setup job completed**

Run:
```bash
kubectl get jobs -n couchdb
```
Expected: a job named `couchdb-post-install` (the chart names it `<release>-post-install`) showing `Complete`. If it failed, read its log:
```bash
kubectl logs -n couchdb job/couchdb-post-install --tail=30
```
A failure here usually means the `adminPassword` in the secret is wrong or `service.enabled` is false — the job authenticates over the client Service.

- [ ] **Step 4: Confirm the system databases exist**

Port-forward in the background (read-only; this is not `kubectl apply`):
```bash
kubectl port-forward -n couchdb svc/couchdb-svc-couchdb 5984:5984 &
sleep 3
```

Fetch the admin password without printing it to the terminal, then query:
```bash
cd /Users/hazim/own/github/home-lab
export SOPS_AGE_KEY_FILE=.age/key.txt
ADMIN_PW=$(sops --decrypt kubernetes/components/couchdb/secret.yaml | grep 'adminPassword:' | sed 's/.*adminPassword: *//' | tr -d '"')
curl -s -u "admin:${ADMIN_PW}" http://127.0.0.1:5984/_all_dbs
```
Expected: a JSON array containing `_replicator`, `_users`, `_global_changes`.

- [ ] **Step 5: Confirm anonymous access is refused**

Run:
```bash
curl -s -o /dev/null -w "%{http_code}\n" http://127.0.0.1:5984/_all_dbs
```
Expected: `401`. A `200` means `require_valid_user` did not take effect — stop and check the rendered ConfigMap before exposing this to a tailnet.

- [ ] **Step 6: Clean up the port-forward**

```bash
kill %1
unset ADMIN_PW
```

---

### Task 5: Expose CouchDB on the tailnet

**Files:**
- Create: `kubernetes/components/couchdb/ingress.yaml`
- Modify: `kubernetes/components/couchdb/kustomization.yaml`

**Interfaces:**
- Consumes: the `tailscale` IngressClass from Task 1, and the `couchdb-svc-couchdb` Service from Task 3.
- Produces: `https://couchdb.<TAILNET>` reachable from any tailnet device, which the manual client setup uses.

- [ ] **Step 1: Confirm nothing is exposed yet**

Run:
```bash
kubectl get ingress -A
```
Expected: no Ingress in the `couchdb` namespace. This is the "before" state.

- [ ] **Step 2: Create the Ingress**

`kubernetes/components/couchdb/ingress.yaml`:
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
  # The tailnet hostname comes from tls.hosts[0], not from a rule host.
  tls:
    - hosts:
        - couchdb
```

- [ ] **Step 3: Add it to the component kustomization**

In `kubernetes/components/couchdb/kustomization.yaml`, append to `resources`:
```yaml
  - ingress.yaml
```

- [ ] **Step 4: Validate the build**

Run:
```bash
cd /Users/hazim/own/github/home-lab
kustomize build kubernetes/components/couchdb | grep -A3 "kind: Ingress"
```
Expected: the Ingress renders with `ingressClassName: tailscale`.

- [ ] **Step 5: Stage and report**

```bash
git add kubernetes/components/couchdb/ingress.yaml \
        kubernetes/components/couchdb/kustomization.yaml
```

Suggested commit message (**the repo owner runs the commit**):
```
feat(couchdb): expose CouchDB on the tailnet via Tailscale Ingress
```

- [ ] **Step 6: After Flux reconciles, confirm the proxy exists**

Run:
```bash
kubectl get ingress -n couchdb
kubectl get pods -n tailscale
```
Expected: the Ingress shows an address, and a new proxy pod has appeared in the `tailscale` namespace alongside the operator.

- [ ] **Step 7: Confirm the device and certificate**

Ask the repo owner to confirm a `couchdb` device in the Tailscale admin console, then from any tailnet device:
```bash
curl -s -o /dev/null -w "%{http_code}\n" https://couchdb.<TAILNET>/_up
```
Expected: `401` — which is the correct answer, and proves TLS terminated successfully with a trusted certificate.

A certificate error instead means HTTPS Certificates is not enabled in the tailnet DNS settings. A connection timeout means the device never registered — recheck the ACL tags.

---

### Task 6: Metrics scrape and log exclusion in Alloy

**Files:**
- Modify: `kubernetes/components/grafana-alloy/helmrelease.yaml`

**Interfaces:**
- Consumes: CouchDB's Prometheus port `17986` from Task 3.
- Produces: nothing other tasks depend on.

Two independent changes to one file, done together because they are one review of one file. The log exclusion is a **privacy** change, not an optimisation: Alloy currently forwards every pod's logs to Grafana Cloud, and CouchDB request logs carry database names and document IDs.

- [ ] **Step 1: Confirm the current state of the log pipeline**

Run:
```bash
cd /Users/hazim/own/github/home-lab
sed -n '/discovery.relabel "pod_logs"/,/^          }/p' kubernetes/components/grafana-alloy/helmrelease.yaml
```
Expected: three `rule` blocks mapping namespace, pod and container labels — and **no** drop rule. That absence is the thing being fixed.

- [ ] **Step 2: Add the CouchDB metrics scrape**

In `kubernetes/components/grafana-alloy/helmrelease.yaml`, immediately after the `prometheus.relabel "kube_state_metrics_filter"` block ends and before the `// ---- Logs:` comment, insert:

```
          // ---- CouchDB (Obsidian LiveSync sync hub) ----
          discovery.kubernetes "couchdb" {
            role = "pod"
            namespaces {
              names = ["couchdb"]
            }
          }

          discovery.relabel "couchdb" {
            targets = discovery.kubernetes.couchdb.targets

            rule {
              source_labels = ["__meta_kubernetes_pod_container_port_number"]
              regex         = "17986"
              action        = "keep"
            }
            rule {
              source_labels = ["__meta_kubernetes_pod_name"]
              target_label  = "pod"
            }
          }

          prometheus.scrape "couchdb" {
            targets         = discovery.relabel.couchdb.output
            job_name        = "integrations/couchdb"
            scrape_interval = "60s"
            forward_to      = [prometheus.remote_write.grafana_cloud.receiver]
          }
```

- [ ] **Step 3: Add the log drop rule**

Inside the existing `discovery.relabel "pod_logs"` block, add this as the **first** rule, before the namespace-labelling rule:

```
            // CouchDB request logs contain database names and document IDs;
            // keep them out of Grafana Cloud.
            rule {
              source_labels = ["__meta_kubernetes_namespace"]
              regex         = "couchdb"
              action        = "drop"
            }
```

- [ ] **Step 4: Verify both edits landed**

Run:
```bash
grep -c 'discovery.kubernetes "couchdb"' kubernetes/components/grafana-alloy/helmrelease.yaml
sed -n '/discovery.relabel "pod_logs"/,/loki.source.kubernetes/p' \
  kubernetes/components/grafana-alloy/helmrelease.yaml | grep -c 'action        = "drop"'
kustomize build kubernetes/components/grafana-alloy > /dev/null && echo "build OK"
```
Expected: `1`, `1`, and `build OK`.

The drop-rule check is scoped to the `pod_logs` block on purpose — the file already contains seven other `drop` actions elsewhere in the metrics pipeline, so an unscoped `grep -c` would tell you nothing.

- [ ] **Step 5: Stage and report**

```bash
git add kubernetes/components/grafana-alloy/helmrelease.yaml
```

Suggested commit message (**the repo owner runs the commit**):
```
feat(alloy): scrape CouchDB metrics, exclude its logs from Grafana Cloud
```

- [ ] **Step 6: After Flux reconciles, confirm Alloy restarted cleanly**

Run:
```bash
kubectl get pods -n grafana-alloy
kubectl logs -n grafana-alloy -l app.kubernetes.io/name=alloy --tail=30
```
Expected: pod Running with no config parse errors. A syntax error in the Alloy river config shows up here and nowhere else — Kustomize cannot catch it, since to Kustomize the config is just a string.

---

### Task 7: Component README

**Files:**
- Create: `kubernetes/components/couchdb/README.md`

**Interfaces:**
- Consumes: nothing.
- Produces: nothing.

Last, so it describes what was actually built rather than what was planned.

- [ ] **Step 1: Write the README**

`kubernetes/components/couchdb/README.md`:
````markdown
# CouchDB — Obsidian LiveSync sync hub

Sync backend for Obsidian's Self-hosted LiveSync plugin. Notes are
end-to-end encrypted by the client, so this database stores ciphertext
only and cannot read your notes.

## Access

CouchDB is **ClusterIP-only**. There is no HTTPRoute, no MetalLB address
and no `.lab` DNS entry — the tailnet is the only route in, from the LAN
as well as from outside it.

- URL (all devices): `https://couchdb.<TAILNET>`
- Fauxton: `https://couchdb.<TAILNET>/_utils`

Exposure is via `ingress.yaml` with `ingressClassName: tailscale`, handled
by the Tailscale operator in `kubernetes/components/tailscale-operator/`.
The Tailscale operator does not support Gateway API, which is why this is
the only `Ingress` in the repository.

## Credentials

```bash
export SOPS_AGE_KEY_FILE=.age/key.txt
sops --decrypt kubernetes/components/couchdb/secret.yaml
```

- `admin` — lab-side only, for Fauxton and maintenance.
- `livesync` — non-admin, member of the notes database only. **This is the
  account Obsidian uses on each device.** Never put the admin credentials
  into a client.

## Setup and client configuration

See [`docs/obsidian-livesync-manual-steps.md`](../../../docs/obsidian-livesync-manual-steps.md)
for the ordered runbook: tailnet prerequisites, database and user creation,
and Obsidian setup on desktop and iPhone.

## Do not change

`couchdbConfig.couchdb.uuid` in `helmrelease.yaml` is immutable. CouchDB
identifies a server by its uuid and replication checkpoints are keyed to
it; changing it forces every client to re-replicate from scratch.

## Backups

**There is no backup yet.** The PVC is `local-path` on a single node. Until
the follow-on spec lands, every LiveSync client holds a complete copy of
the vault, so a desktop client kept in sync is the de facto backup. A
phone-only setup is one disk failure away from total loss.

The LiveSync E2EE passphrase is not stored in this repository and is not
recoverable. Without it the data here is permanently unreadable.
````

- [ ] **Step 2: Verify the relative link resolves**

Run:
```bash
cd /Users/hazim/own/github/home-lab/kubernetes/components/couchdb
ls ../../../docs/obsidian-livesync-manual-steps.md
```
Expected: the path prints. If not, fix the link depth rather than leaving a broken reference.

- [ ] **Step 3: Stage and report**

```bash
cd /Users/hazim/own/github/home-lab
git add kubernetes/components/couchdb/README.md
```

Suggested commit message (**the repo owner runs the commit**):
```
docs(couchdb): document access, credentials and backup status
```

---

## Out of scope for this plan

These are in the runbook, not here, because they cannot be expressed as repository changes:

- Tailnet ACL `tagOwners`, MagicDNS, HTTPS Certificates, OAuth client creation.
- Creating the notes database, the `livesync` user document in `_users`, and the database's `_security` document. CouchDB users are documents, not configuration.
- Obsidian client setup, E2EE passphrase, Path Obfuscation, and the setup-URI handoff to the iPhone.
- The acceptance test: confirming a stored document body is ciphertext in Fauxton.

All of these live in `docs/obsidian-livesync-manual-steps.md`.

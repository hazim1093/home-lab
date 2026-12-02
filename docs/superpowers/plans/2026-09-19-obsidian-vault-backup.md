# Obsidian Vault Backup — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Materialize the LiveSync vault as plain markdown on the lab by running real Obsidian in a container, then back it up to Cloudflare R2 with restic — encrypted, deduplicated and versioned.

**Architecture:** An `obsidian` component runs a KasmVNC-based Obsidian image with the LiveSync plugin, writing decrypted markdown to a `local-path` PVC. An `obsidian-vault-backup` component adds three restic CronJobs that mount that PVC read-only. Both deploy into the `obsidian` namespace, because PVCs cannot be mounted across namespaces. Grafana alert rules on existing kube-state-metrics data detect silent failure.

**Tech Stack:** Flux CD v2, Kustomize, SOPS + age, `lscr.io/linuxserver/obsidian:1.13.7`, `restic/restic:0.19.1`, Cloudflare R2, grafana-operator.

**Spec:** `docs/superpowers/specs/2026-09-19-obsidian-vault-backup-design.md`

**Depends on:** `docs/superpowers/plans/2026-09-19-obsidian-livesync-couchdb.md` fully executed and syncing. This plan's Task 3 cannot complete otherwise — there is nothing to sync from.

## Global Constraints

- **This repository is PUBLIC.** No real secrets, no real domain names, no R2 account IDs in plaintext. Use `<PASTE_...>` placeholders. Real values go through SOPS.
- **Never run `kubectl apply`.** GitOps only. `kubectl get` / `logs` / `describe` / `port-forward` are fine.
- **Never run `git commit` automatically.** Tasks end with staging plus a suggested message; the repo owner commits.
- **No unit test layer.** Verification is command output: `kustomize build` failing before a change and passing after, then cluster-side checks.
- Everything in this plan deploys into the **`obsidian` namespace**, including the `obsidian-vault-backup` component's CronJobs. PVCs are namespaced and cannot be mounted across namespaces.
- **`restic init` is never run by a job.** It is a one-time human step. A job that can initialize a repository can silently create an empty one after the real repository goes missing, and report success.
- The Obsidian container holds the E2EE passphrase and a decrypted vault. It gets **no Ingress, no HTTPRoute, no tailnet exposure** — `ClusterIP` only, reached by `kubectl port-forward`.

## Already done (do not redo)

- `.sops.yaml` has a `path_regex` rule above the catch-all scoping `kubernetes/components/(couchdb|obsidian|obsidian-vault-backup)/` to the primary age key only.
- `kubernetes/apps/obsidian/secret.yaml` — `obsidian-vnc`, encrypted, 1 recipient.
- `kubernetes/apps/obsidian-vault-backup/secret.yaml` — `obsidian-vault-backup-restic`, namespace `obsidian`, encrypted, 1 recipient. Contains a generated `RESTIC_PASSWORD` and `<PASTE_...>` placeholders for the R2 repository URL and credentials.

## File Structure

| File | Responsibility |
|---|---|
| `apps/obsidian/namespace.yaml` | `obsidian` namespace |
| `apps/obsidian/secret.yaml` | **exists, encrypted** |
| `apps/obsidian/pvc.yaml` | vault + config storage |
| `apps/obsidian/deployment.yaml` | Obsidian + KasmVNC |
| `apps/obsidian/service.yaml` | ClusterIP :3000 |
| `apps/obsidian/kustomization.yaml` | resource list |
| `apps/obsidian/README.md` | access, security posture, constraints |
| `apps/obsidian-vault-backup/secret.yaml` | **exists, encrypted** |
| `apps/obsidian-vault-backup/cronjob-backup.yaml` | daily `restic backup` |
| `apps/obsidian-vault-backup/cronjob-retention.yaml` | weekly `forget --prune` |
| `apps/obsidian-vault-backup/cronjob-check.yaml` | weekly `restic check` |
| `apps/obsidian-vault-backup/kustomization.yaml` | resource list |
| `components/flux-system/apps/obsidian.yaml` | Flux Kustomization + SOPS |
| `components/flux-system/apps/obsidian-vault-backup.yaml` | Flux Kustomization + SOPS + dependsOn |
| `components/grafana-resources/grafana-alert-obsidian-vault-backup.yaml` | failure + absence alerts |
| `components/grafana-resources/kustomization.yaml` | **modify** — register the alert |
| `docs/obsidian-livesync-manual-steps.md` | **modify** — R2 setup, restic init, restore drill |

No new HelmRepository: both components are raw manifests, so `flux-system/repos/` is untouched.

---

### Task 1: Obsidian component

**Files:**
- Create: `kubernetes/apps/obsidian/namespace.yaml`
- Create: `kubernetes/apps/obsidian/pvc.yaml`
- Create: `kubernetes/apps/obsidian/deployment.yaml`
- Create: `kubernetes/apps/obsidian/service.yaml`
- Create: `kubernetes/apps/obsidian/kustomization.yaml`
- Create: `kubernetes/components/flux-system/apps/obsidian.yaml`
- Modify: `kubernetes/components/flux-system/apps/kustomization.yaml`
- Existing (do not touch): `kubernetes/apps/obsidian/secret.yaml`

**Interfaces:**
- Consumes: nothing from other tasks in this plan.
- Produces: a PVC named `obsidian-config` in namespace `obsidian`, mounted at `/config`, with the vault at `/config/vault`. Task 4's CronJobs mount this exact claim with `subPath: vault`. Also a Flux Kustomization named `obsidian` that Task 4's `dependsOn` references.

- [ ] **Step 1: Verify the component does not yet build**

Run:
```bash
cd /Users/hazim/own/github/home-lab
kustomize build kubernetes/apps/obsidian
```
Expected: FAIL — missing `kustomization.yaml`.

- [ ] **Step 2: Create the namespace**

`kubernetes/apps/obsidian/namespace.yaml`:
```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: obsidian
```

- [ ] **Step 3: Create the PVC**

`kubernetes/apps/obsidian/pvc.yaml`:
```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: obsidian-config
  namespace: obsidian
spec:
  accessModes:
    - ReadWriteOnce
  resources:
    requests:
      storage: 20Gi
  storageClassName: local-path
```

- [ ] **Step 4: Create the Deployment**

`kubernetes/apps/obsidian/deployment.yaml`:
```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: obsidian
  namespace: obsidian
spec:
  replicas: 1
  # RWO PVC: the old pod must release it before the new one starts.
  strategy:
    type: Recreate
  selector:
    matchLabels:
      app: obsidian
  template:
    metadata:
      labels:
        app: obsidian
    spec:
      containers:
        - name: obsidian
          image: lscr.io/linuxserver/obsidian:1.13.7
          env:
            - name: PUID
              value: "1000"
            - name: PGID
              value: "1000"
            - name: TZ
              value: "Europe/Stockholm"
            - name: CUSTOM_USER
              value: "obsidian"
            - name: PASSWORD
              valueFrom:
                secretKeyRef:
                  name: obsidian-vnc
                  key: PASSWORD
          ports:
            - name: http
              containerPort: 3000
          securityContext:
            # Electron/Chromium sandbox needs this on the LinuxServer KasmVNC images.
            seccompProfile:
              type: Unconfined
          volumeMounts:
            - name: config
              mountPath: /config
            - name: dshm
              mountPath: /dev/shm
          resources:
            requests:
              memory: 512Mi
              cpu: 250m
            limits:
              memory: 2Gi
      volumes:
        - name: config
          persistentVolumeClaim:
            claimName: obsidian-config
        - name: dshm
          # Chromium crashes with the default 64Mi /dev/shm.
          emptyDir:
            medium: Memory
            sizeLimit: 1Gi
```

- [ ] **Step 5: Create the Service**

`kubernetes/apps/obsidian/service.yaml`:
```yaml
apiVersion: v1
kind: Service
metadata:
  name: obsidian
  namespace: obsidian
spec:
  type: ClusterIP
  selector:
    app: obsidian
  ports:
    - name: http
      port: 3000
      targetPort: 3000
```

There is intentionally no Ingress or HTTPRoute. See the spec's security posture section.

- [ ] **Step 6: Create the component kustomization**

`kubernetes/apps/obsidian/kustomization.yaml`:
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - namespace.yaml
  - secret.yaml
  - pvc.yaml
  - deployment.yaml
  - service.yaml
```

- [ ] **Step 7: Create the Flux Kustomization**

`kubernetes/components/flux-system/apps/obsidian.yaml`:
```yaml
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata:
  name: obsidian
  namespace: flux-system
spec:
  interval: 10m0s
  path: ./kubernetes/apps/obsidian
  prune: true
  sourceRef:
    kind: GitRepository
    name: flux-system
  wait: true
  dependsOn:
    - name: couchdb
  decryption:
    provider: sops
    secretRef:
      name: sops-age
```

- [ ] **Step 8: Register it**

In `kubernetes/components/flux-system/apps/kustomization.yaml`, append to `resources`:
```yaml
- obsidian.yaml
```

- [ ] **Step 9: Run the validation that failed in Step 1**

Run:
```bash
kustomize build kubernetes/apps/obsidian > /dev/null && echo "component OK"
kustomize build kubernetes/components/flux-system/apps > /dev/null && echo "apps OK"
grep -c "ENC\[" kubernetes/apps/obsidian/secret.yaml
grep -c "recipient: age1" kubernetes/apps/obsidian/secret.yaml
```
Expected: two OKs, a non-zero `ENC[` count, and a recipient count of exactly `1`. A recipient count of `2` means the `.sops.yaml` scoped rule did not apply — stop and fix before committing.

- [ ] **Step 10: Confirm no ingress crept in**

Run:
```bash
kustomize build kubernetes/apps/obsidian | grep -E "kind: (Ingress|HTTPRoute)" | wc -l
```
Expected: `0`. This container holds decrypted notes; that number must stay zero.

- [ ] **Step 11: Stage and report**

```bash
git add kubernetes/apps/obsidian/ \
        kubernetes/components/flux-system/apps/obsidian.yaml \
        kubernetes/components/flux-system/apps/kustomization.yaml
```

Suggested commit message (**the repo owner runs the commit**):
```
feat(obsidian): run headless Obsidian to materialize the vault for backup
```

---

### Task 2: Verify Obsidian runs

**Files:** none — verification only.

**Interfaces:**
- Consumes: the `obsidian` Flux Kustomization from Task 1.
- Produces: a running GUI that Task 3 configures.

- [ ] **Step 1: Wait for Flux**

Run:
```bash
flux get kustomization obsidian
kubectl get pods -n obsidian
kubectl get pvc -n obsidian
```
Expected: Kustomization `READY: True`, pod `1/1 Running`, PVC `Bound`.

- [ ] **Step 2: If the pod crash-loops, check the usual causes**

Run:
```bash
kubectl logs -n obsidian deploy/obsidian --tail=50
kubectl describe pod -n obsidian -l app=obsidian | tail -30
```
Most likely causes, in order:
- `OOMKilled` → raise the 2Gi memory limit.
- Chromium shared-memory errors → the `/dev/shm` emptyDir is missing or too small.
- Sandbox/permission errors → the `seccompProfile: Unconfined` setting is missing.

- [ ] **Step 3: Confirm the GUI is reachable**

Run:
```bash
kubectl port-forward -n obsidian deploy/obsidian 3000:3000
```
Then open `http://localhost:3000` in a browser. Expected: a login prompt, then an Obsidian desktop session.

The username is `obsidian`; the password is in the SOPS secret:
```bash
export SOPS_AGE_KEY_FILE=.age/key.txt
sops --decrypt kubernetes/apps/obsidian/secret.yaml
```

Stop the port-forward with Ctrl-C when done.

---

### Task 3: Configure LiveSync in the container (human step)

**Files:** none — this is GUI work that cannot be automated.

**Interfaces:**
- Consumes: the running GUI from Task 2, and the CouchDB deployment from the spec-1 plan.
- Produces: plain markdown files at `/config/vault` on the PVC, which Task 4 backs up.

**This task is performed by the repo owner, not an agent.** It requires the E2EE passphrase, which exists only in their password manager.

- [ ] **Step 1: Open the GUI and create the vault**

Port-forward as in Task 2, log in, and create a vault at `/config/vault`. The path matters: Task 4 mounts `subPath: vault`.

- [ ] **Step 2: Install and configure Self-hosted LiveSync**

Install the community plugin, then configure it identically to the other devices:

- URI: `https://couchdb.<TAILNET>`
- Database: the same database name used on the other devices
- Username / password: the `livesync` account
- End-to-End Encryption: **on**, same passphrase
- Path Obfuscation: **on**, matching the other devices

The fastest and least error-prone route is **Copy setup URI** from an already-working device and applying it here, exactly as was done for the iPhone.

Settings that differ from the other devices — especially E2EE or Path Obfuscation — will cause the vault to fail to decrypt or to sync as a separate tree.

- [ ] **Step 3: Let the initial sync complete, then verify plain files exist**

Run:
```bash
kubectl exec -n obsidian deploy/obsidian -- ls -la /config/vault
kubectl exec -n obsidian deploy/obsidian -- find /config/vault -name '*.md' | head -20
```
Expected: your actual notes, as readable `.md` files.

- [ ] **Step 4: Confirm the content is genuinely decrypted**

Run:
```bash
kubectl exec -n obsidian deploy/obsidian -- head -5 "$(kubectl exec -n obsidian deploy/obsidian -- find /config/vault -name '*.md' | head -1)"
```
Expected: readable markdown prose.

This is the gate for the whole plan. If these files are absent, empty, or unreadable, **do not proceed to Task 4** — you would be configuring a backup of nothing, and the retention job would later prune against it.

---

### Task 4: restic backup CronJobs

**Files:**
- Create: `kubernetes/apps/obsidian-vault-backup/cronjob-backup.yaml`
- Create: `kubernetes/apps/obsidian-vault-backup/cronjob-retention.yaml`
- Create: `kubernetes/apps/obsidian-vault-backup/cronjob-check.yaml`
- Create: `kubernetes/apps/obsidian-vault-backup/kustomization.yaml`
- Create: `kubernetes/components/flux-system/apps/obsidian-vault-backup.yaml`
- Modify: `kubernetes/components/flux-system/apps/kustomization.yaml`
- Existing (do not touch): `kubernetes/apps/obsidian-vault-backup/secret.yaml`

**Interfaces:**
- Consumes: the `obsidian-config` PVC and the `obsidian` Flux Kustomization from Task 1; the `obsidian-vault-backup-restic` secret (namespace `obsidian`) which supplies `RESTIC_REPOSITORY`, `RESTIC_PASSWORD`, `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` via `envFrom`.
- Produces: Jobs named with the prefix `obsidian-vault-backup-` in namespace `obsidian`, which Task 5's alert rules match on.

**Prerequisites (human):** the R2 bucket exists, an API token scoped to it has been created, and the `<PASTE_...>` placeholders in `obsidian-vault-backup/secret.yaml` have been replaced via `sops`. `restic init` must also have been run — see the runbook additions in Task 6. Confirm with the repo owner before starting.

- [ ] **Step 1: Verify the component does not yet build**

Run:
```bash
cd /Users/hazim/own/github/home-lab
kustomize build kubernetes/apps/obsidian-vault-backup
```
Expected: FAIL — missing `kustomization.yaml`.

- [ ] **Step 2: Create the backup CronJob**

`kubernetes/apps/obsidian-vault-backup/cronjob-backup.yaml`:
```yaml
apiVersion: batch/v1
kind: CronJob
metadata:
  name: obsidian-vault-backup-backup
  namespace: obsidian
spec:
  schedule: "30 2 * * *"
  concurrencyPolicy: Forbid
  successfulJobsHistoryLimit: 3
  failedJobsHistoryLimit: 3
  jobTemplate:
    spec:
      backoffLimit: 2
      template:
        spec:
          restartPolicy: OnFailure
          containers:
            - name: restic
              image: restic/restic:0.19.1
              args:
                - backup
                - /vault
                - --tag
                - obsidian
              envFrom:
                - secretRef:
                    name: obsidian-vault-backup-restic
              volumeMounts:
                - name: vault
                  mountPath: /vault
                  subPath: vault
                  readOnly: true
              resources:
                requests:
                  memory: 128Mi
                  cpu: 100m
                limits:
                  memory: 512Mi
          volumes:
            - name: vault
              persistentVolumeClaim:
                claimName: obsidian-config
```

- [ ] **Step 3: Create the retention CronJob**

`kubernetes/apps/obsidian-vault-backup/cronjob-retention.yaml`:
```yaml
apiVersion: batch/v1
kind: CronJob
metadata:
  name: obsidian-vault-backup-retention
  namespace: obsidian
spec:
  schedule: "0 4 * * 0"
  concurrencyPolicy: Forbid
  successfulJobsHistoryLimit: 3
  failedJobsHistoryLimit: 3
  jobTemplate:
    spec:
      backoffLimit: 2
      template:
        spec:
          restartPolicy: OnFailure
          containers:
            - name: restic
              image: restic/restic:0.19.1
              args:
                - forget
                - --tag
                - obsidian
                - --keep-daily
                - "7"
                - --keep-weekly
                - "4"
                - --keep-monthly
                - "12"
                - --prune
              envFrom:
                - secretRef:
                    name: obsidian-vault-backup-restic
              resources:
                requests:
                  memory: 128Mi
                  cpu: 100m
                limits:
                  memory: 1Gi
```

No volume: `forget --prune` operates on the repository, not the vault.

- [ ] **Step 4: Create the check CronJob**

`kubernetes/apps/obsidian-vault-backup/cronjob-check.yaml`:
```yaml
apiVersion: batch/v1
kind: CronJob
metadata:
  name: obsidian-vault-backup-check
  namespace: obsidian
spec:
  schedule: "0 6 * * 0"
  concurrencyPolicy: Forbid
  successfulJobsHistoryLimit: 3
  failedJobsHistoryLimit: 3
  jobTemplate:
    spec:
      backoffLimit: 1
      template:
        spec:
          restartPolicy: OnFailure
          containers:
            - name: restic
              image: restic/restic:0.19.1
              args:
                - check
                - --read-data-subset=5%
              envFrom:
                - secretRef:
                    name: obsidian-vault-backup-restic
              resources:
                requests:
                  memory: 128Mi
                  cpu: 100m
                limits:
                  memory: 1Gi
```

Scheduled two hours after retention so it never overlaps a prune — `concurrencyPolicy: Forbid` only prevents a CronJob overlapping *itself*.

- [ ] **Step 5: Create the component kustomization**

`kubernetes/apps/obsidian-vault-backup/kustomization.yaml`:
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - secret.yaml
  - cronjob-backup.yaml
  - cronjob-retention.yaml
  - cronjob-check.yaml
```

No `namespace.yaml` — these deploy into the `obsidian` namespace created by Task 1.

- [ ] **Step 6: Create the Flux Kustomization**

`kubernetes/components/flux-system/apps/obsidian-vault-backup.yaml`:
```yaml
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata:
  name: obsidian-vault-backup
  namespace: flux-system
spec:
  interval: 10m0s
  path: ./kubernetes/apps/obsidian-vault-backup
  prune: true
  sourceRef:
    kind: GitRepository
    name: flux-system
  wait: true
  dependsOn:
    - name: obsidian
  decryption:
    provider: sops
    secretRef:
      name: sops-age
```

- [ ] **Step 7: Register it**

In `kubernetes/components/flux-system/apps/kustomization.yaml`, append to `resources`:
```yaml
- obsidian-vault-backup.yaml
```

- [ ] **Step 8: Run the validation that failed in Step 1**

Run:
```bash
kustomize build kubernetes/apps/obsidian-vault-backup > /dev/null && echo "component OK"
kustomize build kubernetes/components/flux-system/apps > /dev/null && echo "apps OK"
kustomize build kubernetes/apps/obsidian-vault-backup | grep -c "namespace: obsidian"
grep -c "recipient: age1" kubernetes/apps/obsidian-vault-backup/secret.yaml
```
Expected: two OKs, a `namespace: obsidian` count of `4` (three CronJobs plus the Secret), and a recipient count of exactly `1`.

- [ ] **Step 9: Confirm the vault is mounted read-only**

Run:
```bash
kustomize build kubernetes/apps/obsidian-vault-backup | grep -A2 "mountPath: /vault"
```
Expected: `subPath: vault` and `readOnly: true`. A backup job with write access to the thing it is backing up is a bad day waiting to happen.

- [ ] **Step 10: Stage and report**

```bash
git add kubernetes/apps/obsidian-vault-backup/ \
        kubernetes/components/flux-system/apps/obsidian-vault-backup.yaml \
        kubernetes/components/flux-system/apps/kustomization.yaml
```

Suggested commit message (**the repo owner runs the commit**):
```
feat(obsidian-vault-backup): add restic backup, retention and check CronJobs
```

- [ ] **Step 11: After Flux reconciles, trigger and verify the first backup**

CronJobs do not run on creation. Ask the repo owner to trigger one manually (this creates a Job, so it is their call, not an agent's):
```bash
kubectl create job -n obsidian --from=cronjob/obsidian-vault-backup-backup obsidian-vault-backup-manual-1
kubectl logs -n obsidian job/obsidian-vault-backup-manual-1 -f
```
Expected: restic reports files added and a snapshot ID. Then:
```bash
kubectl create job -n obsidian --from=cronjob/obsidian-vault-backup-check obsidian-vault-backup-verify-1
kubectl logs -n obsidian job/obsidian-vault-backup-verify-1 -f
```
Expected: `no errors were found`.

A `Fatal: unable to open config file` here means `restic init` has not been run, or the R2 credentials are still placeholders.

---

### Task 5: Failure alerting

**Files:**
- Create: `kubernetes/components/grafana-resources/grafana-alert-obsidian-vault-backup.yaml`
- Modify: `kubernetes/components/grafana-resources/kustomization.yaml`

**Interfaces:**
- Consumes: Jobs prefixed `obsidian-vault-backup-` in namespace `obsidian` from Task 4; the existing `grafanacloud-prom` datasource and `slack` contact point.
- Produces: nothing other tasks depend on.

Modelled on the existing `grafana-alert-hermes-openrouter-limit.yaml`, but against metrics rather than logs. kube-state-metrics is already scraped and its allowlist already includes `kube_job_.*`, so no Alloy change is needed.

- [ ] **Step 1: Confirm the metrics actually exist before building an alert on them**

Ask the repo owner to run this query in Grafana Explore against `grafanacloud-prom`:
```
kube_job_status_failed{namespace="obsidian"}
```
Expected: a series exists (value `0` is fine). If nothing returns at all, the alert will never fire and the whole task is theatre — stop and check that kube-state-metrics is scraping the `obsidian` namespace.

- [ ] **Step 2: Create the alert rule group**

`kubernetes/components/grafana-resources/grafana-alert-obsidian-vault-backup.yaml`:
```yaml
# Two alerts on the Obsidian vault backup: one for jobs that fail, and one for
# backups that silently stop happening. The second matters more - a CronJob that
# stops being scheduled produces no failures at all.
apiVersion: grafana.integreatly.org/v1beta1
kind: GrafanaAlertRuleGroup
metadata:
  name: obsidian-vault-backup
  namespace: grafana-operator
spec:
  instanceSelector:
    matchLabels:
      dashboards: grafana-cloud
  folderRef: alerts
  interval: 5m
  name: obsidian-vault-backup
  rules:
  - uid: obsidian-vault-backup-job-failed
    title: Obsidian vault backup job failed
    condition: C
    for: 0s
    noDataState: OK
    execErrState: Error
    notificationSettings:
      receiver: slack
    labels:
      severity: critical
      namespace: obsidian
    annotations:
      summary: An obsidian-vault-backup job failed
      description: "restic job failure in namespace obsidian. Check: kubectl get jobs -n obsidian"
    data:
    - refId: A
      datasourceUid: grafanacloud-prom
      relativeTimeRange:
        from: 3600
        to: 0
      model:
        editorMode: code
        expr: max(kube_job_status_failed{namespace="obsidian", job_name=~"obsidian-vault-backup-.*"})
        instant: true
        queryType: instant
        refId: A
    - refId: B
      datasourceUid: __expr__
      model:
        type: reduce
        expression: A
        reducer: last
        refId: B
    - refId: C
      datasourceUid: __expr__
      model:
        type: threshold
        expression: B
        conditions:
        - evaluator:
            type: gt
            params:
            - 0
        refId: C
  - uid: obsidian-vault-backup-stale
    title: Obsidian vault backup has not succeeded recently
    condition: C
    for: 0s
    noDataState: Alerting
    execErrState: Error
    notificationSettings:
      receiver: slack
    labels:
      severity: critical
      namespace: obsidian
    annotations:
      summary: No successful vault backup in the last 36 hours
      description: "The daily restic backup has not completed successfully. The CronJob may have stopped being scheduled. Check: kubectl get cronjob,jobs -n obsidian"
    data:
    - refId: A
      datasourceUid: grafanacloud-prom
      relativeTimeRange:
        from: 129600
        to: 0
      model:
        editorMode: code
        expr: (time() - max(kube_job_status_completion_time{namespace="obsidian", job_name=~"obsidian-vault-backup-backup.*"})) / 3600
        instant: true
        queryType: instant
        refId: A
    - refId: B
      datasourceUid: __expr__
      model:
        type: reduce
        expression: A
        reducer: last
        refId: B
    - refId: C
      datasourceUid: __expr__
      model:
        type: threshold
        expression: B
        conditions:
        - evaluator:
            type: gt
            params:
            - 36
        refId: C
```

Note `noDataState: Alerting` on the staleness rule. That is deliberate and is the opposite of the failure rule: if the metric disappears entirely, that is precisely the silent-failure case this alert exists to catch, so no-data must alert rather than resolve.

- [ ] **Step 3: Register it**

In `kubernetes/components/grafana-resources/kustomization.yaml`, append to `resources`:
```yaml
  - grafana-alert-obsidian-vault-backup.yaml
```

- [ ] **Step 4: Validate the build**

Run:
```bash
kustomize build kubernetes/components/grafana-resources > /dev/null && echo "build OK"
kustomize build kubernetes/components/grafana-resources | grep -c "uid: obsidian-vault-backup"
```
Expected: `build OK` and `2`.

- [ ] **Step 5: Stage and report**

```bash
git add kubernetes/components/grafana-resources/
```

Suggested commit message (**the repo owner runs the commit**):
```
feat(grafana): alert on vault backup failure and staleness
```

- [ ] **Step 6: After Flux reconciles, confirm the rules loaded**

Run:
```bash
kubectl get grafanaalertrulegroup -n grafana-operator
kubectl describe grafanaalertrulegroup obsidian-vault-backup -n grafana-operator | tail -20
```
Expected: the resource exists with no sync errors in its status.

- [ ] **Step 7: Prove the alert actually fires**

An alert that has never fired is an untested alert. Ask the repo owner to deliberately break one run:
```bash
kubectl create job -n obsidian --from=cronjob/obsidian-vault-backup-backup obsidian-vault-backup-failtest
# then, before it completes, corrupt its credentials or let it run against a bad repo
```
Simplest reliable method: temporarily `sops`-edit the secret to an invalid `RESTIC_PASSWORD`, let one scheduled run fail, confirm Slack receives the alert, then revert.

Do not skip this. The entire value of Task 5 rests on the notification path working end to end.

---

### Task 6: Documentation

**Files:**
- Create: `kubernetes/apps/obsidian/README.md`
- Modify: `docs/obsidian-livesync-manual-steps.md`

**Interfaces:**
- Consumes: nothing.
- Produces: nothing.

- [ ] **Step 1: Write the component README**

`kubernetes/apps/obsidian/README.md`:
````markdown
# Obsidian — vault materialization for backup

Runs real Obsidian with the Self-hosted LiveSync plugin so the vault exists
on the lab as plain markdown files, which `obsidian-vault-backup` then backs up to
Cloudflare R2 with restic.

Real Obsidian is used rather than a headless reimplementation because E2EE
correctness is then guaranteed by construction: it is the same client and
plugin every other device runs. `livesync-bridge` cannot read E2EE
databases (upstream issue #12, open since 2024).

## This is the most sensitive workload in the lab

It holds the E2EE passphrase and a continuously decrypted copy of every
note. It therefore has **no Ingress, no HTTPRoute, no tailnet exposure** —
`ClusterIP` only.

Access the GUI on demand:

```bash
kubectl port-forward -n obsidian deploy/obsidian 3000:3000
# http://localhost:3000 — user "obsidian"
export SOPS_AGE_KEY_FILE=.age/key.txt
sops --decrypt kubernetes/apps/obsidian/secret.yaml
```

You only need the GUI for initial plugin setup and occasional plugin
updates.

## Constraints

- The vault must live at `/config/vault`. The backup CronJobs mount that
  exact `subPath`.
- The `obsidian-vault-backup` CronJobs run in **this** namespace, because PVCs
  cannot be mounted across namespaces.
- The Deployment and the CronJobs share one `ReadWriteOnce` PVC. This
  works only because the cluster is single-node. **Adding a second node
  breaks it**, possibly silently — the staleness alert is what catches
  that.
- Plugin settings on the config PVC store the E2EE passphrase in plain
  text on the node's disk. Unavoidable for any client that can decrypt.

## Backups

See `kubernetes/apps/obsidian-vault-backup/` and the restore drill in
[`docs/obsidian-livesync-manual-steps.md`](../../../docs/obsidian-livesync-manual-steps.md).
````

- [ ] **Step 2: Append the backup sections to the runbook**

Add to the end of `docs/obsidian-livesync-manual-steps.md`, before the `## Ongoing` section:

````markdown
---

## Backup setup (spec 2)

### 14. Create the R2 bucket and API token

Cloudflare dashboard → **R2** → create a bucket for the vault backup.
Then **Manage R2 API Tokens** → create a token with Object Read & Write
scoped to that bucket only. Note the Account ID, Access Key ID and Secret
Access Key.

### 15. Fill in the backup secret

```bash
export SOPS_AGE_KEY_FILE=.age/key.txt
sops kubernetes/apps/obsidian-vault-backup/secret.yaml
```

Replace `<PASTE_R2_ACCOUNT_ID>`, `<PASTE_R2_BUCKET>`,
`<PASTE_R2_ACCESS_KEY_ID>` and `<PASTE_R2_SECRET_ACCESS_KEY>`.

`RESTIC_PASSWORD` is already generated. **Copy it into your password
manager now.** Lose every copy and the backup is permanently unreadable —
there is no recovery and no backdoor.

Consider adding a second password with `restic key add` once the
repository exists, so a single lost copy is not fatal.

### 16. Initialize the restic repository — once, by hand

This is deliberately not automated. A job allowed to run `restic init`
could silently create an empty repository after the real one became
unreachable, and report success.

From your laptop, with restic installed and the values from step 15
exported:

```bash
export RESTIC_REPOSITORY="s3:https://<ACCOUNT>.r2.cloudflarestorage.com/<BUCKET>"
export RESTIC_PASSWORD="<from the secret>"
export AWS_ACCESS_KEY_ID="<from the secret>"
export AWS_SECRET_ACCESS_KEY="<from the secret>"

restic init
restic snapshots    # expect an empty list, not an error
```

### 17. Restore drill — run it once, now

A backup that has never been restored from is a hypothesis.

```bash
restic snapshots
restic restore <snapshot-id> --target /tmp/restore-test
ls -la /tmp/restore-test/vault
diff -r /tmp/restore-test/vault <your current vault path>
```

Expect readable markdown and no meaningful diff. Then delete
`/tmp/restore-test` — it is an unencrypted copy of every note you own.

Repeat this drill occasionally. Do it at least once more after the first
`forget --prune` has run, since pruning is when repository corruption
would show up.
````

- [ ] **Step 3: Verify links resolve**

Run:
```bash
cd /Users/hazim/own/github/home-lab/kubernetes/apps/obsidian
ls ../../../docs/obsidian-livesync-manual-steps.md
cd /Users/hazim/own/github/home-lab
grep -c "Backup setup (spec 2)" docs/obsidian-livesync-manual-steps.md
```
Expected: the path prints, and `1`.

- [ ] **Step 4: Stage and report**

```bash
git add kubernetes/apps/obsidian/README.md \
        docs/obsidian-livesync-manual-steps.md
```

Suggested commit message (**the repo owner runs the commit**):
```
docs(obsidian): document vault materialization, backup setup and restore drill
```

---

## Out of scope for this plan

In the runbook, not here, because they cannot be repository changes:

- Creating the R2 bucket and API token.
- `restic init`.
- Configuring the LiveSync plugin inside the container (Task 3 is a human step).
- The restore drill.
- Copying the restic password into a password manager, and `restic key add`.

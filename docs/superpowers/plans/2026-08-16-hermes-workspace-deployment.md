# Hermes Workspace Deployment Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deploy `hermes-workspace` as a second, independent web/mobile PWA client attached to the existing `hermes-gateway` and `hermes-dashboard` services, without touching the already-working `hermes` or `hermes-webui` deployments.

**Architecture:** Single-container Deployment in the existing `hermes` namespace, pointed at `hermes-gateway`'s OpenAI-compatible API and `hermes-dashboard`'s config/session APIs over ClusterIP DNS. No agent source, no provider API keys duplicated — thin HTTP client only. Exposed via a new HTTPRoute at `hermes-workspace.${LOCAL_DOMAIN}`.

**Tech Stack:** Kubernetes raw manifests (Pattern A, `kubernetes/apps/hermes/`), Kustomize image-digest pinning, SOPS/age secret encryption — all matching patterns already in this directory.

**Spec:** `docs/superpowers/specs/2026-08-16-hermes-workspace-design.md`

## Global Constraints

- **No git operations.** Do not run `git add`, `git commit`, or `git push` at any point in this plan — leave all changes as uncommitted edits in the working tree.
- **No `kubectl apply`/`create`/`delete`/`patch` or any cluster-mutating command.** File edits only. Read-only `kubectl` (`get`, `describe`, `kustomize`) is fine for verification.
- **No overengineering.** Don't add a Flux Kustomization, Helm chart, or new namespace — this fits entirely inside the existing `kubernetes/apps/hermes/` directory and its single `kustomization.yaml`, same as `hermes-webui` did.
- **Follow current methods exactly** — file layout, secret pattern, HTTPRoute pattern, and kustomize image-pin pattern must match the existing `hermes`/`hermes-webui` files byte-for-byte in style (see spec's "Deployment pattern" section).
- Image: `ghcr.io/outsourc-e/hermes-workspace@sha256:bf0fd5e65c4ec45b7f772630946b60b1b4424b586eeba08ba3afa54da43990fa` — pin by digest, do not use `:latest` in the manifest itself.
- Namespace: `hermes` (existing, do not create a new one).

---

### Task 1: Workspace auth secret

**Files:**
- Create: `kubernetes/apps/hermes/workspace-auth-secret.yaml`

**Interfaces:**
- Produces: a Kubernetes Secret named `hermes-workspace-auth` in namespace `hermes`, with key `HERMES_PASSWORD`, consumed by Task 3's Deployment via `secretKeyRef`.

- [ ] **Step 1: Generate a strong random password**

```bash
openssl rand -base64 32
```

Copy the output — you'll paste it into the secret in the next step, then never need it again (it's not referenced anywhere else in this repo).

- [ ] **Step 2: Write the plaintext secret file**

```yaml
apiVersion: v1
kind: Secret
metadata:
    name: hermes-workspace-auth
    namespace: hermes
stringData:
    HERMES_PASSWORD: "<paste the generated password from Step 1 here>"
```

Save this to `kubernetes/apps/hermes/workspace-auth-secret.yaml`.

- [ ] **Step 3: Encrypt it with SOPS**

```bash
export SOPS_AGE_KEY_FILE=/Users/hazim/own/github/home-lab/.age/key.txt
sops --encrypt --in-place /Users/hazim/own/github/home-lab/kubernetes/apps/hermes/workspace-auth-secret.yaml
```

- [ ] **Step 4: Verify it's encrypted, not plaintext**

Run: `grep "ENC\[" /Users/hazim/own/github/home-lab/kubernetes/apps/hermes/workspace-auth-secret.yaml`
Expected: one match, on the `HERMES_PASSWORD:` line. If instead you see the plaintext password, SOPS failed — check `SOPS_AGE_KEY_FILE` points at the real key and re-run Step 3 before proceeding.

---

### Task 2: Workspace Deployment

**Files:**
- Create: `kubernetes/apps/hermes/workspace-deployment.yaml`

**Interfaces:**
- Consumes: `hermes-secrets/API_SERVER_KEY` (existing secret, already used by `webui-deployment.yaml` as `HERMES_WEBUI_GATEWAY_API_KEY`), `hermes-workspace-auth/HERMES_PASSWORD` (Task 1).
- Produces: a Deployment `hermes-workspace` with pod label `app: hermes-workspace`, container port 3000 — consumed by Task 3 (Service selector) and Task 4 (HTTPRoute backendRef).

- [ ] **Step 1: Write the Deployment manifest**

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: hermes-workspace
  namespace: hermes
  annotations:
    reloader.stakater.com/auto: "true"
spec:
  replicas: 1
  strategy:
    type: Recreate
  selector:
    matchLabels:
      app: hermes-workspace
  template:
    metadata:
      labels:
        app: hermes-workspace
    spec:
      automountServiceAccountToken: false
      containers:
      - name: workspace
        image: ghcr.io/outsourc-e/hermes-workspace@sha256:bf0fd5e65c4ec45b7f772630946b60b1b4424b586eeba08ba3afa54da43990fa
        imagePullPolicy: IfNotPresent
        env:
        - name: HOST
          value: "0.0.0.0"
        - name: PORT
          value: "3000"
        - name: HERMES_API_URL
          value: http://hermes-gateway.hermes.svc.cluster.local:8642
        - name: HERMES_DASHBOARD_URL
          value: http://hermes-dashboard.hermes.svc.cluster.local:9119
        - name: TRUST_PROXY
          value: "1"
        - name: VITE_HERMESWORLD_ENABLED
          value: "0"
        - name: HERMES_API_TOKEN
          valueFrom:
            secretKeyRef:
              name: hermes-secrets
              key: API_SERVER_KEY
        - name: HERMES_PASSWORD
          valueFrom:
            secretKeyRef:
              name: hermes-workspace-auth
              key: HERMES_PASSWORD
        ports:
        - containerPort: 3000
          name: workspace
        resources:
          requests:
            memory: 128Mi
            cpu: 50m
          limits:
            memory: 512Mi
            cpu: 500m
```

Save to `kubernetes/apps/hermes/workspace-deployment.yaml`.

- [ ] **Step 2: Verify it's valid YAML and matches the sibling deployment's structure**

Run: `python3 -c "import yaml; list(yaml.safe_load_all(open('/Users/hazim/own/github/home-lab/kubernetes/apps/hermes/workspace-deployment.yaml')))" && echo VALID`
Expected: `VALID` printed, no exception.

---

### Task 3: Service

**Files:**
- Modify: `kubernetes/apps/hermes/service.yaml` (append a fourth Service block — file currently has three: `hermes-gateway`, `hermes-dashboard`, `hermes-webui`)

**Interfaces:**
- Consumes: pod label `app: hermes-workspace` (Task 2).
- Produces: Service `hermes-workspace` on port 3000 — consumed by Task 4's HTTPRoute `backendRefs`.

- [ ] **Step 1: Append the new Service block**

Add this to the end of `kubernetes/apps/hermes/service.yaml`, separated by `---` from the existing `hermes-webui` block:

```yaml
---
apiVersion: v1
kind: Service
metadata:
  name: hermes-workspace
  namespace: hermes
spec:
  selector:
    app: hermes-workspace
  ports:
  - name: http
    port: 3000
    targetPort: 3000
    protocol: TCP
```

- [ ] **Step 2: Verify the file still parses as multiple documents**

Run: `python3 -c "import yaml; docs = list(yaml.safe_load_all(open('/Users/hazim/own/github/home-lab/kubernetes/apps/hermes/service.yaml'))); print(len(docs))"`
Expected: `4`

---

### Task 4: HTTPRoute

**Files:**
- Modify: `kubernetes/apps/hermes/httproute.yaml` (append a fourth HTTPRoute block — file currently has three: `hermes-dashboard`, `hermes-gateway`, `hermes-webui`)

**Interfaces:**
- Consumes: Service `hermes-workspace` port 3000 (Task 3).
- Produces: external hostname `hermes-workspace.${LOCAL_DOMAIN}` routed through `traefik-gateway`.

- [ ] **Step 1: Append the new HTTPRoute block**

Add this to the end of `kubernetes/apps/hermes/httproute.yaml`, separated by `---` from the existing `hermes-webui` block:

```yaml
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: hermes-workspace
  namespace: hermes
  annotations:
    gatus.home-operations.com/enabled: "true"
    gatus.home-operations.com/endpoint: |
      url: "http://hermes-workspace.hermes.svc.cluster.local:3000"
      interval: 60s
      conditions:
        - "[STATUS] == 200 || [STATUS] == 302"
spec:
  parentRefs:
  - name: traefik-gateway
    namespace: traefik
    sectionName: websecure
  hostnames:
  - "hermes-workspace.${LOCAL_DOMAIN}"
  rules:
  - matches:
    - path:
        type: PathPrefix
        value: /
    backendRefs:
    - name: hermes-workspace
      port: 3000
```

- [ ] **Step 2: Verify the file still parses as multiple documents**

Run: `python3 -c "import yaml; docs = list(yaml.safe_load_all(open('/Users/hazim/own/github/home-lab/kubernetes/apps/hermes/httproute.yaml'))); print(len(docs))"`
Expected: `4`

---

### Task 5: Wire into kustomization.yaml

**Files:**
- Modify: `kubernetes/apps/hermes/kustomization.yaml`

**Interfaces:**
- Consumes: `workspace-auth-secret.yaml` (Task 1), `workspace-deployment.yaml` (Task 2).

- [ ] **Step 1: Add the two new files to `resources`**

In `kubernetes/apps/hermes/kustomization.yaml`, add `workspace-auth-secret.yaml` and `workspace-deployment.yaml` to the `resources` list (`service.yaml` and `httproute.yaml` are already listed and don't need re-adding since they were modified, not created):

```yaml
resources:
  - namespace.yaml
  - pvc.yaml
  - pull-secret.yaml
  - configmap.yaml
  - secret.yaml
  - dashboard-internal-auth-secret.yaml
  - webui-auth-secret.yaml
  - workspace-auth-secret.yaml
  - deployment.yaml
  - webui-deployment.yaml
  - workspace-deployment.yaml
  - service.yaml
  - httproute.yaml
```

- [ ] **Step 2: Render the full kustomization and check for errors**

Run: `cd /Users/hazim/own/github/home-lab && kubectl kustomize kubernetes/apps/hermes > /dev/null && echo RENDER_OK`
Expected: `RENDER_OK`, no errors.

- [ ] **Step 3: Verify the workspace Deployment renders with the correct pinned image**

Run: `cd /Users/hazim/own/github/home-lab && kubectl kustomize kubernetes/apps/hermes | grep -A2 "name: hermes-workspace$" | grep image`
Expected: `image: ghcr.io/outsourc-e/hermes-workspace@sha256:bf0fd5e65c4ec45b7f772630946b60b1b4424b586eeba08ba3afa54da43990fa`

- [ ] **Step 4: Verify the Secret decrypts correctly under SOPS**

Run: `cd /Users/hazim/own/github/home-lab && SOPS_AGE_KEY_FILE=.age/key.txt sops -d kubernetes/apps/hermes/workspace-auth-secret.yaml | grep HERMES_PASSWORD`
Expected: a line showing `HERMES_PASSWORD: <the real password>` — confirms the secret round-trips through SOPS correctly (this repo's `apps` Flux Kustomization decrypts the same way at deploy time).

---

## Self-Review Notes

- **Spec coverage**: image provenance/pinning → Task 2 Step 1; HermesWorld disabled → Task 2 Step 1 (`VITE_HERMESWORLD_ENABLED=0`); gateway/dashboard connection → Task 2 Step 1; auth secret → Task 1; TRUST_PROXY → Task 2 Step 1; health check condition → Task 4 Step 1. All spec sections covered.
- **No git/apply operations**: confirmed no task contains `git commit`, `git push`, or any `kubectl` verb beyond `get`/`kustomize`/read-only `sops -d`.
- **Type/name consistency**: `hermes-workspace` used consistently as Deployment name, pod label, Service name, and HTTPRoute backendRef across Tasks 2–4. Port `3000` consistent across Task 2 (containerPort), Task 3 (Service port/targetPort), Task 4 (backendRef port).

## After this plan

This only creates files — nothing is committed, pushed, or applied to the cluster (per Global Constraints). Once you review the diff, committing/pushing is a manual step outside this plan, same as every other change this session.

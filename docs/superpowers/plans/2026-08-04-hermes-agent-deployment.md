# Hermes Agent Deployment Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deploy NousResearch's Hermes Agent (self-hosted AI agent, DeepSeek-backed, Slack + WhatsApp connected) into the k3s home lab via GitOps, using a self-built container image rather than any prebuilt/third-party one.

**Architecture:** A GitHub Actions workflow in the separate `docker-images` repo builds `ghcr.io/hazim1093/hermes-agent` — an unmodified build of the official `NousResearch/hermes-agent` source at a pinned commit — and pushes it privately to GHCR. The `home-lab` repo's `kubernetes/apps/hermes/` (Pattern A raw manifests, Flux-managed) deploys that image as a single Deployment: an `install-tools` init container that installs `git`/`curl`/`jq`/`kubectl` once into the persistent PVC, then two main containers (`gateway`, `dashboard`) sharing that same PVC, fronted by two BasicAuth/key-protected HTTPRoutes.

**Tech Stack:** k3s, Flux CD, Kustomize, SOPS+age, Traefik (Gateway API + CRD Middleware), GitHub Actions, Docker Buildx, GHCR.

## Global Constraints

- Never use `docker.io/nousresearch/hermes-agent` or any other unverified prebuilt image — build from source only. (See spec: image provenance.)
- Build from a **pinned commit SHA** of `NousResearch/hermes-agent`, never `main`.
- All hostnames use `${LOCAL_DOMAIN}` (Flux `postBuild.substituteFrom` on the `apps` Kustomization), never a hardcoded `.lab` string.
- All Kubernetes Secrets are SOPS-encrypted in place per `.sops.yaml` (`encrypted_regex: ^(data|stringData)$`), following the existing `screener-secrets` / `ghcr-pull-secret` pattern exactly.
- Namespace name: `hermes`. Component/app name prefix: `hermes-*` for Services/Deployments/HTTPRoutes.
- GHCR repo `hazim1093/hermes-agent` must be private; pulled via `ghcr-pull-secret` imagePullSecret, same as `screener`.
- PVC uses `storageClassName: local-path`, `ReadWriteOnce`.
- Dashboard must never be exposed without BasicAuth in front of it (spec: upstream explicitly warns it holds API keys).

---

### Task 1: Build-and-push workflow for hermes-agent image (unmodified upstream)

**Files:**
- Create: `~/own/github/docker-images/.github/workflows/hermes-agent.yml`

**Interfaces:**
- Produces: `ghcr.io/hazim1093/hermes-agent:<UPSTREAM_SHA>` and `:latest`, a private GHCR image — a faithful, unmodified build of upstream's own `Dockerfile`. No tooling baked in; that's handled by an init container in Task 5.

- [ ] **Step 1: Find the current head commit of NousResearch/hermes-agent to pin**

Run:
```bash
git ls-remote https://github.com/NousResearch/hermes-agent HEAD
```
Record the 40-char SHA from the output — this is `<UPSTREAM_SHA>` for every step below.

- [ ] **Step 2: Write the workflow file**

Create `~/own/github/docker-images/.github/workflows/hermes-agent.yml`:

```yaml
name: Build hermes-agent image

on:
  workflow_dispatch:
  push:
    paths:
      - ".github/workflows/hermes-agent.yml"

env:
  IMAGE: ghcr.io/hazim1093/hermes-agent
  # Pinned commit of https://github.com/NousResearch/hermes-agent.
  # Bump deliberately — never track `main` — and re-run this workflow
  # manually (workflow_dispatch) after bumping.
  UPSTREAM_SHA: "<UPSTREAM_SHA>"

jobs:
  build:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      packages: write
    steps:
      - name: Checkout upstream hermes-agent source
        uses: actions/checkout@v4
        with:
          repository: NousResearch/hermes-agent
          ref: ${{ env.UPSTREAM_SHA }}
          path: upstream

      - name: Set up Docker Buildx
        uses: docker/setup-buildx-action@v3

      - name: Log in to GHCR
        uses: docker/login-action@v3
        with:
          registry: ghcr.io
          username: ${{ github.actor }}
          password: ${{ secrets.GITHUB_TOKEN }}

      - name: Build and push
        uses: docker/build-push-action@v6
        with:
          context: upstream
          push: true
          tags: |
            ${{ env.IMAGE }}:${{ env.UPSTREAM_SHA }}
            ${{ env.IMAGE }}:latest
```

Replace `<UPSTREAM_SHA>` in the file with the actual SHA recorded in Step 1.

- [ ] **Step 3: Validate the workflow YAML parses**

Run:
```bash
cd ~/own/github/docker-images && python3 -c "import yaml; yaml.safe_load(open('.github/workflows/hermes-agent.yml'))" && echo "valid YAML"
```
Expected: `valid YAML`

- [ ] **Step 4: Commit and push**

```bash
cd ~/own/github/docker-images
git add .github/workflows/hermes-agent.yml
git commit -m "Add build workflow for hermes-agent, pinned to upstream <UPSTREAM_SHA>"
git push
```

- [ ] **Step 5: Run the workflow and confirm the image is pushed**

```bash
gh workflow run hermes-agent.yml --repo hazim1093/docker-images
gh run watch --repo hazim1093/docker-images
```
Expected: run completes with conclusion `success`.

- [ ] **Step 6: Confirm the image has apt available (needed by Task 5's init container)**

```bash
echo "<GHCR_READ_PACKAGES_PAT>" | docker login ghcr.io -u hazim1093 --password-stdin
docker run --rm --user root --entrypoint sh ghcr.io/hazim1093/hermes-agent:<UPSTREAM_SHA> -c "apt-get --version && ldd --version | head -1"
```
(Run this from your own machine, not inside the workflow — substitute a real PAT with `read:packages` scope.) Expected: both print version output — confirms the image is Debian/apt-based, which Task 5's `install-tools` init container assumes.

- [ ] **Step 7: Make the GHCR package private**

The first push creates the package as public by default. Go to `https://github.com/users/hazim1093/packages/container/hermes-agent/settings`, set visibility to **Private**, and link it to the `docker-images` repository (Danger Zone → "Manage Actions access" / "Connect Repository") so a future `ghcr-pull-secret` (Task 3) can authenticate against it with a PAT scoped to `read:packages`.

---

### Task 2: Investigate exact ports and CLI invocation from the pinned source

This is a research task — its output (port numbers, confirmed CLI args) feeds directly into Task 5's Deployment manifest. Do not guess these values; the design doc explicitly flagged them as unconfirmed.

**Files:** none created — findings are recorded as a comment block referenced in Task 5.

- [ ] **Step 1: Shallow-clone the pinned commit locally**

```bash
git clone --depth 1 --branch <UPSTREAM_SHA> https://github.com/NousResearch/hermes-agent /tmp/hermes-agent-src 2>/dev/null || \
  (git clone https://github.com/NousResearch/hermes-agent /tmp/hermes-agent-src && cd /tmp/hermes-agent-src && git checkout <UPSTREAM_SHA>)
```

- [ ] **Step 2: Grep for the gateway and dashboard default ports**

```bash
cd /tmp/hermes-agent-src
grep -rniE "8642|9119|GATEWAY_PORT|DASHBOARD_PORT|API_SERVER_PORT" --include="*.py" --include="*.yaml" --include="*.yml" --include="*.md" . | grep -vi node_modules
```
Record the actual default gateway port and dashboard port from the output (fall back to 8642/9119 only if nothing more specific turns up — but confirm against this grep rather than assuming).

- [ ] **Step 3: Confirm CLI subcommands and API-server env var names**

```bash
grep -rniE "API_SERVER_HOST|API_SERVER_KEY|def (run|dashboard)|add_parser" --include="*.py" . | grep -vi node_modules | head -50
```
Confirm: the `gateway run` and `dashboard --host ... --no-open` invocations from the upstream `docker-compose.yml` (already known from the design doc) still match the CLI in this commit, and that `API_SERVER_HOST` / `API_SERVER_KEY` are the correct env var names for enabling the API server externally.

- [ ] **Step 4: Record findings**

Write the confirmed gateway port, dashboard port, and CLI args as a short note — these three values (`<GATEWAY_PORT>`, `<DASHBOARD_PORT>`, confirmed CLI args) are consumed verbatim by Task 5.

---

### Task 3: Namespace, PVC, and pull secret

**Files:**
- Create: `kubernetes/apps/hermes/namespace.yaml`
- Create: `kubernetes/apps/hermes/pvc.yaml`
- Create: `kubernetes/apps/hermes/pull-secret.yaml`

**Interfaces:**
- Produces: namespace `hermes`; PVC `hermes-data` (consumed by Task 5's Deployment); Secret `ghcr-pull-secret` (consumed by Task 5's `imagePullSecrets`).

- [ ] **Step 1: Write the namespace**

`kubernetes/apps/hermes/namespace.yaml`:
```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: hermes
```

- [ ] **Step 2: Write the PVC**

`kubernetes/apps/hermes/pvc.yaml`:
```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: hermes-data
  namespace: hermes
spec:
  accessModes:
    - ReadWriteOnce
  resources:
    requests:
      storage: 5Gi
  storageClassName: local-path
```

- [ ] **Step 3: Generate a GHCR pull-secret dockerconfigjson**

Create a GitHub PAT with `read:packages` scope (classic token or fine-grained with Packages: read), then:
```bash
kubectl create secret docker-registry ghcr-pull-secret \
  --namespace=hermes \
  --docker-server=ghcr.io \
  --docker-username=hazim1093 \
  --docker-password=<GHCR_READ_PACKAGES_PAT> \
  --dry-run=client -o yaml > kubernetes/apps/hermes/pull-secret.yaml
```
This produces a `stringData`-less `data`-based Secret (base64, not encrypted yet).

- [ ] **Step 4: Encrypt it with SOPS**

```bash
export SOPS_AGE_KEY_FILE=.age/key.txt
sops --encrypt --in-place kubernetes/apps/hermes/pull-secret.yaml
```

- [ ] **Step 5: Validate the manifests parse and match expected kinds**

```bash
python3 -c "
import yaml
for f in ['kubernetes/apps/hermes/namespace.yaml', 'kubernetes/apps/hermes/pvc.yaml', 'kubernetes/apps/hermes/pull-secret.yaml']:
    docs = list(yaml.safe_load_all(open(f)))
    print(f, [d.get('kind') for d in docs])
"
```
Expected output: `namespace.yaml ['Namespace']`, `pvc.yaml ['PersistentVolumeClaim']`, `pull-secret.yaml ['Secret']`

- [ ] **Step 6: Commit**

```bash
git add kubernetes/apps/hermes/namespace.yaml kubernetes/apps/hermes/pvc.yaml kubernetes/apps/hermes/pull-secret.yaml
git commit -m "Add hermes namespace, PVC, and GHCR pull secret"
```

---

### Task 4: Application secrets, config, and dashboard BasicAuth

**Files:**
- Create: `kubernetes/apps/hermes/secret.yaml`
- Create: `kubernetes/apps/hermes/configmap.yaml`
- Create: `kubernetes/apps/hermes/dashboard-auth-secret.yaml`
- Create: `kubernetes/apps/hermes/middleware.yaml`

**Interfaces:**
- Produces: Secret `hermes-secrets` (keys: `OPENAI_API_KEY`, `API_SERVER_KEY`, `SLACK_BOT_TOKEN`, `SLACK_ALLOWED_USERS`, `WHATSAPP_ALLOWED_USERS`), ConfigMap `hermes-config` (keys: `OPENAI_BASE_URL`, `API_SERVER_HOST`, `HERMES_UID`, `HERMES_GID`), Secret `hermes-dashboard-auth` (key: `users`), Middleware `hermes-basic-auth` — all consumed by Task 5 (Deployment envFrom) and Task 6 (HTTPRoute filter).

- [ ] **Step 1: Write the ConfigMap (non-secret values)**

`kubernetes/apps/hermes/configmap.yaml`:
```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: hermes-config
  namespace: hermes
data:
  OPENAI_BASE_URL: "https://api.deepseek.com/v1"
  API_SERVER_HOST: "0.0.0.0"
  HERMES_UID: "10000"
  HERMES_GID: "10000"
```

- [ ] **Step 2: Write the secrets file with placeholder values**

`kubernetes/apps/hermes/secret.yaml`:
```yaml
apiVersion: v1
kind: Secret
metadata:
  name: hermes-secrets
  namespace: hermes
stringData:
  OPENAI_API_KEY: "REPLACE_WITH_DEEPSEEK_API_KEY"
  API_SERVER_KEY: "REPLACE_WITH_RANDOM_TOKEN"
  SLACK_BOT_TOKEN: "REPLACE_WITH_SLACK_BOT_TOKEN"
  SLACK_ALLOWED_USERS: "REPLACE_WITH_COMMA_SEPARATED_SLACK_USER_IDS"
  WHATSAPP_ALLOWED_USERS: "REPLACE_WITH_COMMA_SEPARATED_PHONE_NUMBERS"
```
Generate a real value for `API_SERVER_KEY` with `openssl rand -hex 32`. Fill `OPENAI_API_KEY` from your DeepSeek account, `SLACK_BOT_TOKEN` from the Slack app you create (`https://api.slack.com/apps` → OAuth & Permissions → Bot Token), and the allow-list values from your own Slack user ID / phone number. Do not commit the placeholder text — replace it before the SOPS step below.

- [ ] **Step 3: Generate the dashboard BasicAuth secret**

Traefik's `basicAuth` Middleware reads a `users` key containing htpasswd-format lines.
```bash
htpasswd -nbB hermes '<CHOOSE_A_PASSWORD>' > /tmp/hermes-htpasswd
cat > kubernetes/apps/hermes/dashboard-auth-secret.yaml <<'EOF'
apiVersion: v1
kind: Secret
metadata:
  name: hermes-dashboard-auth
  namespace: hermes
stringData:
  users: |
    PASTE_HTPASSWD_LINE_HERE
EOF
```
Replace `PASTE_HTPASSWD_LINE_HERE` with the contents of `/tmp/hermes-htpasswd`, then `rm /tmp/hermes-htpasswd`.

- [ ] **Step 4: Write the Traefik BasicAuth Middleware**

`kubernetes/apps/hermes/middleware.yaml`:
```yaml
apiVersion: traefik.io/v1alpha1
kind: Middleware
metadata:
  name: hermes-basic-auth
  namespace: hermes
spec:
  basicAuth:
    secret: hermes-dashboard-auth
```

- [ ] **Step 5: Encrypt both secrets with SOPS**

```bash
export SOPS_AGE_KEY_FILE=.age/key.txt
sops --encrypt --in-place kubernetes/apps/hermes/secret.yaml
sops --encrypt --in-place kubernetes/apps/hermes/dashboard-auth-secret.yaml
```

- [ ] **Step 6: Validate all four manifests parse**

```bash
python3 -c "
import yaml
for f in ['kubernetes/apps/hermes/configmap.yaml', 'kubernetes/apps/hermes/secret.yaml', 'kubernetes/apps/hermes/dashboard-auth-secret.yaml', 'kubernetes/apps/hermes/middleware.yaml']:
    docs = list(yaml.safe_load_all(open(f)))
    print(f, [d.get('kind') for d in docs])
"
```
Expected: `configmap.yaml ['ConfigMap']`, `secret.yaml ['Secret']`, `dashboard-auth-secret.yaml ['Secret']`, `middleware.yaml ['Middleware']`

- [ ] **Step 7: Commit**

```bash
git add kubernetes/apps/hermes/configmap.yaml kubernetes/apps/hermes/secret.yaml kubernetes/apps/hermes/dashboard-auth-secret.yaml kubernetes/apps/hermes/middleware.yaml
git commit -m "Add hermes secrets, config, and dashboard BasicAuth middleware"
```

---

### Task 5: Deployment (with tools init container) and Services

**Files:**
- Create: `kubernetes/apps/hermes/deployment.yaml`
- Create: `kubernetes/apps/hermes/service.yaml`

**Interfaces:**
- Consumes: PVC `hermes-data` (Task 3), Secret `ghcr-pull-secret` (Task 3), Secret `hermes-secrets` + ConfigMap `hermes-config` (Task 4), `<GATEWAY_PORT>` / `<DASHBOARD_PORT>` (Task 2).
- Produces: Deployment `hermes` (init container `install-tools`, containers `gateway`, `dashboard`), Services `hermes-gateway` and `hermes-dashboard` — consumed by Task 6's HTTPRoutes.

- [ ] **Step 1: Write the Deployment**

`kubernetes/apps/hermes/deployment.yaml` — substitute `<GATEWAY_PORT>`, `<DASHBOARD_PORT>`, and the image tag with the values confirmed in Task 1/2. The `install-tools` init container installs `git`, `curl`, `jq`, and a static `kubectl` into `/opt/data/tools/` once (guarded by a marker file, so restarts are a no-op), `chown`s the result to `10000:10000` (matching `HERMES_UID`/`HERMES_GID`), and the main containers prepend that directory to `PATH`/`LD_LIBRARY_PATH` via a shell wrapper around their normal `args`:

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: hermes
  namespace: hermes
  annotations:
    reloader.stakater.com/auto: "true"
spec:
  replicas: 1
  strategy:
    type: Recreate
  selector:
    matchLabels:
      app: hermes
  template:
    metadata:
      labels:
        app: hermes
    spec:
      imagePullSecrets:
      - name: ghcr-pull-secret
      initContainers:
      - name: install-tools
        image: ghcr.io/hazim1093/hermes-agent:<UPSTREAM_SHA>
        imagePullPolicy: IfNotPresent
        securityContext:
          runAsUser: 0
        volumeMounts:
        - name: data
          mountPath: /opt/data
        command: ["bash", "-c"]
        args:
        - |
          set -euo pipefail
          MARKER=/opt/data/tools/.installed
          if [ -f "$MARKER" ]; then
            echo "tools already installed, skipping"
            exit 0
          fi
          mkdir -p /opt/data/tools/bin /opt/data/tools/lib
          apt-get update
          apt-get install -y --no-install-recommends git curl jq ca-certificates

          KUBECTL_VERSION="$(curl -fsSL https://dl.k8s.io/release/stable.txt)"
          curl -fsSL -o /opt/data/tools/bin/kubectl \
            "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/amd64/kubectl"
          chmod +x /opt/data/tools/bin/kubectl

          for bin in git curl jq; do
            src="$(command -v "$bin")"
            cp "$src" /opt/data/tools/bin/
            ldd "$src" 2>/dev/null | awk '{print $3}' | grep '^/' | while read -r lib; do
              mkdir -p "/opt/data/tools/lib$(dirname "$lib" | sed 's|^/usr||')"
              cp -n "$lib" "/opt/data/tools/lib$(dirname "$lib" | sed 's|^/usr||')/" 2>/dev/null || true
            done
          done

          chown -R 10000:10000 /opt/data/tools
          touch "$MARKER"
          echo "tools installed"
      containers:
      - name: gateway
        image: ghcr.io/hazim1093/hermes-agent:<UPSTREAM_SHA>
        imagePullPolicy: IfNotPresent
        command: ["sh", "-c"]
        args:
        - 'export PATH="/opt/data/tools/bin:$PATH" LD_LIBRARY_PATH="/opt/data/tools/lib:${LD_LIBRARY_PATH:-}"; exec gateway run'
        envFrom:
        - secretRef:
            name: hermes-secrets
        - configMapRef:
            name: hermes-config
        ports:
        - containerPort: <GATEWAY_PORT>
          name: gateway
        volumeMounts:
        - name: data
          mountPath: /opt/data
        resources:
          requests:
            memory: 256Mi
            cpu: 100m
          limits:
            memory: 1Gi
            cpu: 1000m
      - name: dashboard
        image: ghcr.io/hazim1093/hermes-agent:<UPSTREAM_SHA>
        imagePullPolicy: IfNotPresent
        command: ["sh", "-c"]
        args:
        - 'export PATH="/opt/data/tools/bin:$PATH" LD_LIBRARY_PATH="/opt/data/tools/lib:${LD_LIBRARY_PATH:-}"; exec dashboard --host 0.0.0.0 --no-open'
        envFrom:
        - secretRef:
            name: hermes-secrets
        - configMapRef:
            name: hermes-config
        ports:
        - containerPort: <DASHBOARD_PORT>
          name: dashboard
        volumeMounts:
        - name: data
          mountPath: /opt/data
        resources:
          requests:
            memory: 128Mi
            cpu: 50m
          limits:
            memory: 512Mi
            cpu: 500m
      volumes:
      - name: data
        persistentVolumeClaim:
          claimName: hermes-data
```

Note: the `ldd`-based library copy in `install-tools` is a best-effort dependency snapshot — if a future Debian base image update changes library paths/versions, delete the marker file (`kubectl exec -n hermes deploy/hermes -c gateway -- rm /opt/data/tools/.installed`) and restart the pod to force a clean reinstall.

- [ ] **Step 2: Write the Services**

`kubernetes/apps/hermes/service.yaml` — substitute the same ports:

```yaml
apiVersion: v1
kind: Service
metadata:
  name: hermes-gateway
  namespace: hermes
spec:
  selector:
    app: hermes
  ports:
  - name: http
    port: <GATEWAY_PORT>
    targetPort: <GATEWAY_PORT>
    protocol: TCP
---
apiVersion: v1
kind: Service
metadata:
  name: hermes-dashboard
  namespace: hermes
spec:
  selector:
    app: hermes
  ports:
  - name: http
    port: <DASHBOARD_PORT>
    targetPort: <DASHBOARD_PORT>
    protocol: TCP
```

- [ ] **Step 3: Validate manifests parse and required fields are present**

```bash
python3 -c "
import yaml
docs = list(yaml.safe_load_all(open('kubernetes/apps/hermes/deployment.yaml')))
assert docs[0]['kind'] == 'Deployment'
pod_spec = docs[0]['spec']['template']['spec']
containers = pod_spec['containers']
init_containers = pod_spec['initContainers']
assert {c['name'] for c in containers} == {'gateway', 'dashboard'}
assert {c['name'] for c in init_containers} == {'install-tools'}
assert pod_spec['volumes'][0]['persistentVolumeClaim']['claimName'] == 'hermes-data'
print('deployment.yaml OK:', [c['name'] for c in init_containers], [c['name'] for c in containers])

docs = list(yaml.safe_load_all(open('kubernetes/apps/hermes/service.yaml')))
assert {d['metadata']['name'] for d in docs} == {'hermes-gateway', 'hermes-dashboard'}
print('service.yaml OK:', [d['metadata']['name'] for d in docs])
"
```
Expected: both print statements succeed with no `AssertionError`.

- [ ] **Step 4: Commit**

```bash
git add kubernetes/apps/hermes/deployment.yaml kubernetes/apps/hermes/service.yaml
git commit -m "Add hermes Deployment (gateway+dashboard) and Services"
```

---

### Task 6: HTTPRoutes, kustomization wiring, and deploy

**Files:**
- Create: `kubernetes/apps/hermes/httproute.yaml`
- Create: `kubernetes/apps/hermes/kustomization.yaml`
- Modify: `kubernetes/apps/kustomization.yaml`

**Interfaces:**
- Consumes: Services `hermes-gateway`/`hermes-dashboard` (Task 5), Middleware `hermes-basic-auth` (Task 4), all files from Tasks 3-5 (listed in this task's `kustomization.yaml`).

- [ ] **Step 1: Write the HTTPRoutes**

`kubernetes/apps/hermes/httproute.yaml` — substitute `<DASHBOARD_PORT>` / `<GATEWAY_PORT>`:

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: hermes-dashboard
  namespace: hermes
  annotations:
    gatus.home-operations.com/enabled: "true"
    gatus.home-operations.com/endpoint: |
      url: "http://hermes-dashboard.hermes.svc.cluster.local:<DASHBOARD_PORT>"
      interval: 60s
      conditions:
        - "[STATUS] == 200"
spec:
  parentRefs:
  - name: traefik-gateway
    namespace: traefik
    sectionName: websecure
  hostnames:
  - "hermes.${LOCAL_DOMAIN}"
  rules:
  - matches:
    - path:
        type: PathPrefix
        value: /
    filters:
    - type: ExtensionRef
      extensionRef:
        group: traefik.io
        kind: Middleware
        name: hermes-basic-auth
    backendRefs:
    - name: hermes-dashboard
      port: <DASHBOARD_PORT>
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: hermes-gateway
  namespace: hermes
  annotations:
    gatus.home-operations.com/enabled: "true"
    gatus.home-operations.com/endpoint: |
      url: "http://hermes-gateway.hermes.svc.cluster.local:<GATEWAY_PORT>"
      interval: 60s
      conditions:
        - "[STATUS] == 200"
spec:
  parentRefs:
  - name: traefik-gateway
    namespace: traefik
    sectionName: websecure
  hostnames:
  - "hermes-api.${LOCAL_DOMAIN}"
  rules:
  - matches:
    - path:
        type: PathPrefix
        value: /
    backendRefs:
    - name: hermes-gateway
      port: <GATEWAY_PORT>
```

- [ ] **Step 2: Write the component kustomization**

`kubernetes/apps/hermes/kustomization.yaml`:
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - namespace.yaml
  - pvc.yaml
  - pull-secret.yaml
  - configmap.yaml
  - secret.yaml
  - dashboard-auth-secret.yaml
  - middleware.yaml
  - deployment.yaml
  - service.yaml
  - httproute.yaml
```

- [ ] **Step 3: Add hermes to the top-level apps kustomization**

Read `kubernetes/apps/kustomization.yaml` first, then add `hermes` to its `resources` list (alongside the existing `screener` entry) using the Edit tool.

- [ ] **Step 4: Validate the full kustomization renders**

```bash
kustomize build kubernetes/apps/hermes | python3 -c "import sys, yaml; docs = list(yaml.safe_load_all(sys.stdin)); print(len(docs), 'documents rendered'); print([d['kind'] for d in docs])"
```
Expected: 13 documents rendered, kinds include `Namespace, PersistentVolumeClaim, Secret, ConfigMap, Secret, Secret, Middleware, Deployment, Service, Service, HTTPRoute, HTTPRoute` (order may vary; 13 because `service.yaml` and `httproute.yaml` each contain two `---`-separated documents).

Note: this only validates structure — SOPS-encrypted `stringData` fields render as ciphertext blobs here, which is expected; Flux decrypts them at apply time in-cluster, not via local `kustomize build`.

- [ ] **Step 5: Commit and push**

```bash
git add kubernetes/apps/hermes/httproute.yaml kubernetes/apps/hermes/kustomization.yaml kubernetes/apps/kustomization.yaml
git commit -m "Wire up hermes app: HTTPRoutes and kustomization"
git push
```

- [ ] **Step 6: Watch Flux reconcile**

```bash
flux reconcile kustomization apps --with-source
flux get kustomizations apps
kubectl get pods -n hermes -w
```
Expected: `apps` Kustomization shows `Ready: True`; `hermes` pod reaches `2/2 Running`.

---

### Task 7: WhatsApp pairing and end-to-end verification

**Files:** none — operational/manual task.

- [ ] **Step 1: Pair WhatsApp via QR code**

```bash
kubectl logs -n hermes deploy/hermes -c gateway -f
```
Watch for the QR code / pairing prompt on gateway startup (WhatsApp integration triggers this automatically once `WHATSAPP_ALLOWED_USERS` is set). If pairing instead requires an interactive command, run:
```bash
kubectl exec -it -n hermes deploy/hermes -c gateway -- hermes whatsapp login
```
(exact subcommand confirmed from `hermes-agent --help` output inside the container if the above doesn't trigger it). Scan the QR from your phone's WhatsApp → Linked Devices.

- [ ] **Step 2: Confirm the pairing session persisted**

```bash
kubectl delete pod -n hermes -l app=hermes
kubectl get pods -n hermes -w
kubectl logs -n hermes deploy/hermes -c gateway | grep -i whatsapp
```
Expected: after the pod restarts, WhatsApp reconnects using the stored session on the PVC — no new QR prompt appears.

- [ ] **Step 3: Send a Slack test message**

DM the Hermes Slack bot a simple question. Expected: a DeepSeek-generated response arrives within a few seconds.

- [ ] **Step 4: Send a WhatsApp test message**

Message the paired WhatsApp number. Expected: a DeepSeek-generated response arrives.

- [ ] **Step 5: Verify the dashboard is reachable and BasicAuth-protected**

```bash
curl -sk -o /dev/null -w "%{http_code}\n" "https://hermes.${LOCAL_DOMAIN}/"
```
Expected: `401` (BasicAuth challenge) without credentials. Then open `https://hermes.${LOCAL_DOMAIN}` in a browser, enter the credentials from Task 4 Step 3, confirm the dashboard loads.

- [ ] **Step 6: Verify the gateway API works with API_SERVER_KEY**

```bash
curl -sk https://hermes-api.${LOCAL_DOMAIN}/v1/chat/completions \
  -H "Authorization: Bearer <API_SERVER_KEY>" \
  -H "Content-Type: application/json" \
  -d '{"model": "hermes", "messages": [{"role": "user", "content": "say hi"}]}'
```
Expected: a JSON completion response, not a 401/403.

- [ ] **Step 7: Confirm Gatus picks up both endpoints**

Open `https://gatus.${LOCAL_DOMAIN}` and confirm `hermes-dashboard` and `hermes-gateway` both appear and show healthy (green).

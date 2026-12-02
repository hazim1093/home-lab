# Inbox Zero Deployment Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deploy Inbox Zero (https://github.com/elie222/inbox-zero) on the home lab K3s cluster via Flux GitOps using the official Helm chart, with bundled PostgreSQL + Redis and OpenRouter as the LLM provider.

**Architecture:** A Flux `GitRepository` source points to the upstream inbox-zero GitHub repo, which Flux uses to pull the official Helm chart. A `HelmRelease` in the `inbox-zero` namespace configures the chart with bundled Postgres/Redis (home-lab appropriate), and all secrets are SOPS-encrypted with the existing age key. The app is exposed via a Traefik `HTTPRoute` at `inboxzero.${LOCAL_DOMAIN}` using the same Gateway API pattern as every other component.

**Tech Stack:** Flux CD (GitRepository + HelmRelease + Kustomization), Helm chart `./charts/inbox-zero` from `github.com/elie222/inbox-zero`, SOPS/age encryption, Traefik Gateway API (HTTPRoute), Kustomize variable substitution (`${LOCAL_DOMAIN}` from `domain-config` Secret), OpenRouter API.

## Global Constraints

- Follow the exact manifest style of existing components (e.g., `home-assistant`): `kustomize.toolkit.fluxcd.io/v1`, `helm.toolkit.fluxcd.io/v2`, `source.toolkit.fluxcd.io/v1`
- All secrets committed to git MUST be SOPS-encrypted with the existing age key: `age1s84t0ws8cpp8ujf8mny373gg63g9d52fezrdwe24jdfe4d309pwqvawpcu`
- Encrypt with: `export SOPS_AGE_KEY_FILE=.age/key.txt && sops --encrypt --in-place <file>`
- `${LOCAL_DOMAIN}` substitution is resolved by Flux `postBuild.substituteFrom` referencing the `domain-config` Secret in `flux-system` — never hardcode the domain
- Flux app Kustomizations use `sourceRef.kind: GitRepository, name: flux-system` (the home-lab repo)
- HelmRelease chart sourceRef uses `kind: GitRepository, name: inbox-zero` (the upstream inbox-zero repo)
- Namespace == component name: `inbox-zero`
- Hostname convention: `inboxzero.${LOCAL_DOMAIN}` (no hyphen in subdomain)
- Available MetalLB IPs: `192.168.0.204-210` (not needed here — HTTPRoute via Traefik at 192.168.0.200)

---

## File Map

| File | Action | Purpose |
|------|--------|---------|
| `kubernetes/components/flux-system/repos/inbox-zero.yaml` | Create | GitRepository source pointing to upstream inbox-zero GitHub repo |
| `kubernetes/components/flux-system/repos/kustomization.yaml` | Modify | Add `inbox-zero.yaml` to resources list |
| `kubernetes/components/inbox-zero/namespace.yaml` | Create | `inbox-zero` namespace |
| `kubernetes/components/inbox-zero/secret.yaml` | Create | All secrets (SOPS-encrypted before commit) |
| `kubernetes/components/inbox-zero/helmrelease.yaml` | Create | HelmRelease with bundled Postgres/Redis, existingSecret, valuesFrom |
| `kubernetes/components/inbox-zero/httproute.yaml` | Create | HTTPRoute at `inboxzero.${LOCAL_DOMAIN}` |
| `kubernetes/components/inbox-zero/kustomization.yaml` | Create | Kustomize resource list for the component |
| `kubernetes/components/flux-system/apps/inbox-zero.yaml` | Create | Flux Kustomization — deploys the component, enables SOPS + postBuild |
| `kubernetes/components/flux-system/apps/kustomization.yaml` | Modify | Add `inbox-zero.yaml` to resources list |

---

## Task 1: Google OAuth Credentials (External Prerequisite)

**Files:** None (external setup only — collect values for use in Task 3)

**Interfaces:**
- Produces: `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET` values needed in Task 3

- [ ] **Step 1: Create / select a Google Cloud project**

  Go to https://console.cloud.google.com → select or create a project (e.g., `home-lab`).

- [ ] **Step 2: Enable the Gmail API**

  In the project: APIs & Services → Library → search "Gmail API" → Enable.

- [ ] **Step 3: Configure the OAuth consent screen**

  APIs & Services → OAuth consent screen:
  - User Type: **External** (so your personal Gmail can use it)
  - App name: `Inbox Zero`
  - User support email: your Gmail address
  - Developer contact: your Gmail address
  - Scopes: skip (Inbox Zero requests scopes at sign-in)
  - Test users: add your Gmail address
  - Save

- [ ] **Step 4: Create OAuth 2.0 credentials**

  APIs & Services → Credentials → Create Credentials → OAuth client ID:
  - Application type: **Web application**
  - Name: `Inbox Zero Home Lab`
  - Authorized JavaScript origins: `https://inboxzero.<your-LOCAL_DOMAIN>`
  - Authorized redirect URIs: `https://inboxzero.<your-LOCAL_DOMAIN>/api/auth/callback/google`
  - Create → copy **Client ID** and **Client Secret** to a secure notepad

- [ ] **Step 5: Note the values**

  You should now have:
  - `GOOGLE_CLIENT_ID`: looks like `123456789-abc...apps.googleusercontent.com`
  - `GOOGLE_CLIENT_SECRET`: looks like `GOCSPX-...`

---

## Task 2: Create Flux GitRepository Source

**Files:**
- Create: `kubernetes/components/flux-system/repos/inbox-zero.yaml`
- Modify: `kubernetes/components/flux-system/repos/kustomization.yaml`

**Interfaces:**
- Produces: Flux `GitRepository` named `inbox-zero` in `flux-system` namespace — referenced by the HelmRelease in Task 4 as `sourceRef.kind: GitRepository, name: inbox-zero`

- [ ] **Step 1: Create the GitRepository manifest**

  Create `kubernetes/components/flux-system/repos/inbox-zero.yaml`:

  ```yaml
  apiVersion: source.toolkit.fluxcd.io/v1
  kind: GitRepository
  metadata:
    name: inbox-zero
    namespace: flux-system
  spec:
    interval: 1h
    url: https://github.com/elie222/inbox-zero
    ref:
      branch: main
  ```

- [ ] **Step 2: Register it in the repos Kustomization**

  Edit `kubernetes/components/flux-system/repos/kustomization.yaml` — add `- inbox-zero.yaml` to the `resources` list:

  ```yaml
  apiVersion: kustomize.config.k8s.io/v1beta1
  kind: Kustomization
  resources:
  - jetstack.yaml
  - home-assistant.yaml
  - mojo2600.yaml
  - traefik.yaml
  - metallb.yaml
  - pschichtel.yaml
  - twin.yaml
  - external-dns.yaml
  - inbox-zero.yaml
  ```

- [ ] **Step 3: Commit**

  ```bash
  git add kubernetes/components/flux-system/repos/inbox-zero.yaml \
          kubernetes/components/flux-system/repos/kustomization.yaml
  git commit -m "feat: add inbox-zero GitRepository source"
  ```

---

## Task 3: Generate and Encrypt Secrets

**Files:**
- Create: `kubernetes/components/inbox-zero/secret.yaml` (SOPS-encrypted)

**Interfaces:**
- Produces: Kubernetes Secret named `inbox-zero-secret` in `inbox-zero` namespace
- Produces keys used by Task 4 HelmRelease: `existingSecret: inbox-zero-secret` for app env vars; `POSTGRES_PASSWORD`, `REDIS_PASSWORD`, `REDIS_HTTP_TOKEN` consumed via `valuesFrom`

- [ ] **Step 1: Generate all required random secrets**

  Run each command and save the output to a scratchpad (you'll paste them into the secret file):

  ```bash
  echo "AUTH_SECRET:           $(openssl rand -hex 32)"
  echo "EMAIL_ENCRYPT_SECRET:  $(openssl rand -hex 32)"
  echo "EMAIL_ENCRYPT_SALT:    $(openssl rand -hex 16)"
  echo "INTERNAL_API_KEY:      $(openssl rand -hex 32)"
  echo "API_KEY_SALT:          $(openssl rand -hex 32)"
  echo "CRON_SECRET:           $(openssl rand -hex 32)"
  echo "POSTGRES_PASSWORD:     $(openssl rand -hex 16)"
  echo "REDIS_PASSWORD:        $(openssl rand -hex 16)"
  echo "REDIS_HTTP_TOKEN:      $(openssl rand -hex 32)"
  ```

- [ ] **Step 2: Create the secret template**

  Create `kubernetes/components/inbox-zero/secret.yaml` — fill in every `<PASTE_...>` placeholder with the values from Step 1 and Task 1:

  ```yaml
  apiVersion: v1
  kind: Secret
  metadata:
    name: inbox-zero-secret
    namespace: inbox-zero
  stringData:
    # --- Generated secrets (openssl rand -hex 32) ---
    AUTH_SECRET: "<PASTE_AUTH_SECRET>"
    EMAIL_ENCRYPT_SECRET: "<PASTE_EMAIL_ENCRYPT_SECRET>"
    EMAIL_ENCRYPT_SALT: "<PASTE_EMAIL_ENCRYPT_SALT>"   # hex 16, not 32
    INTERNAL_API_KEY: "<PASTE_INTERNAL_API_KEY>"
    API_KEY_SALT: "<PASTE_API_KEY_SALT>"
    CRON_SECRET: "<PASTE_CRON_SECRET>"

    # --- Google OAuth (from Task 1) ---
    GOOGLE_CLIENT_ID: "<PASTE_GOOGLE_CLIENT_ID>"
    GOOGLE_CLIENT_SECRET: "<PASTE_GOOGLE_CLIENT_SECRET>"

    # --- OpenRouter (get key from https://openrouter.ai/keys) ---
    OPENROUTER_API_KEY: "<PASTE_OPENROUTER_API_KEY>"

    # --- Google Pub/Sub verification token (empty = disabled, polling via crons instead) ---
    GOOGLE_PUBSUB_VERIFICATION_TOKEN: ""

    # --- Bundled database credentials (referenced via HelmRelease valuesFrom) ---
    POSTGRES_PASSWORD: "<PASTE_POSTGRES_PASSWORD>"
    REDIS_PASSWORD: "<PASTE_REDIS_PASSWORD>"
    REDIS_HTTP_TOKEN: "<PASTE_REDIS_HTTP_TOKEN>"
  ```

- [ ] **Step 3: Verify the file has no empty placeholders**

  ```bash
  grep "<PASTE_" kubernetes/components/inbox-zero/secret.yaml
  ```

  Expected: no output (all placeholders replaced).

- [ ] **Step 4: SOPS-encrypt the secret**

  ```bash
  export SOPS_AGE_KEY_FILE=.age/key.txt
  sops --encrypt --in-place kubernetes/components/inbox-zero/secret.yaml
  ```

- [ ] **Step 5: Verify it is encrypted**

  ```bash
  head -5 kubernetes/components/inbox-zero/secret.yaml
  ```

  Expected: lines containing `ENC[AES256_GCM,...` — not plaintext values.

- [ ] **Step 6: Commit**

  ```bash
  git add kubernetes/components/inbox-zero/secret.yaml
  git commit -m "feat: add inbox-zero SOPS-encrypted secret"
  ```

---

## Task 4: Create Inbox Zero Component Manifests

**Files:**
- Create: `kubernetes/components/inbox-zero/namespace.yaml`
- Create: `kubernetes/components/inbox-zero/helmrelease.yaml`
- Create: `kubernetes/components/inbox-zero/httproute.yaml`
- Create: `kubernetes/components/inbox-zero/kustomization.yaml`

**Interfaces:**
- Consumes: GitRepository `inbox-zero` (Task 2), Secret `inbox-zero-secret` (Task 3)
- Produces: HelmRelease `inbox-zero` in namespace `inbox-zero`, Service `inbox-zero-web` on port 80, HTTPRoute at `inboxzero.${LOCAL_DOMAIN}`

- [ ] **Step 1: Create the namespace**

  Create `kubernetes/components/inbox-zero/namespace.yaml`:

  ```yaml
  apiVersion: v1
  kind: Namespace
  metadata:
    name: inbox-zero
  ```

- [ ] **Step 2: Create the HelmRelease**

  Create `kubernetes/components/inbox-zero/helmrelease.yaml`:

  ```yaml
  apiVersion: helm.toolkit.fluxcd.io/v2
  kind: HelmRelease
  metadata:
    name: inbox-zero
    namespace: inbox-zero
  spec:
    interval: 12h
    chart:
      spec:
        chart: ./charts/inbox-zero
        sourceRef:
          kind: GitRepository
          name: inbox-zero
          namespace: flux-system
        interval: 1h
    install:
      remediation:
        retries: 3
    upgrade:
      remediation:
        retries: 3
    timeout: 10m
    # App-level env secrets come from the existing Secret
    existingSecret: inbox-zero-secret
    # Helm chart values for bundled Postgres/Redis/RedisHttp passwords
    # are injected from the same Secret via valuesFrom
    valuesFrom:
    - kind: Secret
      name: inbox-zero-secret
      valuesKey: POSTGRES_PASSWORD
      targetPath: postgresql.auth.password
    - kind: Secret
      name: inbox-zero-secret
      valuesKey: REDIS_PASSWORD
      targetPath: redis.auth.password
    - kind: Secret
      name: inbox-zero-secret
      valuesKey: REDIS_HTTP_TOKEN
      targetPath: redisHttp.token
    values:
      env:
        NODE_ENV: production
        NEXT_PUBLIC_BASE_URL: "https://inboxzero.${LOCAL_DOMAIN}"
        NEXT_PUBLIC_BYPASS_PREMIUM_CHECKS: "true"
        NEXT_PUBLIC_EMAIL_SEND_ENABLED: "true"
        NEXT_PUBLIC_WEBHOOK_ACTION_ENABLED: "true"
        NEXT_PUBLIC_AI_MODEL_SETTINGS_DISABLED: "false"
        # OpenRouter: change the model to any model on https://openrouter.ai/models
        DEFAULT_LLMS: "openrouter:anthropic/claude-3.5-sonnet"
        ECONOMY_LLMS: "openrouter:anthropic/claude-3-haiku"
        QUEUE_BACKEND: bullmq
        # PubSub disabled — polling via cron jobs instead
        GOOGLE_PUBSUB_TOPIC_NAME: ""
        # Restrict sign-up to your own account
        AUTH_ALLOWED_EMAILS: "hazim1093@gmail.com"

      # Bundled PostgreSQL
      postgresql:
        enabled: true
        auth:
          username: postgres
          database: inboxzero
        persistence:
          enabled: true
          size: 10Gi

      # Bundled Redis
      redis:
        enabled: true
        persistence:
          enabled: true
          size: 2Gi

      # Redis HTTP bridge (required for Upstash-compatible calls in Next.js edge functions)
      redisHttp:
        enabled: true

      # BullMQ worker for background jobs
      worker:
        enabled: true

      # CronJobs enabled (call internal Service, not public ingress)
      cron:
        enabled: true

      # We use HTTPRoute / Traefik Gateway API — disable the built-in Ingress
      ingress:
        enabled: false

      # Run DB migrations via the Helm hook Job (correct for bundled Postgres too)
      migrations:
        enabled: true
  ```

- [ ] **Step 3: Create the HTTPRoute**

  Create `kubernetes/components/inbox-zero/httproute.yaml`:

  ```yaml
  apiVersion: gateway.networking.k8s.io/v1
  kind: HTTPRoute
  metadata:
    name: inbox-zero
    namespace: inbox-zero
    annotations:
      gatus.home-operations.com/enabled: "true"
      gatus.home-operations.com/endpoint: |
        url: "http://inbox-zero-web.inbox-zero.svc.cluster.local:3000/api/health"
        interval: 60s
        conditions:
          - "[STATUS] == 200"
  spec:
    parentRefs:
    - name: traefik-gateway
      namespace: traefik
    hostnames:
    - "inboxzero.${LOCAL_DOMAIN}"
    rules:
    - matches:
      - path:
          type: PathPrefix
          value: /
      backendRefs:
      - name: inbox-zero-web
        port: 80
  ```

  > **Note on service name:** The Helm chart names the web service `<release-name>-web`, so `inbox-zero-web`. Verify after first deploy with `kubectl get svc -n inbox-zero`.

- [ ] **Step 4: Create the component Kustomization**

  Create `kubernetes/components/inbox-zero/kustomization.yaml`:

  ```yaml
  apiVersion: kustomize.config.k8s.io/v1beta1
  kind: Kustomization
  resources:
  - namespace.yaml
  - secret.yaml
  - helmrelease.yaml
  - httproute.yaml
  ```

- [ ] **Step 5: Commit**

  ```bash
  git add kubernetes/components/inbox-zero/
  git commit -m "feat: add inbox-zero component manifests"
  ```

---

## Task 5: Wire Up Flux App Kustomization

**Files:**
- Create: `kubernetes/components/flux-system/apps/inbox-zero.yaml`
- Modify: `kubernetes/components/flux-system/apps/kustomization.yaml`

**Interfaces:**
- Consumes: component dir `./kubernetes/components/inbox-zero` (Task 4), `domain-config` Secret in `flux-system`, `sops-age` Secret in `flux-system`
- Produces: Flux Kustomization `inbox-zero` that reconciles the component — this is what actually tells Flux to deploy everything

- [ ] **Step 1: Create the Flux app Kustomization**

  Create `kubernetes/components/flux-system/apps/inbox-zero.yaml`:

  ```yaml
  apiVersion: kustomize.toolkit.fluxcd.io/v1
  kind: Kustomization
  metadata:
    name: inbox-zero
    namespace: flux-system
  spec:
    interval: 10m
    path: ./kubernetes/components/inbox-zero
    prune: true
    sourceRef:
      kind: GitRepository
      name: flux-system
    wait: true
    timeout: 15m
    decryption:
      provider: sops
      secretRef:
        name: sops-age
    postBuild:
      substituteFrom:
      - kind: Secret
        name: domain-config
    dependsOn:
    - name: traefik
    - name: cert-manager
  ```

- [ ] **Step 2: Register it in the apps Kustomization**

  Edit `kubernetes/components/flux-system/apps/kustomization.yaml` — add `- inbox-zero.yaml`:

  ```yaml
  apiVersion: kustomize.config.k8s.io/v1beta1
  kind: Kustomization
  resources:
  - flux-system-secrets.yaml
  - metallb.yaml
  - metallb-config.yaml
  - external-dns.yaml
  - cert-manager.yaml
  - certificates.yaml
  - traefik.yaml
  - home-assistant.yaml
  - pihole.yaml
  - rustdesk.yaml
  - renovate.yaml
  - gatus.yaml
  - mosquitto.yaml
  - inbox-zero.yaml
  ```

- [ ] **Step 3: Commit and push**

  ```bash
  git add kubernetes/components/flux-system/apps/inbox-zero.yaml \
          kubernetes/components/flux-system/apps/kustomization.yaml
  git commit -m "feat: add inbox-zero Flux app Kustomization"
  git push
  ```

---

## Task 6: Deploy and Verify

**Files:** None (observability only)

**Interfaces:**
- Consumes: all prior tasks
- Produces: running Inbox Zero accessible at `https://inboxzero.<LOCAL_DOMAIN>`

- [ ] **Step 1: Watch Flux pick up the new GitRepository**

  ```bash
  flux get sources git -n flux-system --watch
  ```

  Expected: `inbox-zero` appears with `Ready True` within ~1 minute.

- [ ] **Step 2: Watch the Flux app Kustomization reconcile**

  ```bash
  flux get kustomizations --watch
  ```

  Expected: `inbox-zero` shows `Applied revision: main/...` and `Ready True`. This may take 2–5 minutes while Helm downloads the chart and starts Postgres/Redis.

- [ ] **Step 3: Check the HelmRelease status**

  ```bash
  flux get helmreleases -n inbox-zero
  ```

  Expected: `inbox-zero  True  Release reconciliation succeeded`.

  If it fails, inspect events:
  ```bash
  kubectl describe helmrelease inbox-zero -n inbox-zero
  ```

- [ ] **Step 4: Verify all pods are running**

  ```bash
  kubectl get pods -n inbox-zero
  ```

  Expected pods (all `Running` or `Completed`):
  - `inbox-zero-web-<hash>` — Next.js app
  - `inbox-zero-worker-<hash>` — BullMQ worker
  - `inbox-zero-postgresql-0` — Postgres StatefulSet
  - `inbox-zero-redis-0` — Redis StatefulSet
  - `inbox-zero-redis-http-<hash>` — serverless-redis-http bridge
  - Migration Job pod will be `Completed`

- [ ] **Step 5: Check the health endpoint**

  ```bash
  kubectl port-forward svc/inbox-zero-web 3000:80 -n inbox-zero &
  curl -s http://localhost:3000/api/health
  kill %1
  ```

  Expected: `{"status":"ok"}` or similar 200 response.

- [ ] **Step 6: Verify the HTTPRoute is accepted**

  ```bash
  kubectl get httproute inbox-zero -n inbox-zero -o jsonpath='{.status.parents[0].conditions}' | jq .
  ```

  Expected: condition `Accepted: True` and `ResolvedRefs: True`.

- [ ] **Step 7: Open the app in a browser**

  Navigate to `https://inboxzero.<your-LOCAL_DOMAIN>`.

  Expected: Inbox Zero sign-in page loads. Click **Sign in with Google** and log in with the Google account you added as a test user in Task 1.

- [ ] **Step 8: Fix service name if HTTPRoute returns 404**

  The Helm chart names services as `<release>-web`. If the HTTPRoute can't find the service:

  ```bash
  kubectl get svc -n inbox-zero
  ```

  Look for the web service name. If it differs from `inbox-zero-web`, update `httproute.yaml`'s `backendRefs[0].name` to match, commit, and push.

---

## Troubleshooting Reference

### Pod stuck in `Init` or `Pending`
```bash
kubectl describe pod -n inbox-zero <pod-name>
# Look for: image pull errors, PVC binding issues, missing secrets
```

### Migration Job failed
```bash
kubectl logs -n inbox-zero job/inbox-zero-migration
# Common cause: Postgres not yet ready — Flux will retry automatically
```

### SOPS decryption error
```bash
flux get kustomizations inbox-zero
# If "decryption failed": verify sops-age secret exists in flux-system
kubectl get secret sops-age -n flux-system
```

### Google OAuth redirect mismatch
The redirect URI in Google Cloud Console must exactly match `https://inboxzero.<LOCAL_DOMAIN>/api/auth/callback/google`. Any trailing slash or HTTP vs HTTPS mismatch will cause a 400 error.

### Wrong service name in HTTPRoute
```bash
kubectl get svc -n inbox-zero
# Update httproute.yaml backendRefs[0].name to match the actual service name
```

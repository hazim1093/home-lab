#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/k8s-lib.sh"

repo_url="${ORCA_REPO_URL:-}"
# Orca only sets ORCA_REPO_URL for provisioned-root recipes, so fall back to the project's own origin.
[ -n "$repo_url" ] || repo_url=$(git -C "${ORCA_REPO_PATH:-.}" remote get-url origin 2>/dev/null || true)
# never forward credentials embedded in a local remote URL
repo_url=$(printf '%s' "$repo_url" | sed -E 's#(https?://)[^/@]*@#\1#')
[ -n "$repo_url" ] || { echo "k8s recipe: no git remote URL to clone (add an origin remote or set ORCA_REPO_URL)" >&2; exit 1; }
# Orca reports the remote as configured locally, often an ssh URL; the pod has no ssh key, so clone over https.
case "$repo_url" in
  ssh://git@*) repo_url="https://${repo_url#ssh://git@}" ;;
  git@*:*) p=${repo_url#git@}; repo_url="https://${p/://}" ;;
esac
ref="${ORCA_REPO_REF:-${ORCA_REPO_BRANCH:-}}"
# Commits made in the pod are attributed to whoever configured git for this project.
git_name=$(git -C "${ORCA_REPO_PATH:-.}" config user.name 2>/dev/null || true)
git_email=$(git -C "${ORCA_REPO_PATH:-.}" config user.email 2>/dev/null || true)
# values that end up in the manifest must be a single line
for v in "$repo_url" "$ref" "$git_name" "$git_email"; do
  case "$v" in *$'\n'*|*$'\r'*) echo "k8s recipe: refusing a multi-line value" >&2; exit 1 ;; esac
done
git_host=${repo_url#https://}; git_host=${git_host%%/*}
repo_url_y=$(printf '"%s"' "$(printf '%s' "$repo_url" | sed 's/\\/\\\\/g; s/"/\\"/g')")
ref_y=$(printf '"%s"' "$(printf '%s' "$ref" | sed 's/\\/\\\\/g; s/"/\\"/g')")
yaml_str() { printf '"%s"' "$(printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g')"; }

# git reads the token from $GH_TOKEN on demand via an env-configured helper: nothing is written to disk in the pod.
# The helper is scoped to the host the repository is cloned from, so no other host ever receives the token.
git_env=$(cat <<'EOF'
            - {name: GIT_TERMINAL_PROMPT, value: "0"}
            - {name: GIT_ALLOW_PROTOCOL, value: "https"}
            - {name: GIT_CONFIG_COUNT, value: "1"}
            - {name: GIT_CONFIG_KEY_0, value: "credential.https://@GIT_HOST@.helper"}
            - name: GIT_CONFIG_VALUE_0
              value: '!f() { echo username=x-access-token; echo "password=$GH_TOKEN"; }; f'
EOF
)
git_env=${git_env//@GIT_HOST@/$git_host}
if [ -n "$git_name" ]; then
  git_env="$git_env
            - {name: GIT_AUTHOR_NAME, value: $(yaml_str "$git_name")}
            - {name: GIT_COMMITTER_NAME, value: $(yaml_str "$git_name")}"
fi
if [ -n "$git_email" ]; then
  git_env="$git_env
            - {name: GIT_AUTHOR_EMAIL, value: $(yaml_str "$git_email")}
            - {name: GIT_COMMITTER_EMAIL, value: $(yaml_str "$git_email")}"
fi


kc get namespace "$K8S_NAMESPACE" >/dev/null 2>&1 || { echo "k8s recipe: namespace $K8S_NAMESPACE not found, run scripts/orca-vm/k8s-setup.sh first" >&2; exit 1; }
ensure_secrets

k apply -f - >&2 <<YAML
apiVersion: v1
kind: Service
metadata: {name: $name, labels: {app: orca-agent, orca.vm/instance: "$instance_id"}}
spec:
  selector: {orca.vm/instance: "$instance_id"}
  ports: [{name: orca, port: 6768, targetPort: 6768}]
---
apiVersion: route.openshift.io/v1
kind: Route
metadata:
  name: $name
  labels: {app: orca-agent, orca.vm/instance: "$instance_id"}
  annotations: {haproxy.router.openshift.io/timeout: 1h}
spec:
  host: $host
  to: {kind: Service, name: $name}
  port: {targetPort: orca}
  tls: {termination: edge, insecureEdgeTerminationPolicy: Redirect}
---
apiVersion: apps/v1
kind: StatefulSet
metadata: {name: $name, labels: {app: orca-agent, orca.vm/instance: "$instance_id"}}
spec:
  serviceName: $name
  replicas: 1
  selector: {matchLabels: {orca.vm/instance: "$instance_id"}}
  template:
    metadata: {labels: {app: orca-agent, orca.vm/instance: "$instance_id"}}
    spec:
      automountServiceAccountToken: false
      initContainers:
        - name: clone
          image: $ORCA_AGENT_IMAGE
          command: [bash, -ec]
          args:
            - |
              [ -d /data/repo/.git ] && exit 0
              git clone -- "\$REPO_URL" /data/repo
              [ -z "\$REPO_REF" ] || git -C /data/repo checkout "\$REPO_REF" --
          env:
            - {name: HOME, value: /data/home}
            - {name: REPO_URL, value: $repo_url_y}
            - {name: REPO_REF, value: $ref_y}
$git_env
          envFrom: [{secretRef: {name: $git_secret, optional: true}}]
          securityContext: &sc
            allowPrivilegeEscalation: false
            capabilities: {drop: [ALL]}
            runAsNonRoot: true
            seccompProfile: {type: RuntimeDefault}
          volumeMounts: [{name: data, mountPath: /data}]
      containers:
        - name: orca
          image: $ORCA_AGENT_IMAGE
          args: [server, --pairing-address, "wss://$host", --project-root, $ROOT]
          env:
            - {name: HOME, value: /data/home}
            - {name: ORCA_USER_DATA_PATH, value: /data/profile}
$git_env
          envFrom:
            - {secretRef: {name: $git_secret, optional: true}}
            - {secretRef: {name: $claude_secret, optional: true}}
          ports: [{containerPort: 6768}]
          resources:
            requests: {cpu: 250m, memory: 512Mi}
            limits: {memory: 2Gi, ephemeral-storage: 5Gi}
          securityContext: *sc
          volumeMounts: [{name: data, mountPath: /data}]
  volumeClaimTemplates:
    - metadata: {name: data, labels: {app: orca-agent, orca.vm/instance: "$instance_id"}}
      spec:
        accessModes: [ReadWriteOnce]
        resources: {requests: {storage: 10Gi}}
YAML

wait_ready
emit_recipe_json

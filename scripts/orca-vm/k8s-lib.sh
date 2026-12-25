# Sourced by the k8s-*.sh scripts. stdout is reserved for each recipe step's final JSON; everything else goes to stderr.
set -euo pipefail

# Optional non-secret settings, see k8s.env.example
[ -f "$(dirname "${BASH_SOURCE[0]}")/k8s.env" ] && . "$(dirname "${BASH_SOURCE[0]}")/k8s.env"

: "${K8S_CONTEXT:=$(kubectl config current-context 2>/dev/null || true)}"
: "${K8S_NAMESPACE:=orca}"
: "${K8S_SECRET_PREFIX:=orca}"
: "${K8S_MAX_PODS:=10}"
: "${K8S_MAX_STORAGE:=100Gi}"
ROOT=/data/repo
git_secret="${K8S_SECRET_PREFIX}-git"
claude_secret="${K8S_SECRET_PREFIX}-claude"

for bin in kubectl jq; do
  command -v "$bin" >/dev/null || { echo "k8s recipe: $bin not found on PATH" >&2; exit 1; }
done

k() { kubectl --context "$K8S_CONTEXT" -n "$K8S_NAMESPACE" "$@"; }
kc() { kubectl --context "$K8S_CONTEXT" "$@"; }

# Token sources on the desktop. Nothing here is written to disk.
resolve_tokens() {
  token="${GH_TOKEN:-${GITHUB_TOKEN:-}}"
  [ -n "$token" ] || token=$(gh auth token 2>/dev/null || true)
  case "$token" in
    ""|github_pat_*) ;;
    *) echo "warning: the git token is not a fine-grained token, so pods get everything it can reach; prefer a github_pat_ token limited to the repositories you open" >&2 ;;
  esac

  # A long-lived `claude setup-token` token, from the environment or a file outside any repository.
  claude_token="${CLAUDE_CODE_OAUTH_TOKEN:-}"
  local claude_token_file="${K8S_CLAUDE_TOKEN_FILE:-$HOME/.config/orca-k8s/claude-oauth-token}"
  if [ -z "$claude_token" ] && [ -r "$claude_token_file" ]; then
    if [ -n "$(find "$claude_token_file" -maxdepth 0 -perm -077 2>/dev/null)" ]; then
      echo "k8s recipe: $claude_token_file is readable by other users, run: chmod 600 $claude_token_file" >&2; exit 1
    fi
    claude_token=$(tr -d '[:space:]' < "$claude_token_file")
  fi
}

# Namespace guardrails for agent pods: a quota, ingress only from the router, egress to the internet but not to
# the cluster, the node or the LAN (agents run arbitrary code). Idempotent; set K8S_ALLOW_PRIVATE_EGRESS=1 to let
# pods reach private addresses (the cloud metadata range stays blocked).
apply_guardrails() {
  local except='10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 100.64.0.0/10, 169.254.0.0/16'
  [ -z "${K8S_ALLOW_PRIVATE_EGRESS:-}" ] || except='169.254.0.0/16'
  k apply -f - >&2 <<YAML
apiVersion: v1
kind: ResourceQuota
metadata: {name: orca-agents, labels: {app.kubernetes.io/managed-by: orca-k8s-recipe}}
spec:
  hard: {pods: "$K8S_MAX_PODS", persistentvolumeclaims: "$K8S_MAX_PODS", requests.storage: $K8S_MAX_STORAGE}
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: orca-agents-ingress, labels: {app.kubernetes.io/managed-by: orca-k8s-recipe}}
spec:
  podSelector: {matchLabels: {app: orca-agent}}
  policyTypes: [Ingress]
  ingress:
    - from: [{namespaceSelector: {matchLabels: {policy-group.network.openshift.io/ingress: ""}}}]
      ports: [{port: 6768, protocol: TCP}]
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: orca-agents-egress, labels: {app.kubernetes.io/managed-by: orca-k8s-recipe}}
spec:
  podSelector: {matchLabels: {app: orca-agent}}
  policyTypes: [Egress]
  egress:
    - to: [{namespaceSelector: {matchLabels: {kubernetes.io/metadata.name: openshift-dns}}}]
      ports: [{port: 53, protocol: UDP}, {port: 53, protocol: TCP}, {port: 5353, protocol: UDP}, {port: 5353, protocol: TCP}]
    - to: [{ipBlock: {cidr: 0.0.0.0/0, except: [$except]}}]
YAML
}

# Shared per-namespace Secrets are only created when missing; rotate by editing or deleting them.
ensure_secret() {
  local secret=$1 key=$2 value=$3
  if k get secret "$secret" >/dev/null 2>&1; then
    echo "secret $secret already exists, leaving it as is" >&2
    return 0
  fi
  printf '%s' "$value" | k create secret generic "$secret" --from-file="$key=/dev/stdin" >&2
  k label secret "$secret" app.kubernetes.io/managed-by=orca-k8s-recipe >&2
}

ensure_secrets() {
  resolve_tokens
  [ -z "$token" ] || ensure_secret "$git_secret" GH_TOKEN "$token"
  [ -z "$claude_token" ] || ensure_secret "$claude_secret" CLAUDE_CODE_OAUTH_TOKEN "$claude_token"
  return 0
}

# Everything below is for the per-instance recipe steps (create, suspend, resume, destroy).
if [ -z "${K8S_NO_INSTANCE:-}" ]; then
  : "${K8S_ROUTE_DOMAIN:?set K8S_ROUTE_DOMAIN to the wildcard domain pods are exposed under, e.g. apps.example.com}"
  : "${ORCA_AGENT_IMAGE:?set ORCA_AGENT_IMAGE to an image with orca-ide, git and ssh, see README}"

  # Orca sets ORCA_VM_INSTANCE_ID for every step; fall back to the lifecycle payload on stdin.
  instance_id="${ORCA_VM_INSTANCE_ID:-}"
  if [ -z "$instance_id" ] && [ ! -t 0 ]; then
    instance_id=$(jq -r '.instanceId // empty' 2>/dev/null || true)
  fi
  [ -n "$instance_id" ] || { echo "k8s recipe: no instance id" >&2; exit 1; }
  # the id ends up in labels and selectors: refuse anything but plain characters
  [[ "$instance_id" =~ ^[A-Za-z0-9._-]{1,63}$ ]] || { echo "k8s recipe: unexpected instance id" >&2; exit 1; }

  name=$(printf 'orca-%s' "$instance_id" | tr 'A-Z_' 'a-z-' | tr -cd 'a-z0-9-' | cut -c1-48 | sed 's/-*$//')
  host="${name}.${K8S_ROUTE_DOMAIN}"

  wait_ready() {
    k rollout status "statefulset/$name" --timeout=600s >&2
  }

  # `orca-ide pair` needs the server up; retry while it starts.
  emit_recipe_json() {
    local out link i
    for i in $(seq 1 30); do
      if out=$(k exec "$name-0" -c orca -- orca-ide pair --address "wss://$host" 2>/dev/null); then
        link=$(printf '%s\n' "$out" | grep -o 'orca://pair?code=[^[:space:]]*' | head -1 || true)
        [ -n "$link" ] && break
      fi
      sleep 2
    done
    [ -n "${link:-}" ] || { echo "k8s recipe: could not get a pairing link from $name-0" >&2; exit 1; }
    jq -n --arg code "$link" --arg root "$ROOT" --arg ns "$K8S_NAMESPACE" --arg name "$name" \
      '{schemaVersion: 1, pairingCode: $code, projectRoot: $root, userData: {provider: "kubernetes", namespace: $ns, name: $name}}'
  }
fi

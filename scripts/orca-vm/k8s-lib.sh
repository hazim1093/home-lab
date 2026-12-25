# Sourced by the k8s-*.sh recipe steps. stdout is reserved for each step's final JSON; everything else goes to stderr.
set -euo pipefail

# Optional non-secret settings, see k8s.env.example
[ -f "$(dirname "${BASH_SOURCE[0]}")/k8s.env" ] && . "$(dirname "${BASH_SOURCE[0]}")/k8s.env"

: "${K8S_CONTEXT:=$(kubectl config current-context 2>/dev/null || true)}"
: "${K8S_NAMESPACE:=orca}"
: "${K8S_ROUTE_DOMAIN:?set K8S_ROUTE_DOMAIN to the wildcard domain pods are exposed under, e.g. apps.example.com}"
: "${ORCA_AGENT_IMAGE:?set ORCA_AGENT_IMAGE to an image with orca-ide, git and ssh, see README}"
ROOT=/data/repo

for bin in kubectl jq; do
  command -v "$bin" >/dev/null || { echo "k8s recipe: $bin not found on PATH" >&2; exit 1; }
done

k() { kubectl --context "$K8S_CONTEXT" -n "$K8S_NAMESPACE" "$@"; }

# Orca sets ORCA_VM_INSTANCE_ID for every step; fall back to the lifecycle payload on stdin.
instance_id="${ORCA_VM_INSTANCE_ID:-}"
if [ -z "$instance_id" ] && [ ! -t 0 ]; then
  instance_id=$(jq -r '.instanceId // empty' 2>/dev/null || true)
fi
[ -n "$instance_id" ] || { echo "k8s recipe: no instance id" >&2; exit 1; }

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

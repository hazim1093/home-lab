#!/usr/bin/env bash
# One-time (and safe to re-run) prerequisites: the namespace and the shared Secrets the recipe pods read.
set -euo pipefail
export K8S_NO_INSTANCE=1
. "$(dirname "$0")/k8s-lib.sh"

if kc get namespace "$K8S_NAMESPACE" >/dev/null 2>&1; then
  echo "namespace $K8S_NAMESPACE already exists, not touching it" >&2
else
  kc create namespace "$K8S_NAMESPACE" >&2
  # k8s-teardown.sh only deletes namespaces carrying this label
  kc label namespace "$K8S_NAMESPACE" app.kubernetes.io/managed-by=orca-k8s-recipe >&2
fi

apply_guardrails
ensure_secrets
echo "ready: namespace $K8S_NAMESPACE with quota and network policies, secrets $git_secret / $claude_secret (created only if a token was found)" >&2

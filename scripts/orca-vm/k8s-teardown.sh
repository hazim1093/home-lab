#!/usr/bin/env bash
# Deletes the namespace k8s-setup.sh created, with every pod, volume and Secret in it.
set -euo pipefail
export K8S_NO_INSTANCE=1
. "$(dirname "$0")/k8s-lib.sh"

case "$K8S_NAMESPACE" in
  ""|default|kube-*|openshift|openshift-*|flux-system|cert-manager)
    echo "k8s teardown: refusing to delete namespace '$K8S_NAMESPACE'" >&2; exit 1 ;;
esac

managed=$(kc get namespace "$K8S_NAMESPACE" -o jsonpath='{.metadata.labels.app\.kubernetes\.io/managed-by}' 2>/dev/null || true)
[ "$managed" = orca-k8s-recipe ] || {
  echo "k8s teardown: namespace '$K8S_NAMESPACE' was not created by k8s-setup.sh (missing managed-by label), refusing" >&2; exit 1; }

if [ "${1:-}" != "--yes" ]; then
  echo "This deletes namespace '$K8S_NAMESPACE' in context '$K8S_CONTEXT' and everything in it (pods, volumes, Secrets)." >&2
  echo "Run again with --yes to continue." >&2
  exit 1
fi

kc delete namespace "$K8S_NAMESPACE" --wait=false >&2

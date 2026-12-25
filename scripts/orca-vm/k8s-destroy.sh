#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/k8s-lib.sh"
# everything this recipe made carries the instance label; a create that died half way is covered too
k delete route,service,statefulset,secret,pvc -l "orca.vm/instance=$instance_id" --ignore-not-found --wait=false >&2
echo '{}'

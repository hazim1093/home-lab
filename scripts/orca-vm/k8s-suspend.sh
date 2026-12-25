#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/k8s-lib.sh"
k scale "statefulset/$name" --replicas=0 >&2
# the PVC stays, so the checkout and logins survive
echo '{}'

#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/k8s-lib.sh"
k scale "statefulset/$name" --replicas=1 >&2
wait_ready
emit_recipe_json

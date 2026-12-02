#!/bin/sh
# Reconcile n8n workflows from $WORKFLOW_DIR/*.json through the n8n public API.
# Identity is the workflow name. Credentials referenced by a workflow are looked up
# by type+name and created only if a secret for that type is provisioned.
set -eu

: "${N8N_URL:?}" "${N8N_API_KEY:?}"
WORKFLOW_DIR="${WORKFLOW_DIR:-/workflows}"
TMP="$(mktemp -d)"

# call METHOD PATH [BODY_FILE]: response lands in $TMP/resp, HTTP >= 400 is an error.
call() {
  method=$1
  path=$2
  body=${3:-}
  set -- -sS -o "$TMP/resp" -w '%{http_code}' -X "$method" -H "X-N8N-API-KEY: $N8N_API_KEY"
  if [ -n "$body" ]; then set -- "$@" -H 'Content-Type: application/json' --data @"$body"; fi
  code=$(curl "$@" "$N8N_URL/api/v1$path")
  if [ "$code" -ge 400 ]; then
    echo "ERROR: $method $path -> HTTP $code: $(head -c 500 "$TMP/resp")" >&2
    return 1
  fi
}

# list_all PATH: every item of a paginated list endpoint, as one JSON array.
list_all() {
  cursor=""
  echo '[]' > "$TMP/all"
  while :; do
    call GET "$1?limit=250${cursor:+&cursor=$cursor}"
    jq -s '.[0] + .[1].data' "$TMP/all" "$TMP/resp" > "$TMP/all.new"
    mv "$TMP/all.new" "$TMP/all"
    cursor=$(jq -r '.nextCursor // empty' "$TMP/resp")
    [ -n "$cursor" ] || break
  done
  cat "$TMP/all"
}

# ensure_credential TYPE NAME: prints the credential id, creating it from a provisioned secret if absent.
ensure_credential() {
  id=$(echo "$CREDS" | jq -r --arg t "$1" --arg n "$2" '[.[] | select(.type == $t and .name == $n)][0].id // empty')
  if [ -n "$id" ]; then
    echo "$id"
    return
  fi
  case "$1" in
    githubApi) field=accessToken secret="${GITHUB_TOKEN:-}" ;;
    openAiApi) field=apiKey secret="${OPENAI_API_KEY:-}" ;;
    *) field="" secret="" ;;
  esac
  if [ -z "$secret" ]; then
    echo "ERROR: credential '$2' ($1) does not exist in n8n and no secret is provisioned to create it" >&2
    return 1
  fi
  jq -n --arg n "$2" --arg t "$1" --arg f "$field" --arg v "$secret" '{name: $n, type: $t, data: {($f): $v}}' > "$TMP/cred.json"
  call POST /credentials "$TMP/cred.json"
  jq -r .id "$TMP/resp"
}

echo "waiting for n8n at $N8N_URL"
i=0
until curl -fsS "$N8N_URL/healthz/readiness" > /dev/null 2>&1; do
  i=$((i + 1))
  [ "$i" -le 60 ] || { echo "ERROR: n8n not ready after 5 minutes" >&2; exit 1; }
  sleep 5
done

CREDS=$(list_all /credentials)
WORKFLOWS=$(list_all /workflows)

for f in "$WORKFLOW_DIR"/*.json; do
  name=$(jq -r .name "$f")
  want_active=$(jq -r '.active // false' "$f")
  echo "== $name"

  MAP='{}'
  jq -r '[.nodes[].credentials // {} | to_entries[] | {type: .key, name: .value.name}] | unique[] | [.type, .name] | @tsv' "$f" > "$TMP/pairs"
  while IFS="$(printf '\t')" read -r ctype cname; do
    cid=$(ensure_credential "$ctype" "$cname")
    echo "credential $ctype '$cname' -> $cid"
    MAP=$(echo "$MAP" | jq --arg k "$ctype|$cname" --arg v "$cid" '. + {($k): $v}')
  done < "$TMP/pairs"

  jq --argjson m "$MAP" '{name, nodes, connections, settings}
    | .nodes |= map(if .credentials then .credentials |= with_entries(.value.id = $m[.key + "|" + .value.name]) else . end)' "$f" > "$TMP/payload.json"

  id=$(echo "$WORKFLOWS" | jq -r --arg n "$name" '[.[] | select(.name == $n)][0].id // empty')
  if [ -n "$id" ]; then
    call PUT "/workflows/$id" "$TMP/payload.json"
    echo "updated workflow $id"
  else
    call POST /workflows "$TMP/payload.json"
    id=$(jq -r .id "$TMP/resp")
    echo "created workflow $id"
  fi

  if [ "$want_active" = "true" ]; then
    call POST "/workflows/$id/activate"
    echo "workflow $id active"
  else
    call POST "/workflows/$id/deactivate"
    echo "workflow $id inactive"
  fi
done

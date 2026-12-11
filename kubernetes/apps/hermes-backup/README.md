# hermes-backup

Off-cluster backup of Hermes Agent's **irreplaceable** state to Cloudflare R2, encrypted and
versioned with restic. Runs in the `hermes` namespace and reads the live `hermes-data` PVC
read-only; it never writes to it.

## What is backed up

Only state that cannot be recreated:

- **SQLite databases** — `state.db` (sessions/messages/FTS), `kanban.db`, `shared-state.db`,
  `response_store.db`, `runs_idempotency.db`, `projects.db`, `cron/{executions,deliveries,notepad}.db`
- **Files/dirs** — `config.yaml`, `SOUL.md`, `.env`, `auth.json`, `.grafana-token`,
  `memories/`, `sessions/`, `cron/`, `vault/`

Everything regenerable is deliberately excluded — tool installs (`.local`, `bin`, `lsp`),
caches, models/runtimes, logs/telemetry, the `hermes-agent` codebase, and the `home-lab` /
`hermes-skill` git clones — so none of it reaches R2.

> Note: this is **not** `hermes backup`'s full zip. That command has no include/exclude
> configuration and would pull ~1.2 GB of regenerable content (`~/.local` alone, the git
> clones, caches). The database snapshot here reuses the same WAL-safe primitive that
> `hermes backup` uses internally (`hermes_cli.backup_sqlite._safe_copy_db`), which is the
> part that matters for consistency.

## Consistency

A live SQLite database copied as a raw file mid-write can be corrupt, and restic has no way to
make it consistent. The `db-snapshot` init container therefore copies every database through
SQLite's `backup()` API first; restic only ever sees the resulting consistent copies. If any
database cannot be snapshotted the job **fails** rather than uploading a torn set.

## CronJobs

| Job | Schedule | Does |
|---|---|---|
| `hermes-backup` | daily 03:30 | WAL-safe DB snapshot + stage files → `restic backup` to R2 |
| `hermes-backup-retention` | weekly Sun 05:00 | `restic forget --keep-daily=7 --keep-weekly=4 --keep-monthly=12 --prune` |
| `hermes-backup-verify` | weekly Sun 06:00 | `restic check --read-data-subset=5%` |

## Set the secrets (one time, before merge)

`secret.yaml` ships with placeholders. Encrypt it — Flux will fail to reconcile while it is
plaintext:

```bash
sops --encrypt --in-place kubernetes/apps/hermes-backup/secret.yaml
```

`RESTIC_REPOSITORY` uses the `s3:` form of the R2 endpoint
(`s3:https://<account-id>.r2.cloudflarestorage.com/<bucket>/hermes`); the job refuses to run
unless it is an `s3:` URL.

## Initialise the repository (one time, manual)

`restic init` is **never** automated — a job that auto-inits can silently create an empty repo
at the wrong target and then "succeed" forever. Run it once by hand:

```bash
kubectl run restic-init --rm -it --restart=Never -n hermes \
  --image=restic/restic:0.19.1 --overrides='{"spec":{"containers":[{"name":"restic-init","image":"restic/restic:0.19.1","args":["init"],"envFrom":[{"secretRef":{"name":"hermes-backup-restic"}}],"stdin":true,"tty":true}]}}'
```

## Restore

```bash
# list snapshots
kubectl run restic-restore --rm -it --restart=Never -n hermes \
  --image=restic/restic:0.19.1 --overrides='{"spec":{"containers":[{"name":"restic-restore","image":"restic/restic:0.19.1","args":["snapshots"],"envFrom":[{"secretRef":{"name":"hermes-backup-restic"}}],"stdin":true,"tty":true}]}}'

# restore a snapshot into the live volume (scale the gateway to 0 first)
restic restore <snapshot-id> --target /opt/data
```

Databases come back through the same SQLite path; `hermes import` is not used here because
the staged layout is not a Hermes backup zip. An untested backup is a hypothesis — run a
restore drill once after the repo is initialised.

## Risk

`hermes-data` is `ReadWriteOnce`. The gateway holds it read-write and the backup jobs mount it
read-only, so this works only on a single-node cluster.

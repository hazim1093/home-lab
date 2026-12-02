# Obsidian vault backup — plain-file materialization and restic to R2

**Date:** 2026-09-19
**Status:** Design approved, pending implementation plan
**Scope:** Spec 2 of 2. Depends on spec 1 (`2026-09-19-obsidian-livesync-couchdb-design.md`) being deployed and syncing.

## Goal

Produce a disaster-recovery backup of the Obsidian vault that survives the loss of CouchDB, the k3s node, or the lab entirely — restorable with a single password and freely available open-source tooling.

Success means: with the lab destroyed, a restic repository password, and a laptop, you get your notes back as plain markdown files, and you can restore yesterday's version as easily as today's.

## Why this is not "the Cryptomator spec"

The original plan was a Cryptomator vault mirrored to cloud storage. Two findings changed it.

**`livesync-bridge` cannot read end-to-end-encrypted databases.** [Issue #12](https://github.com/vrtmrz/livesync-bridge/issues/12) — `Couldn't decode! You should wrong the passphrases` / `Encrypted data corrupted!` — has been open since February 2024 with an unmerged PR. E2EE is non-negotiable in this setup, so the intended headless materializer is unusable. Obsidian's own official headless client, released February 2026, speaks Obsidian Sync rather than self-hosted LiveSync and requires a paid subscription, so it does not apply either. Community headless LiveSync daemons exist and claim E2EE support, but the most complete has 12 commits and 9 stars — unacceptable as the sole path to a disaster-recovery copy.

**A mirror replicates damage.** Cryptomator provides confidentiality but no history. Vault corruption, a bad sync conflict, or an accidental folder deletion propagates to the backup on the next run. restic provides the same client-side encryption *plus* point-in-time recovery and deduplication.

restic encrypts by default with no unencrypted mode: a random master key encrypts the data, and that master key is stored in the repository wrapped by an scrypt-derived key from the repository password. Cloudflare holds ciphertext and an unwrappable master key. restic also encrypts metadata — filenames, directory structure, sizes — so note titles are not exposed. This preserves everything Cryptomator was chosen for except the ability to browse the vault from the Cryptomator mobile app, which was never reachable for an R2 bucket anyway.

**Consequence:** lose every copy of the repository password and the backup is permanently unreadable. There is no recovery path. Use `restic key add` to maintain more than one password rather than relying on a single copy.

## Non-goals

- Backing up CouchDB itself. The vault is the valuable artifact; CouchDB is a rebuildable transport.
- Backing up other lab services. This spec covers the vault only.
- Offsite redundancy beyond R2. Providers are expected to change later, which is why restic (provider-agnostic) sits above the storage layer.
- Browsing the backup from a phone.

## Architecture

```
CouchDB (ciphertext, spec 1)
  ↓ LiveSync replication
Obsidian container on the lab        real Obsidian + real LiveSync plugin, KasmVNC
  ↓ writes plain markdown
vault PVC (local-path, decrypted)
  ↓ restic CronJob, mounts the PVC read-only
restic repository on Cloudflare R2   encrypted + deduplicated + versioned
```

Real Obsidian in a container is chosen over any reimplementation because E2EE correctness is guaranteed by construction: it is the same client and the same plugin that every other device runs. A decryption regression in a third-party daemon would produce backups of garbage that look healthy until the day they are needed.

### Security posture

The Obsidian container is the most sensitive workload in the lab. It holds the E2EE passphrase and a continuously decrypted copy of every note — the one place where "encrypted at rest" is deliberately broken, because a plain-file backup cannot exist otherwise.

Therefore:

- **No Ingress, no HTTPRoute, no DNS entry, no tailnet exposure.** `ClusterIP` only.
- GUI access is on demand via `kubectl port-forward -n obsidian deploy/obsidian 3000:3000`, needed only for initial plugin setup and occasional plugin updates.
- A VNC password from SOPS. Port-forward restricts who outside the cluster can reach it, not what inside the cluster can.
- The config PVC stores the E2EE passphrase as plain text in plugin settings on the node's disk. This is unavoidable for any client that can decrypt, and is the reason the container gets no ingress at all.

### Secret custody

`.sops.yaml` gains a `path_regex` creation rule, placed **above** the existing catch-all since first match wins, so secrets under `kubernetes/components/(couchdb|obsidian|vault-backup)/` encrypt only to the primary age key `age1s84t0ws8...`. The `hermes-agent` key is deliberately excluded: it would otherwise be able to decrypt the restic repository password and therefore the entire vault backup. The already-generated CouchDB secret was re-encrypted under this rule. Secrets outside these paths, including the Tailscale OAuth credentials, keep both recipients.

The cluster's `sops-age` secret holds the primary key, so Flux decryption is unaffected.

## Components

Both Pattern B, under `kubernetes/components/`.

### `obsidian`

| Resource | Detail |
|---|---|
| Deployment | KasmVNC-based Obsidian image, pinned tag |
| PVC | `local-path`, mounted at `/config`; vault at `/config/vault` |
| Service | `ClusterIP`, port 3000 |
| Secret | SOPS, VNC password |

Resource limit ~2Gi. A browser-based desktop session is not cheap, and this node also runs everything else in the lab.

One PVC rather than two: the image persists all state under `/config`, and splitting it would fight the image rather than help. restic scopes to the vault via `subPath`.

### `vault-backup`

Three CronJobs against a pinned `restic/restic` image, each mounting the vault PVC **read-only** at `/vault` via `subPath: vault`.

**These CronJobs deploy into the `obsidian` namespace, not a namespace of their own.** PersistentVolumeClaims are namespaced and cannot be mounted across namespaces, so a pod that reads the vault must live where the vault PVC lives. `vault-backup` is therefore a separate component directory and a separate Flux Kustomization — separate for review and rollout purposes — but not a separate namespace. Alert rules filter on `namespace="obsidian"` plus the job name prefix accordingly.

| Job | Schedule | Command |
|---|---|---|
| backup | daily | `restic backup /vault --tag obsidian` |
| retention | weekly | `restic forget --keep-daily 7 --keep-weekly 4 --keep-monthly 12 --prune` |
| verify | weekly | `restic check --read-data-subset=5%` |

All three use `concurrencyPolicy: Forbid` so a slow backup never overlaps a prune.

Deduplication makes a daily snapshot of a mostly-unchanged vault nearly free, so daily is not extravagant.

`restic init` is a **one-time manual step**, never a job. A job permitted to initialize a repository is a job that can silently create an empty one after the real repository becomes unreachable, and report success doing it.

Repository: `s3:https://<ACCOUNT>.r2.cloudflarestorage.com/<BUCKET>`. Credentials via `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` from the SOPS secret; restic's S3 backend handles R2.

### Shared-PVC constraint

The Obsidian Deployment and the backup CronJobs mount the same `ReadWriteOnce` PVC. This works only because the cluster is single-node. **Adding a second node breaks it**, potentially silently — the CronJob would fail to schedule, which is exactly the class of failure the alerting below exists to catch.

## Failure detection

Backups that fail silently for months and are discovered on the day they are needed are the normal outcome for home labs. This is treated as a first-class requirement, not an afterthought.

Alloy already scrapes kube-state-metrics, and its metric allowlist already includes `kube_job_.*`. Two Grafana alert rules are added to the existing `grafana-resources` component:

1. **Job failure** — `kube_job_status_failed` for backup jobs in the `obsidian` namespace.
2. **Absence of recent success** — no successful completion within ~36 hours.

The second matters more than the first. A CronJob that stops being scheduled, or a controller that stops running, produces no failures at all — only silence.

## Restore drill

Documented as executable commands and **run once at setup**, not left as an exercise:

```bash
restic snapshots
restic restore <id> --target /tmp/restore-test
diff -r /tmp/restore-test/vault <current vault path>
```

A backup that has never been restored from is a hypothesis.

## Rollout order

1. `.sops.yaml` scoped rule and re-encryption of affected secrets. (Already applied for CouchDB.)
2. Create the R2 bucket and an API token scoped to it.
3. Generate the restic password and VNC password into SOPS secrets.
4. Ship `obsidian`; port-forward; configure the LiveSync plugin with the same URL, `livesync` credentials, E2EE passphrase and Path Obfuscation used on other devices. Confirm the vault materializes as plain markdown on the PVC.
5. `restic init` manually against the R2 repository.
6. Ship `vault-backup`; confirm the first backup job completes and `restic snapshots` lists it.
7. Add the Grafana alert rules; verify one fires by deliberately breaking a job.
8. Run the restore drill.

Step 4 must fully complete before step 6. Backing up an empty or half-synced vault, and then pruning against it, is a way to end up with a confident backup of nothing.

## Risks

| Risk | Handling |
|---|---|
| Repository password lost | Permanently unrecoverable. Store in a password manager; add a second password via `restic key add`. |
| Obsidian container compromised | Holds decrypted notes and the E2EE passphrase. No ingress of any kind; port-forward only; VNC password from SOPS. |
| Backup of a corrupted vault | Versioned snapshots with 7 daily / 4 weekly / 12 monthly retention mean an earlier good state remains recoverable. |
| Silent backup failure | Two Grafana alert rules, one of which alerts on absence rather than failure. |
| Second node added later | Breaks the shared RWO PVC. Documented here and in the component README. |
| Obsidian plugin update breaks sync in the container | Only surfaces via the absence alert; the GUI is reachable by port-forward for repair. |

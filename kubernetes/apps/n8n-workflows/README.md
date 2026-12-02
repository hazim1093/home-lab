# n8n-workflows

Workflows live in git and a Job syncs them into n8n through the public API.

- `renovate-pr-review.json` is the n8n export of the workflow. The `active` field is
  the desired state: `true` publishes it, `false` unpublishes it. Identity is the
  workflow `name`; the file's `id` is not used.
- `sync.sh` + the JSON are packed into a hashed ConfigMap. Any change gives the
  `n8n-workflow-sync` Job a new spec, and the Flux Kustomization (`force: true`)
  recreates it, so the sync re-runs.
- The Job waits for n8n, then per workflow: looks up the credentials the nodes
  reference by type + name, rewrites their ids, creates or updates the workflow
  (`PUT`/`POST`), and activates or deactivates it. Re-running changes nothing.
- Credentials are looked up by name. A missing one is created only if a secret key is
  provisioned (`GITHUB_TOKEN` -> `githubApi`, `OPENAI_API_KEY` -> `openAiApi`,
  optional keys of `n8n-api`); otherwise the Job fails and says which one. The OpenAI
  key itself comes from `CREDENTIALS_OVERWRITE_DATA` in the `n8n` app.

## Secret

`secret.yaml` holds `N8N_API_KEY` (n8n: Settings -> n8n API), SOPS-encrypted. To
rotate: `sops kubernetes/apps/n8n-workflows/secret.yaml`, then delete the Job
(`kubectl -n n8n delete job n8n-workflow-sync`) so it re-runs with the new key.

## Changing a workflow

Edit in the n8n UI, export it
(`kubectl -n n8n exec deploy/n8n-main -c n8n-main -- n8n export:workflow --id=<id> --pretty`),
take the single object from the array, and drop `createdAt`, `updatedAt`, `versionId`,
`activeVersionId`, `versionCounter`, `versionMetadata`, `shared`, `sourceWorkflowId`,
`triggerCount`, `staticData`, `tags`, `meta` and `pinData`. UI edits are overwritten
the next time the Job runs.

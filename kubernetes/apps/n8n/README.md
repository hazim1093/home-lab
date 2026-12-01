# n8n

`https://n8n.${LOCAL_DOMAIN}` — standalone n8n (SQLite on a PVC, no queue mode).

`N8N_ENCRYPTION_KEY` in `secret.yaml` encrypts all stored credentials. Back it
up (`sops -d kubernetes/apps/n8n/secret.yaml`); losing it loses them.

## Model credentials

`CREDENTIALS_OVERWRITE_DATA` in `secret.yaml` is a JSON object keyed by n8n
credential type. `openAiApi` works with any OpenAI-compatible endpoint: set `apiKey`
and `url` (base URL, e.g. `https://host/v1`). One key per type. Replace the
`REPLACE_WITH_*` placeholders with `sops kubernetes/apps/n8n/secret.yaml`.
Create one OpenAI credential in the UI; its key field stays empty.

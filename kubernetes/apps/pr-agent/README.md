# PR-Agent

[PR-Agent](https://docs.pr-agent.ai/) — self-hosted, AI-powered PR review. Runs as
one GitHub App serving every repo you install it on: `/review`, `/describe`,
`/improve`, `/ask` on any PR.

Deployed as the upstream `github_app` image (raw manifests, no Helm chart).

## Image

`pragent/pr-agent:<version>-github_app` — pin the version tag. The `latest` tag
is the CLI image, **not** the webhook server.

## Set the secrets (one time)

`secret.yaml` ships with placeholder values and is not encrypted yet:

```bash
# 1. Fill in the real values
$EDITOR kubernetes/apps/pr-agent/secret.yaml
# 2. Encrypt before committing
export SOPS_AGE_KEY_FILE=.age/key.txt
sops --encrypt --in-place kubernetes/apps/pr-agent/secret.yaml
```

Values (all from the GitHub App you create at github.com/settings/apps):

- `github.app_id` — the App's numeric ID
- `github.private_key` — the App's generated private key (full PEM)
- `github.webhook_secret` — the secret you set on the App; webhooks 403 without it
- `openai.key` — LLM key (swap the section for `[anthropic]`/`[gemini]`/… and set
  `CONFIG__MODEL` on the Deployment to match)

## Webhook URL

Exposed publicly via Tailscale Funnel (`ingress.yaml`). The MagicDNS name shows
up in the Ingress `ADDRESS`:

```bash
kubectl get ingress pr-agent -n pr-agent
```

GitHub App webhook URL is that host + `/api/v1/github_webhooks`, e.g.
`https://pr-agent.<tailnet>.ts.net/api/v1/github_webhooks`.

Funnel also needs the `funnel` nodeAttr on the operator's tag in the tailnet
policy file — see the comment in `ingress.yaml`.

## Per-repo config

Drop a `.pr_agent.toml` in a repo root to tune it for that repo. For one shared
config across all repos, set `config.global_settings_repo = "pr-agent-settings"`
in `.pr_agent.toml` and create a matching `<org>/pr-agent-settings` repo.

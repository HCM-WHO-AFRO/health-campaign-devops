# Lenspack server

[Lenspack](https://github.com/theflywheel/lenspack) is the "Ask" chat assistant on Superset dashboards: people ask
questions about the data, and it answers from the Superset datasets it is given, as the person asking (their own
Superset rights). This chart runs its server; the sibling `superset` chart loads its plugin. The backbone
ApplicationSet picks this directory up as `backbone-lenspack`.

**Off by default.** Both charts read the top-level `lenspack:` block in `environments/who-afro-hcm.yaml`, so one switch
(`lenspack.enabled`) and one image tag drive both.

| | |
|---|---|
| Image | `ghcr.io/theflywheel/lenspack:<tag>` (public) |
| Where | Deployment `lenspack`, namespace `backbone`, port 8795, one replica |
| Reached | only through Superset at `https://<global.domain>/analytics/lenspack`; no Ingress |
| State | PVC `lenspack-data` (settings page values, audit log, usage); never pruned |
| Superset login | `lenspack` (Admin), made by the superset chart's init job |

## Turning it on

1. **Secrets** in `who-afro-hcm-secrets.yaml` (SOPS, Azure Key Vault):

   ```yaml
   cluster-configs:
     secrets:
       superset:
         lenspack-password: <24+ characters>       # the "lenspack" Superset login
       lenspack:
         anthropic-api-key: <model key>             # required
         openrouter-api-key: <speech-to-text key>   # optional: the chat's microphone
         admin-api-keys: <name:scrypt$...>          # optional: administration from a script
   ```

   Sync `who-afro-cluster-configs` so the secrets exist before the apps start.

2. **What it may use and where**, under `lenspack:` in the environment file: `datasets` (Superset datasets, as
   `schema.table` on the ClickHouse connection), `config` (instructions, measures, who may use it; see the
   [config reference](https://github.com/theflywheel/lenspack/blob/da36ea0106a362565f41dbdf90165a7d5cf5f74e/docs/reference/config.md)),
   and in `extraEnv` the dashboards it answers on (`LENSPACK_DASHBOARD_SCOPE`, `LENSPACK_DASHBOARDS`) and its owner
   (`LENSPACK_ADMIN_USERS`).

3. Set `lenspack.enabled: true`. Superset restarts once (the plugin); later server-only upgrades change
   `lenspack.image.tag` alone and restart only this pod.

The model calls go to Anthropic: the rows a question needs (aggregates from the listed datasets) leave the cluster.
`config.budget` caps the spend per day.

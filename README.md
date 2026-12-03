# madar-gitops

Infrastructure and deployed version of [Madar](https://github.com/nciross/madar), and the shared Azure platform that every app Madar builds runs on. Everything is Bicep: nothing in Azure is changed by hand.

| Path | Holds |
|---|---|
| `environments/prod.bicepparam` | The Madar version that runs in production. Madar's CI changes it after each merge, and the deploy pipeline applies it |
| `main.bicep`, `pipelines/` | Madar's container app, its database migration job, and the deploy pipeline |
| `platform/` | The shared platform: PostgreSQL, container registry, Container Apps environment and logs. For each project in `projects.json`: an Entra app registration for single sign-on, a Key Vault, a managed identity and a database role limited to its schema |
| `platform/dashboards/` | A Grafana dashboard of Madar and its apps |

## Without a secret

- Every service connection signs in as a managed identity through workload identity federation. Each connection can do one job: publish images, deploy to one environment, read the code-analysis token, or manage the platform.
- Apps reach their database, vault and registry with their own managed identity.
- The platform pipeline may change only the app registrations it owns; it cannot grant directory roles.

## Recreate it

```bash
bash platform/deploy.sh francecentral   # the platform and every project
bash platform/devops.sh                 # service connections, pipelines, policies
```

Designed and built by **Mohamed Ncir**.

## License

[MIT](LICENSE)

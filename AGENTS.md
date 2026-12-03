# AGENTS.md

Deployment state and infrastructure of `madar`. Application code lives in its own repository.

- `environments/prod.bicepparam` declares what runs. Changing `imageTag` on `main` runs `pipelines/deploy.yml`. If the file is `prod`, the application's CI changes it after every merge; if it is `test`, the owner changes it in a pull request. Roll back by restoring the previous `imageTag`. Database migrations are not rolled back, so keep each one compatible with the previous version.
- `main.bicep` is the migration job and the container app. Everything they rely on comes from `platform/`, which publishes addresses as tags on the managed identity.
- `pipelines/deploy.sh` migrates the database before it starts the new version. If the migration fails, the running version stays.
- Never put a secret in this repository, in a Bicep parameter or in a variable group. The app uses its managed identity for the database, the registry and Key Vault, so it needs no password. A secret for an outside service goes in Key Vault.
- Never change Azure resources by hand. Change this repository.
- Every pull request links an Azure Boards work item.

Check a change: `az bicep build --file main.bicep --stdout`

## Platform

Only this repository has `platform/`. It creates what all projects share, and what each project in `platform/projects.json` needs, with no password or client secret anywhere:

| File | Creates |
|---|---|
| `shared.bicep` | PostgreSQL (Entra sign-in only, smallest size), container registry, Container Apps environment, logs |
| `project.bicep` | Entra app registration for SSO (public client, roles, redirect address), Key Vault, audit log |
| `identity.bicep`, `access.bicep` | Managed identity, and its permission to read secrets and pull images |
| `ai.bicep` | Azure AI model for the builder, callable only by Madar's identity, no key |
| `database-job.bicep` | Job that runs `provision-databases` from Madar's image: one database role per project, limited to its schema |

- Adding a project means adding an entry to `projects.json` in a pull request. Madar opens that pull request itself when a project is built for the first time. `name` and `schema` must be unique.
- The `madar-platform` service connection needs Owner on the subscription and the Microsoft Graph permission `Application.ReadWrite.OwnedBy`. Project connections need only Contributor on their own resource group and permission to join the Container Apps environment.
- On the very first run the image does not exist yet, so database roles are skipped and the deploy stage fails. Madar's first build starts the pipeline again, and then it succeeds.
- People get `Madar.Admin` by assignment in Entra ID; it is not automated, because that would let the pipeline grant any role.

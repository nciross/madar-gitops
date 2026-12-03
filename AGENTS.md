# AGENTS.md

Deployment state and infrastructure of `madar`. Application code lives in its own repository.

- `environments/prod.bicepparam` declares what runs. Changing `imageTag` on `main` runs `pipelines/deploy.yml`. If the file is `prod`, the application's CI changes it after every merge; if it is `test`, the owner changes it in a pull request. Roll back by restoring the previous `imageTag`. Database migrations are not rolled back, so keep each one compatible with the previous version.
- `main.bicep` is the migration job and the container app. Everything they rely on comes from `platform/`, which publishes addresses as tags on the managed identity.
- `pipelines/deploy.sh` migrates the database before it starts the new version. If the migration fails, the running version stays.
- Never put a secret in this repository, in a Bicep parameter or in a variable group. The app uses its managed identity for the database, the registry and Key Vault, so it needs no password. A secret for an outside service goes in Key Vault.
- Every pipeline runs gitleaks over the whole history and fails on a secret. Revoke the secret first; only then add the fingerprint gitleaks printed to `.gitleaksignore`, with the reason in the pull request. `gitleaks:allow` comments are ignored. `.gitleaks.toml` accepts only what is public by nature, such as Azure built-in role IDs; change it only with a reason in the pull request.
- Never change Azure resources by hand. Change this repository.
- Every pull request links an Azure Boards work item. `platform/devops.sh` enforces it on `main` of `madar`, `madar-gitops` and `madar-template`, with each repository's pipeline as a blocking check. Only the build service may push past those policies, on `madar-gitops` `main`, to deliver a version.

Check a change: `az bicep build --file main.bicep --stdout`

## Platform

Only this repository has `platform/`. It creates what all projects share, and what each project in `platform/projects.json` needs, with no password or client secret anywhere:

| File | Creates |
|---|---|
| `shared.bicep` | PostgreSQL (Entra sign-in only, smallest size), container registry, Container Apps environment, logs |
| `project.bicep` | Entra app registration for SSO (public client, roles, redirect address), Key Vault, audit log |
| `pipeline-identities.bicep`, `project-deployer.bicep` | Identities behind the service connections, each environment connection's access to its projects, and the pipeline vault |
| `identity.bicep`, `access.bicep` | Managed identity, and its permission to read secrets and pull images |
| `ai.bicep` | Azure AI model for the builder, callable only by Madar's identity, no key |
| `database-job.bicep` | Job that runs `provision-databases` from Madar's image: one database role per project, limited to its schema |
| `dashboards/factory.json` | Grafana dashboard of Madar and its apps: errors, log volume, deployments and restarts, latest errors |

- Adding a project means adding an entry to `projects.json` in a pull request. Madar opens that pull request itself when a project is built for the first time. `name` and `schema` must be unique.
- Service connections have no secret: each signs in as a managed identity `id-pipeline-<connection>` through workload identity federation. `madar-factory` (Owner on the subscription, Graph `Application.ReadWrite.OwnedBy`) and `madar-prod` are usable only by the `madar-gitops` pipeline. `madar-registry` (push images) and `madar-test` (Contributor on each test project's resource group, join the Container Apps environment) are usable by every pipeline. `madar-quality` reads the pipeline vault, which holds only tokens for outside services, and only Madar's own pipeline may use it. `platform/devops.sh` creates the connections, their federated credentials, the `madar-factory` variable group, environments, pipelines and Madar's access to the project; run it after `platform/deploy.sh` when a connection is added.
- On the very first run the image does not exist yet, so database roles are skipped and the deploy stage fails. Madar's first build starts the pipeline again, and then it succeeds.
- SonarQube Cloud analyses Madar's own code. Its token is the one secret Madar's pipelines use; store or replace it with `bash platform/sonar-token.sh`, which never writes it to a file. Generate it from an account that may only run analyses.
- `dashboards/factory.json` is for Azure Monitor dashboards with Grafana, which cost nothing beyond the logs they read. Import it in the portal (Monitor, Dashboards with Grafana, Import), then enter the `log-madar` workspace's resource ID. It is not deployed by Bicep yet: the dashboard resource does not document where its content goes, so check that against Azure first.
- People get `Madar.Admin` by assignment in Entra ID; it is not automated, because that would let the pipeline grant any role.

# AGENTS.md

Deployment state and infrastructure of `madar`. Application code lives in its own repository.

- `environments/prod.bicepparam` declares what runs. Changing `imageTag` on `main` runs `pipelines/deploy.yml`. If the file is `prod`, the application's CI changes it after every merge; if it is `test`, the owner changes it in a pull request. Roll back by restoring the previous `imageTag`. Database migrations are not rolled back, so keep each one compatible with the previous version.
- `main.bicep` is all the infrastructure of one environment: managed identity, Key Vault, migration job, container app.
- `pipelines/deploy.sh` migrates the database before it starts the new version. If the migration fails, the running version stays.
- Never put a secret in this repository, in a Bicep parameter or in a variable group. Secrets are written to Key Vault. The app needs `ConnectionStrings--appdb` there before its first migration.
- Never change Azure resources by hand. Change this repository.
- Every pull request links an Azure Boards work item.

Check a change: `az bicep build --file main.bicep --stdout`

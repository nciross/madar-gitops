#!/usr/bin/env bash
# Updates the platform and every project in projects.json, then their database roles.
set -euo pipefail

location=$1
tag=$(sed -n "s/^param imageTag = '\(.*\)'$/\1/p" environments/prod.bicepparam)
group=rg-madar-factory

# The database job runs Madar's own image, which does not exist before Madar's first build.
image_tag=
registry=$(az acr list --query "[?resourceGroup=='$group'].name | [0]" --output tsv)
if [[ -n $registry ]] && az acr repository show --name "$registry" --image "madar:$tag" > /dev/null 2>&1; then
  image_tag=$tag
fi

# Purge protection keeps a deleted vault's name for 90 days: recover it so the deployment reuses it.
# The platform's own group holds the pipeline vault.
projects="$group $(node -e 'for (const p of require("./platform/projects.json")) console.log(`rg-${p.name}-${p.environment}`)')"
for project_group in $projects; do
  for vault in $(az keyvault list-deleted --query "[?contains(properties.vaultId, '/resourceGroups/$project_group/')].name" --output tsv | tr -d '\r'); do
    az group create --name "$project_group" --location "$location" --output none
    az keyvault recover --name "$vault" --output none
  done
done

az deployment sub create --name madar-factory --location "$location" --template-file platform/main.bicep \
  --parameters "location=$location" "imageTag=$image_tag" --output none

if [[ -z $image_tag ]]; then
  echo "##vso[task.logissue type=warning]madar:$tag is not published yet, so database roles were not updated."
  exit 0
fi

execution=$(az containerapp job start --name job-madar-databases --resource-group "$group" --query name --output tsv)
status=Running
for _ in $(seq 90); do
  status=$(az containerapp job execution show --name job-madar-databases --resource-group "$group" \
    --job-execution-name "$execution" --query properties.status --output tsv)
  case $status in
    Succeeded | Failed | Stopped | Degraded) break ;;
  esac
  sleep 10
done

if [[ $status != Succeeded ]]; then
  echo "Database provisioning $execution ended as $status." >&2
  exit 1
fi

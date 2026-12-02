#!/usr/bin/env bash
# Updates infrastructure, migrates the database, then starts the new version.
set -euo pipefail

group=$1
parameters=$2

deploy() {
  az deployment group create --resource-group "$group" --parameters "$parameters" --parameters "deployApp=$1" \
    --query "properties.outputs.$2.value" --output tsv
}

job=$(deploy false migrationJobName)
execution=$(az containerapp job start --name "$job" --resource-group "$group" --query name --output tsv)

status=Running
for _ in $(seq 90); do
  status=$(az containerapp job execution show --name "$job" --resource-group "$group" \
    --job-execution-name "$execution" --query properties.status --output tsv)
  case $status in
    Succeeded) break ;;
    Failed | Stopped | Degraded) break ;;
  esac
  sleep 10
done

if [[ $status != Succeeded ]]; then
  echo "Migration $execution ended as $status. The running version was not changed." >&2
  exit 1
fi

app=$(deploy true appName)

# The previous revision keeps serving until the new one is ready.
for _ in $(seq 60); do
  read -r latest ready < <(az containerapp show --name "$app" --resource-group "$group" \
    --query '[properties.latestRevisionName, properties.latestReadyRevisionName]' --output tsv | paste -s -)
  if [[ -n $latest && $latest == "$ready" ]]; then
    echo "$latest is ready."
    exit 0
  fi
  sleep 10
done

echo "The new version did not become ready. The previous version is still serving." >&2
exit 1

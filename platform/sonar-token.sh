#!/usr/bin/env bash
# Stores or replaces the SonarQube Cloud token that Madar's pipeline reads. Run by an administrator
# after platform/deploy.sh. The token is typed without echo and is never written to a file.
set -euo pipefail

# Git Bash on Windows would rewrite the /subscriptions/... scope into a Windows path.
export MSYS_NO_PATHCONV=1

vault=$(az deployment sub show --name madar-factory --query properties.outputs.pipelineVaultName.value --output tsv | tr -d '\r')
scope=$(az keyvault show --name "$vault" --query id --output tsv | tr -d '\r')
me=$(az ad signed-in-user show --query id --output tsv | tr -d '\r')

read -rsp "SonarQube Cloud token: " token
echo
[[ -n $token ]] || { echo "No token given." >&2; exit 1; }

# Writing needs Key Vault Secrets Officer. You hold it on this vault only while the token is stored.
officer="Key Vault Secrets Officer"
az role assignment create --assignee-object-id "$me" --assignee-principal-type User \
  --role "$officer" --scope "$scope" --output none
release() {
  az role assignment delete --assignee "$me" --role "$officer" --scope "$scope" --output none
}
trap release EXIT

# A new role assignment takes up to a few minutes to apply.
for _ in $(seq 12); do
  if az keyvault secret set --vault-name "$vault" --name sonar-token --value "$token" --output none 2> /dev/null; then
    echo "The token is stored in $vault."
    exit 0
  fi
  sleep 15
done
echo "The token could not be stored. Check that you may assign roles on $vault." >&2
exit 1

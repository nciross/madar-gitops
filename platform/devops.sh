#!/usr/bin/env bash
# Prepares Azure DevOps after platform/deploy.sh: service connections and the federated credentials
# behind them, the shared variable group, environments, Madar's pipelines and Madar's own access.
# Run by an administrator of both the organization and the subscription. Safe to run again.
set -euo pipefail

# Git Bash on Windows would rewrite federated subjects such as /eid1/... into Windows paths.
export MSYS_NO_PATHCONV=1

organization=${1:-madar-factory}
project=${2:-Madar}
platform_group=rg-madar-factory
devops=499b84ac-1321-427f-aa17-267ca6975798
api="https://dev.azure.com/$organization"
work=$(mktemp -d)
if command -v cygpath > /dev/null; then work=$(cygpath -m "$work"); fi

call() { # method, path, optional JSON body, optional JMESPath query
  local body=() query=()
  [[ -n ${3:-} ]] && printf '%s' "$3" > "$work/body.json" && body=(--body "@$work/body.json")
  [[ -n ${4:-} ]] && query=(--query "$4" --output tsv)
  az rest --method "$1" --url "$2" --resource "$devops" --headers "Content-Type=application/json" \
    "${body[@]}" "${query[@]}" | tr -d '\r'
}

outputs=$(az deployment sub show --name madar-factory --query properties.outputs --output json)
output() { node -e 'const o = JSON.parse(process.argv[1]); console.log(eval(process.argv[2]))' "$outputs" "$1"; }
read -r subscription_id subscription_name tenant_id < <(az account show --query '[id, name, tenantId]' --output tsv | tr -d '\r' | paste -s -)
project_id=$(call get "$api/_apis/projects/$project?api-version=7.1" '' id)

# Service connections. Each identity trusts only the connection Azure DevOps reports for it.
declare -A endpoint_ids
for name in $(output 'o.connections.value.map(c => c.name).join(" ")'); do
  client_id=$(output "o.connections.value.find(c => c.name === '$name').clientId")
  id=$(call get "$api/$project/_apis/serviceendpoint/endpoints?endpointNames=$name&api-version=7.1" '' 'value[0].id')
  if [[ -z $id || $id == None ]]; then
    id=$(call post "$api/_apis/serviceendpoint/endpoints?api-version=7.1" "{
      \"name\": \"$name\", \"type\": \"AzureRM\", \"url\": \"https://management.azure.com/\",
      \"authorization\": { \"scheme\": \"WorkloadIdentityFederation\",
        \"parameters\": { \"serviceprincipalid\": \"$client_id\", \"tenantid\": \"$tenant_id\" } },
      \"data\": { \"environment\": \"AzureCloud\", \"scopeLevel\": \"Subscription\", \"creationMode\": \"Manual\",
        \"subscriptionId\": \"$subscription_id\", \"subscriptionName\": \"$subscription_name\" },
      \"serviceEndpointProjectReferences\": [ { \"name\": \"$name\",
        \"description\": \"Signs in as id-pipeline-$name, without a secret.\",
        \"projectReference\": { \"id\": \"$project_id\", \"name\": \"$project\" } } ]
    }" id)
  else
    # A recreated platform has new identities: point the existing connection at this one.
    call get "$api/$project/_apis/serviceendpoint/endpoints/$id?api-version=7.1" > "$work/endpoint.json"
    node -e 'const fs = require("fs"); const e = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
      if (e.authorization.parameters.serviceprincipalid === process.argv[2]) process.exit(0);
      e.authorization.parameters.serviceprincipalid = process.argv[2];
      fs.writeFileSync(process.argv[1], JSON.stringify(e)); process.exit(3);' "$work/endpoint.json" "$client_id" \
      || az rest --method put --resource "$devops" --headers "Content-Type=application/json" --output none \
        --url "$api/_apis/serviceendpoint/endpoints/$id?api-version=7.1" --body "@$work/endpoint.json"
  fi
  endpoint_ids[$name]=$id
  read -r issuer subject < <(call get "$api/$project/_apis/serviceendpoint/endpoints/$id?api-version=7.1" '' \
    '[authorization.parameters.workloadIdentityFederationIssuer, authorization.parameters.workloadIdentityFederationSubject]' | paste -s -)
  az identity federated-credential create --resource-group "$platform_group" --identity-name "id-pipeline-$name" \
    --name azure-devops --issuer "$issuer" --subject "$subject" --audiences api://AzureADTokenExchange --output none
  echo "Connection $name is ready."
done

# The platform connection updates app registrations it owns, and no others.
graph=$(az ad sp show --id 00000003-0000-0000-c000-000000000000 --query id --output tsv | tr -d '\r')
owned_by=18a4783c-866b-4cc7-a460-3d5e5662c884 # Application.ReadWrite.OwnedBy
factory=$(output "o.connections.value.find(c => c.name === 'madar-factory').principalId")
granted=$(az rest --method get --url "https://graph.microsoft.com/v1.0/servicePrincipals/$factory/appRoleAssignments" \
  --query "length(value[?appRoleId=='$owned_by'])" --output tsv | tr -d '\r')
if [[ $granted == 0 ]]; then
  printf '{"principalId":"%s","resourceId":"%s","appRoleId":"%s"}' "$factory" "$graph" "$owned_by" > "$work/grant.json"
  az rest --method post --url "https://graph.microsoft.com/v1.0/servicePrincipals/$factory/appRoleAssignments" \
    --body "@$work/grant.json" --headers "Content-Type=application/json" --output none
fi

# Shared variables. None is a secret.
registry=$(output 'o.registryName.value')
pipeline_vault=$(output 'o.pipelineVaultName.value')
group_body="{
  \"name\": \"madar-factory\", \"type\": \"Vsts\", \"description\": \"Public settings of the Madar platform.\",
  \"variables\": { \"registryName\": { \"value\": \"$registry\" }, \"pipelineVaultName\": { \"value\": \"$pipeline_vault\" } },
  \"variableGroupProjectReferences\": [ { \"name\": \"madar-factory\",
    \"projectReference\": { \"id\": \"$project_id\", \"name\": \"$project\" } } ]
}"
group_id=$(call get "$api/$project/_apis/distributedtask/variablegroups?groupName=madar-factory&api-version=7.1" '' 'value[0].id')
if [[ -z $group_id || $group_id == None ]]; then
  group_id=$(call post "$api/_apis/distributedtask/variablegroups?api-version=7.1" "$group_body" id)
else
  call put "$api/_apis/distributedtask/variablegroups/$group_id?api-version=7.1" "$group_body" id > /dev/null
fi

declare -A environment_ids
for name in platform prod test; do
  id=$(call get "$api/$project/_apis/distributedtask/environments?name=$name&api-version=7.1" '' 'value[0].id')
  if [[ -z $id || $id == None ]]; then
    id=$(call post "$api/$project/_apis/distributedtask/environments?api-version=7.1" "{\"name\": \"$name\"}" id)
  fi
  environment_ids[$name]=$id
done

declare -A pipeline_ids
for entry in madar:pipelines/ci.yml madar-gitops:pipelines/deploy.yml madar-template:pipelines/release.yml; do
  repository=${entry%%:*}
  path=${entry#*:}
  repository_id=$(call get "$api/$project/_apis/git/repositories/$repository?api-version=7.1" '' id)
  id=$(call get "$api/$project/_apis/pipelines?api-version=7.1" '' "value[?name=='$repository'].id | [0]")
  if [[ -z $id || $id == None ]]; then
    id=$(call post "$api/$project/_apis/pipelines?api-version=7.1" "{
      \"name\": \"$repository\", \"folder\": \"\\\\\",
      \"configuration\": { \"type\": \"yaml\", \"path\": \"$path\",
        \"repository\": { \"id\": \"$repository_id\", \"type\": \"azureReposGit\" } } }" id)
  fi
  pipeline_ids[$repository]=$id
done

# Who may use what. Every app pipeline may publish images and deploy to test. Only the
# madar-gitops pipeline may change the platform or production, and only Madar's own pipeline may
# read the pipeline vault's tokens.
permit() { # resource type, resource id, JSON authorization
  call patch "$api/$project/_apis/pipelines/pipelinePermissions/$1/$2?api-version=7.1-preview.1" "$3" '' > /dev/null
}
everyone='{"allPipelines": {"authorized": true}}'
only_gitops="{\"pipelines\": [{\"id\": ${pipeline_ids[madar-gitops]}, \"authorized\": true}]}"
permit endpoint "${endpoint_ids[madar-registry]}" "$everyone"
permit endpoint "${endpoint_ids[madar-test]}" "$everyone"
permit endpoint "${endpoint_ids[madar-factory]}" "$only_gitops"
permit endpoint "${endpoint_ids[madar-prod]}" "$only_gitops"
permit endpoint "${endpoint_ids[madar-quality]}" "{\"pipelines\": [{\"id\": ${pipeline_ids[madar]}, \"authorized\": true}]}"
permit variablegroup "$group_id" "$everyone"
permit environment "${environment_ids[test]}" "$everyone"
permit environment "${environment_ids[platform]}" "$only_gitops"
permit environment "${environment_ids[prod]}" "$only_gitops"
gitops_repository=$(call get "$api/$project/_apis/git/repositories/madar-gitops?api-version=7.1" '' id)
permit repository "$project_id.$gitops_repository" "{\"pipelines\": [{\"id\": ${pipeline_ids[madar]}, \"authorized\": true}]}"

# CI tags each version and delivers it to the GitOps repository with the pipeline's own token.
# Generated code never sees that token: the job that runs it holds no credentials.
git_namespace=2e9eb7ed-3c0a-47d4-87c1-0ffdd275fd87
contribute_and_tag=36 # GenericContribute (4) + CreateTag (32)
build_service=$(az rest --method get --resource "$devops" --output tsv --query 'value[0].descriptor' \
  --url "https://vssps.dev.azure.com/$organization/_apis/identities?searchFilter=General&filterValue=$project%20Build%20Service%20($organization)&api-version=7.1" | tr -d '\r')
call post "$api/_apis/accesscontrolentries/$git_namespace?api-version=7.1" "{
  \"token\": \"repoV2/$project_id\", \"merge\": true,
  \"accessControlEntries\": [ { \"descriptor\": \"$build_service\", \"allow\": $contribute_and_tag, \"deny\": 0 } ]
}" 'length(value)' > /dev/null

# Madar's own repositories follow the rule Madar gives every app: main changes only through a pull
# request that links a work item and whose pipeline passed.
require_work_item=40e92b44-2fe1-4dd6-b3d8-74a9c21d0c6e
build_validation=0609b952-1397-4640-95ec-e00a01b2c241
policies=$(call get "$api/$project/_apis/policy/configurations?api-version=7.1" '' \
  "value[].join(':', [type.id, to_string(settings.scope[0].repositoryId), to_string(settings.scope[0].refName)])")
policy() { # type, repository id, JSON settings without scope
  if ! grep -qx "$1:$2:refs/heads/main" <<< "$policies"; then
    call post "$api/$project/_apis/policy/configurations?api-version=7.1" "{
      \"isEnabled\": true, \"isBlocking\": true, \"type\": { \"id\": \"$1\" },
      \"settings\": { $3 \"scope\": [ { \"repositoryId\": \"$2\", \"refName\": \"refs/heads/main\", \"matchKind\": \"Exact\" } ] }
    }" id > /dev/null
  fi
}
for repository in madar madar-gitops madar-template; do
  repository_id=$(call get "$api/$project/_apis/git/repositories/$repository?api-version=7.1" '' id)
  policy "$require_work_item" "$repository_id" ''
  policy "$build_validation" "$repository_id" "\"buildDefinitionId\": ${pipeline_ids[$repository]},
    \"displayName\": \"$repository\", \"queueOnSourceUpdateOnly\": true, \"validDuration\": 0,"
done

# CI delivers each Madar version by pushing its image tag to madar-gitops main, so the build service
# may push past those policies there, and only there. Branch names are UTF-16LE in hex: main.
policy_exempt=128 # PolicyExempt: bypass policies when pushing
call post "$api/_apis/accesscontrolentries/$git_namespace?api-version=7.1" "{
  \"token\": \"repoV2/$project_id/$gitops_repository/refs/heads/6d00610069006e00\", \"merge\": true,
  \"accessControlEntries\": [ { \"descriptor\": \"$build_service\", \"allow\": $policy_exempt, \"deny\": 0 } ]
}" 'length(value)' > /dev/null

# Madar creates repositories, pipelines, branch policies and work items for every app.
madar=$(az identity show --resource-group rg-madar-prod --name id-madar-prod --query principalId --output tsv | tr -d '\r')
call post "https://vsaex.dev.azure.com/$organization/_apis/serviceprincipalentitlements?api-version=7.1-preview.1" "{
  \"accessLevel\": { \"accountLicenseType\": \"express\" },
  \"servicePrincipal\": { \"origin\": \"aad\", \"originId\": \"$madar\", \"subjectKind\": \"servicePrincipal\" },
  \"projectEntitlements\": [ { \"group\": { \"groupType\": \"projectAdministrator\" },
    \"projectRef\": { \"id\": \"$project_id\" } } ]
}" 'operationResult.isSuccess'

echo "Azure DevOps is ready: $api/$project"

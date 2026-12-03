// Identities behind the Azure DevOps service connections. Azure DevOps signs in through workload
// identity federation: no secret exists. platform/devops.sh creates each connection, then lets only
// that connection use its identity, because Azure DevOps chooses the issuer and subject.

param location string
param registryName string
param containerEnvironmentName string
param environmentUserRoleId string

@description('One connection per environment, used by every project deployed to it.')
param environments string[]

var connections = concat(['madar-factory', 'madar-registry'], map(environments, e => 'madar-${e}'))
var acrPushRoleId = '8311e382-0749-4cb8-b61a-304f252e45ec'

resource identities 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = [for connection in connections: {
  name: 'id-pipeline-${connection}'
  location: location
}]

resource registry 'Microsoft.ContainerRegistry/registries@2023-07-01' existing = {
  name: registryName
}

// Publishing images is all the registry connection can do.
resource push 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(registry.id, identities[1].id, acrPushRoleId)
  scope: registry
  properties: {
    principalId: identities[1].properties.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', acrPushRoleId)
  }
}

resource containers 'Microsoft.App/managedEnvironments@2024-03-01' existing = {
  name: containerEnvironmentName
}

// Environment connections may place apps in the shared Container Apps environment, nothing more.
resource join 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for (environment, i) in environments: {
  name: guid(containers.id, identities[i + 2].id, environmentUserRoleId)
  scope: containers
  properties: {
    principalId: identities[i + 2].properties.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: environmentUserRoleId
  }
}]

output connections array = [for (connection, i) in connections: {
  name: connection
  clientId: identities[i].properties.clientId
  principalId: identities[i].properties.principalId
}]

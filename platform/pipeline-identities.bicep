// Identities behind the Azure DevOps service connections. Azure DevOps signs in through workload
// identity federation: no secret exists. platform/devops.sh creates each connection, then lets only
// that connection use its identity, because Azure DevOps chooses the issuer and subject.

param location string
param registryName string
param containerEnvironmentName string
param environmentUserRoleId string
param logAnalyticsWorkspaceId string

@description('One connection per environment, used by every project deployed to it.')
param environments string[]

// madar-quality comes last so that the other indexes stay as they are.
var connections = concat(['madar-factory', 'madar-registry'], map(environments, e => 'madar-${e}'), ['madar-quality'])
var quality = length(connections) - 1
var acrPushRoleId = '8311e382-0749-4cb8-b61a-304f252e45ec'
var keyVaultSecretsUserRoleId = '4633458b-17de-408a-b874-0445c86b69e6'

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

// Tokens for outside services that a pipeline needs, such as SonarQube Cloud. Nothing else lives here.
resource vault 'Microsoft.KeyVault/vaults@2023-07-01' = {
  name: 'kv-pipe-${uniqueString(resourceGroup().id)}'
  location: location
  properties: {
    tenantId: tenant().tenantId
    sku: { family: 'A', name: 'standard' }
    enableRbacAuthorization: true
    enableSoftDelete: true
    enablePurgeProtection: true
    softDeleteRetentionInDays: 90
  }
}

resource vaultAudit 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'audit'
  scope: vault
  properties: {
    workspaceId: logAnalyticsWorkspaceId
    logs: [{ categoryGroup: 'audit', enabled: true }]
  }
}

// Reading these tokens is all the quality connection can do.
resource readTokens 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(vault.id, identities[quality].id, keyVaultSecretsUserRoleId)
  scope: vault
  properties: {
    principalId: identities[quality].properties.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', keyVaultSecretsUserRoleId)
  }
}

output vaultName string = vault.name

output connections array = [for (connection, i) in connections: {
  name: connection
  clientId: identities[i].properties.clientId
  principalId: identities[i].properties.principalId
}]

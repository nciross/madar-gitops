targetScope = 'subscription'

@description('Azure region of the platform and every project.')
param location string

@description('Madar image tag for the database job. Empty until the first image is published.')
param imageTag string = ''

@description('PostgreSQL compute size.')
param databaseSku { name: string, tier: string } = { name: 'Standard_B1ms', tier: 'Burstable' }

@description('Region of the database. France Central refused the smallest size for this subscription, and West Europe takes no new customers.')
param databaseLocation string = 'northeurope'

@description('Azure DevOps organization where Madar creates the projects.')
param devOpsOrganization string = 'madar-factory'

@description('Model that writes the applications.')
param aiModel { name: string, version: string } = { name: 'gpt-5-nano', version: '2025-08-07' }

param aiCapacity int = 50

var projects = loadJsonContent('projects.json')

// Only Madar calls the model and Azure DevOps.
var aiName = 'aif-madar-${uniqueString(group.id)}'
var madarTags = {
  aiEndpoint: 'https://${aiName}.openai.azure.com'
  aiDeployment: aiModel.name
  devOpsOrganization: devOpsOrganization
}

resource group 'Microsoft.Resources/resourceGroups@2024-03-01' = {
  name: 'rg-madar-factory'
  location: location
}

module shared 'shared.bicep' = {
  name: 'shared'
  scope: group
  params: { location: location, databaseSku: databaseSku, databaseLocation: databaseLocation }
}

resource projectGroups 'Microsoft.Resources/resourceGroups@2024-03-01' = [for project in projects: {
  name: 'rg-${project.name}-${project.environment}'
  location: location
}]

var environments = ['test', 'prod']
var ownerRoleId = '8e3af657-a8ff-443c-a75c-2fe8c4bcb635'

// Lets a pipeline place an app in the shared environment without managing it.
resource environmentUser 'Microsoft.Authorization/roleDefinitions@2022-04-01' = {
  name: guid(subscription().id, 'madar-container-environment-user')
  properties: {
    roleName: 'Madar Container Apps environment user'
    description: 'Create container apps and jobs in a Container Apps environment.'
    type: 'CustomRole'
    assignableScopes: [subscription().id]
    permissions: [
      { actions: ['Microsoft.App/managedEnvironments/read', 'Microsoft.App/managedEnvironments/join/action'] }
    ]
  }
}

module pipelineIdentities 'pipeline-identities.bicep' = {
  name: 'pipeline-identities'
  scope: group
  params: {
    location: location
    registryName: shared.outputs.registryName
    containerEnvironmentName: last(split(shared.outputs.platformTags.containerEnvironmentId, '/'))
    environmentUserRoleId: environmentUser.id
    environments: environments
    logAnalyticsWorkspaceId: shared.outputs.logAnalyticsWorkspaceId
  }
}

var factoryConnection = pipelineIdentities.outputs.connections[0]

// The platform connection creates resource groups, identities, role assignments and app registrations.
resource factoryOwner 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(subscription().id, 'id-pipeline-madar-factory', ownerRoleId)
  properties: {
    principalId: factoryConnection.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', ownerRoleId)
  }
}

module deployers 'project-deployer.bicep' = [for (project, i) in projects: {
  name: 'deployer-${project.name}-${project.environment}'
  scope: projectGroups[i]
  params: {
    principalId: pipelineIdentities.outputs.connections[2 + indexOf(environments, project.environment)].principalId
  }
}]

module projectResources 'project.bicep' = [for (project, i) in projects: {
  name: 'project-${project.name}-${project.environment}'
  scope: projectGroups[i]
  params: {
    location: location
    ownerIds: [factoryConnection.principalId]
    name: project.name
    displayName: project.displayName
    environment: project.environment
    appRoles: project.?appRoles ?? []
    localRedirectUris: project.?localRedirectUris ?? []
    defaultDomain: shared.outputs.defaultDomain
    logAnalyticsWorkspaceId: shared.outputs.logAnalyticsWorkspaceId
  }
}]

module identities 'identity.bicep' = [for (project, i) in projects: {
  name: 'identity-${project.name}-${project.environment}'
  scope: projectGroups[i]
  params: {
    name: 'id-${project.name}-${project.environment}'
    location: location
    vaultName: projectResources[i].outputs.vaultName
    tags: union(
      shared.outputs.platformTags,
      projectResources[i].outputs.tags,
      project.name == 'madar' ? madarTags : {}
    )
  }
}]

module access 'access.bicep' = [for (project, i) in projects: {
  name: 'access-${project.name}-${project.environment}'
  scope: group
  params: { registryName: shared.outputs.registryName, principalId: identities[i].outputs.principalId }
}]

module ai 'ai.bicep' = [for (project, i) in projects: if (project.name == 'madar') {
  name: 'ai-${project.name}'
  scope: group
  params: {
    name: aiName
    location: location
    model: aiModel
    capacity: aiCapacity
    principalId: identities[i].outputs.principalId
  }
}]

module databaseJob 'database-job.bicep' = if (!empty(imageTag)) {
  name: 'database-job'
  scope: group
  params: {
    location: location
    image: '${shared.outputs.platformTags.registry}/madar:${imageTag}'
    registry: shared.outputs.platformTags.registry
    identityId: shared.outputs.databaseAdminId
    identityClientId: shared.outputs.databaseAdminClientId
    identityName: shared.outputs.databaseAdminName
    containerEnvironmentId: shared.outputs.platformTags.containerEnvironmentId
    databaseHost: shared.outputs.platformTags.databaseHost
    databaseName: shared.outputs.platformTags.databaseName
    projects: [for (project, i) in projects: {
      role: identities[i].outputs.name
      objectId: identities[i].outputs.principalId
      schema: project.schema
    }]
  }
}

output registryName string = shared.outputs.registryName
output connections array = pipelineIdentities.outputs.connections
output pipelineVaultName string = pipelineIdentities.outputs.vaultName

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
param devOpsOrganization string = 'madar-platform'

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
  name: 'rg-madar-platform'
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

module projectResources 'project.bicep' = [for (project, i) in projects: {
  name: 'project-${project.name}-${project.environment}'
  scope: projectGroups[i]
  params: {
    location: location
    name: project.name
    displayName: project.displayName
    environment: project.environment
    appRoles: project.?appRoles ?? []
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

targetScope = 'subscription'

@description('Azure region of the platform and every project.')
param location string

@description('Madar image tag for the database job. Empty until the first image is published.')
param imageTag string = ''

@description('PostgreSQL compute size.')
param databaseSku { name: string, tier: string } = { name: 'Standard_B2s', tier: 'Burstable' }

var projects = loadJsonContent('projects.json')

resource group 'Microsoft.Resources/resourceGroups@2024-03-01' = {
  name: 'rg-madar-platform'
  location: location
}

module shared 'shared.bicep' = {
  name: 'shared'
  scope: group
  params: { location: location, databaseSku: databaseSku }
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
    tags: union(shared.outputs.platformTags, projectResources[i].outputs.tags)
  }
}]

module access 'access.bicep' = [for (project, i) in projects: {
  name: 'access-${project.name}-${project.environment}'
  scope: group
  params: { registryName: shared.outputs.registryName, principalId: identities[i].outputs.principalId }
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

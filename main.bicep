targetScope = 'resourceGroup'

@description('Application name used in resource names and as the image repository.')
@minLength(2)
@maxLength(23)
param appName string

@allowed(['test', 'prod'])
param environment string

@description('Image tag to run. Changing it is how a version is deployed.')
param imageTag string

@description('The pipeline first runs with false, migrates the database, then runs with true.')
param deployApp bool = true

@description('0 costs nothing while nobody uses the application; the first visit then takes a few seconds.')
param minReplicas int = 0

param location string = resourceGroup().location

// Created by the Madar platform, with the app registration, the database role and all permissions.
resource identity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' existing = {
  name: 'id-${appName}-${environment}'
}

// Addresses and public identifiers the platform published on the identity. None is a secret.
var platform = identity.tags
var image = '${platform.registry}/${appName}:${imageTag}'
var settings = [
  { name: 'KeyVault__Uri', value: platform.keyVaultUri }
  { name: 'AZURE_TOKEN_CREDENTIALS', value: 'ManagedIdentityCredential' }
  { name: 'AZURE_CLIENT_ID', value: identity.properties.clientId }
  { name: 'AzureAd__TenantId', value: tenant().tenantId }
  { name: 'AzureAd__ClientId', value: platform.entraClientId }
  { name: 'AzureAd__Scope', value: platform.entraScope }
  {
    name: 'ConnectionStrings__appdb'
    value: 'Host=${platform.databaseHost};Database=${platform.databaseName};Username=${identity.name};SSL Mode=VerifyFull'
  }
  { name: 'Platform__AppsDomain', value: platform.appsDomain }
  { name: 'Platform__DevOpsOrganization', value: platform.?devOpsOrganization ?? '' }
  { name: 'Platform__AiEndpoint', value: platform.?aiEndpoint ?? '' }
  { name: 'Platform__AiDeployment', value: platform.?aiDeployment ?? '' }
  { name: 'ASPNETCORE_FORWARDEDHEADERS_ENABLED', value: 'true' }
]
var registries = [{ server: platform.registry, identity: identity.id }]
var resources = { cpu: json('0.25'), memory: '0.5Gi' }

resource migration 'Microsoft.App/jobs@2024-03-01' = {
  name: 'job-${appName}-${environment}'
  location: location
  identity: { type: 'UserAssigned', userAssignedIdentities: { '${identity.id}': {} } }
  properties: {
    environmentId: platform.containerEnvironmentId
    configuration: {
      triggerType: 'Manual'
      manualTriggerConfig: { parallelism: 1, replicaCompletionCount: 1 }
      replicaTimeout: 600
      replicaRetryLimit: 0
      registries: registries
    }
    template: {
      containers: [{ name: 'migrate', image: image, args: ['migrate'], env: settings, resources: resources }]
    }
  }
}

resource app 'Microsoft.App/containerApps@2024-03-01' = if (deployApp) {
  name: 'ca-${appName}-${environment}'
  location: location
  identity: { type: 'UserAssigned', userAssignedIdentities: { '${identity.id}': {} } }
  properties: {
    environmentId: platform.containerEnvironmentId
    configuration: {
      ingress: { external: true, targetPort: 8080, allowInsecure: false }
      registries: registries
    }
    template: {
      containers: [
        {
          name: 'app'
          image: image
          env: settings
          resources: resources
          probes: [
            { type: 'Readiness', httpGet: { path: '/health', port: 8080 } }
            { type: 'Liveness', httpGet: { path: '/alive', port: 8080 } }
          ]
        }
      ]
      scale: { minReplicas: minReplicas, maxReplicas: 3 }
    }
  }
}

output appName string = 'ca-${appName}-${environment}'
output migrationJobName string = migration.name

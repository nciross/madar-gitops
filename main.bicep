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

@description('Microsoft Entra application (client) ID. Not a secret.')
param entraClientId string

param containerEnvironmentId string
param registryName string
param registryResourceGroup string
param logAnalyticsWorkspaceId string
param location string = resourceGroup().location

var keyVaultSecretsUserRoleId = '4633458b-17de-408a-b874-0445c86b69e6'
var image = '${registryName}.azurecr.io/${appName}:${imageTag}'
var settings = [
  { name: 'KeyVault__Uri', value: vault.properties.vaultUri }
  { name: 'AZURE_CLIENT_ID', value: identity.properties.clientId }
  { name: 'AzureAd__TenantId', value: tenant().tenantId }
  { name: 'AzureAd__ClientId', value: entraClientId }
  { name: 'ASPNETCORE_FORWARDEDHEADERS_ENABLED', value: 'true' }
]
var registries = [{ server: '${registryName}.azurecr.io', identity: identity.id }]
var resources = { cpu: json('0.25'), memory: '0.5Gi' }

resource identity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: 'id-${appName}-${environment}'
  location: location
}

resource vault 'Microsoft.KeyVault/vaults@2023-07-01' = {
  name: 'kv-${uniqueString(resourceGroup().id, appName, environment)}'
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

// The application can read secrets and nothing else.
resource readSecrets 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(vault.id, identity.id, keyVaultSecretsUserRoleId)
  scope: vault
  properties: {
    principalId: identity.properties.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', keyVaultSecretsUserRoleId)
  }
}

resource auditLog 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'audit'
  scope: vault
  properties: {
    workspaceId: logAnalyticsWorkspaceId
    logs: [
      { categoryGroup: 'audit', enabled: true }
    ]
  }
}

module pullImages 'modules/registry-pull.bicep' = {
  name: 'pull-${appName}-${environment}'
  scope: az.resourceGroup(registryResourceGroup)
  params: {
    registryName: registryName
    principalId: identity.properties.principalId
  }
}

resource migration 'Microsoft.App/jobs@2024-03-01' = {
  name: 'job-${appName}-${environment}'
  location: location
  identity: { type: 'UserAssigned', userAssignedIdentities: { '${identity.id}': {} } }
  properties: {
    environmentId: containerEnvironmentId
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
  dependsOn: [pullImages, readSecrets]
}

resource app 'Microsoft.App/containerApps@2024-03-01' = if (deployApp) {
  name: 'ca-${appName}-${environment}'
  location: location
  identity: { type: 'UserAssigned', userAssignedIdentities: { '${identity.id}': {} } }
  properties: {
    environmentId: containerEnvironmentId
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
      scale: { minReplicas: environment == 'prod' ? 1 : 0, maxReplicas: 3 }
    }
  }
  dependsOn: [pullImages, readSecrets]
}

output keyVaultName string = vault.name
output appName string = 'ca-${appName}-${environment}'
output migrationJobName string = migration.name

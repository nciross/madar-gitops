param location string
param databaseSku { name: string, tier: string }

@description('The smallest database size is not offered to every subscription in every region.')
param databaseLocation string

var suffix = uniqueString(resourceGroup().id)
var databaseName = 'appdb'

resource logs 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: 'log-madar'
  location: location
  properties: { sku: { name: 'PerGB2018' }, retentionInDays: 30 }
}

resource registry 'Microsoft.ContainerRegistry/registries@2023-07-01' = {
  name: 'crmadar${suffix}'
  location: location
  sku: { name: 'Basic' }
  properties: { adminUserEnabled: false }
}

resource containers 'Microsoft.App/managedEnvironments@2024-03-01' = {
  name: 'cae-madar'
  location: location
  properties: {
    workloadProfiles: [{ name: 'Consumption', workloadProfileType: 'Consumption' }]
    appLogsConfiguration: { destination: 'azure-monitor' }
  }
}

resource containerLogs 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'logs'
  scope: containers
  properties: {
    workspaceId: logs.id
    logs: [{ categoryGroup: 'allLogs', enabled: true }]
  }
}

resource databaseAdmin 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: 'id-madar-database-admin'
  location: location
}

module databaseAdminPull 'access.bicep' = {
  name: 'access-database-admin'
  params: { registryName: registry.name, principalId: databaseAdmin.properties.principalId }
}

// Microsoft Entra sign-in only, and TLS is required: there is no password to leak. A private network would add
// a load balancer and public IP addresses to the bill, so the server is reachable from Azure services instead.
resource server 'Microsoft.DBforPostgreSQL/flexibleServers@2024-08-01' = {
  name: 'psql-madar-${uniqueString(resourceGroup().id, databaseLocation)}'
  location: databaseLocation
  sku: databaseSku
  properties: {
    version: '17'
    storage: { storageSizeGB: 32, autoGrow: 'Enabled' }
    backup: { backupRetentionDays: 7, geoRedundantBackup: 'Disabled' }
    authConfig: { activeDirectoryAuth: 'Enabled', passwordAuth: 'Disabled', tenantId: tenant().tenantId }
    network: { publicNetworkAccess: 'Enabled' }
  }
}

resource fromAzure 'Microsoft.DBforPostgreSQL/flexibleServers/firewallRules@2024-08-01' = {
  parent: server
  name: 'AllowAzureServices'
  properties: { startIpAddress: '0.0.0.0', endIpAddress: '0.0.0.0' }
}

module serverAdmin 'database-admin.bicep' = {
  name: 'database-admin'
  params: {
    serverName: server.name
    principalId: databaseAdmin.properties.principalId
    principalName: databaseAdmin.name
  }
  // The server accepts one change at a time.
  dependsOn: [database]
}

resource database 'Microsoft.DBforPostgreSQL/flexibleServers/databases@2024-08-01' = {
  parent: server
  name: databaseName
  dependsOn: [fromAzure]
}

output registryName string = registry.name
output logAnalyticsWorkspaceId string = logs.id
output defaultDomain string = containers.properties.defaultDomain
output databaseAdminId string = databaseAdmin.id
output databaseAdminName string = databaseAdmin.name
output databaseAdminClientId string = databaseAdmin.properties.clientId

@description('What every project may know. Addresses only, no secret.')
output platformTags object = {
  registry: registry.properties.loginServer
  containerEnvironmentId: containers.id
  databaseHost: server.properties.fullyQualifiedDomainName
  databaseName: databaseName
  appsDomain: containers.properties.defaultDomain
}

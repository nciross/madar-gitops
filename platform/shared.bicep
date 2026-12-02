param location string
param databaseSku { name: string, tier: string }

var suffix = uniqueString(resourceGroup().id)
var databaseName = 'appdb'

resource logs 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: 'log-madar'
  location: location
  properties: { sku: { name: 'PerGB2018' }, retentionInDays: 90 }
}

resource registry 'Microsoft.ContainerRegistry/registries@2023-07-01' = {
  name: 'crmadar${suffix}'
  location: location
  sku: { name: 'Basic' }
  properties: { adminUserEnabled: false }
}

resource network 'Microsoft.Network/virtualNetworks@2023-11-01' = {
  name: 'vnet-madar'
  location: location
  properties: {
    addressSpace: { addressPrefixes: ['10.20.0.0/16'] }
    subnets: [
      {
        name: 'apps'
        properties: {
          addressPrefix: '10.20.0.0/23'
          delegations: [{ name: 'apps', properties: { serviceName: 'Microsoft.App/environments' } }]
        }
      }
      {
        name: 'database'
        properties: {
          addressPrefix: '10.20.2.0/28'
          delegations: [{ name: 'database', properties: { serviceName: 'Microsoft.DBforPostgreSQL/flexibleServers' } }]
        }
      }
    ]
  }
}

resource zone 'Microsoft.Network/privateDnsZones@2020-06-01' = {
  name: 'madar.private.postgres.database.azure.com'
  location: 'global'
}

resource zoneLink 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2020-06-01' = {
  parent: zone
  name: 'madar'
  location: 'global'
  properties: { registrationEnabled: false, virtualNetwork: { id: network.id } }
}

resource containers 'Microsoft.App/managedEnvironments@2024-03-01' = {
  name: 'cae-madar'
  location: location
  properties: {
    vnetConfiguration: { infrastructureSubnetId: network.properties.subnets[0].id }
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

// Private network only, Microsoft Entra sign-in only: there is no password to leak.
resource server 'Microsoft.DBforPostgreSQL/flexibleServers@2024-08-01' = {
  name: 'psql-madar-${suffix}'
  location: location
  sku: databaseSku
  properties: {
    version: '17'
    storage: { storageSizeGB: 32, autoGrow: 'Enabled' }
    backup: { backupRetentionDays: 14, geoRedundantBackup: 'Disabled' }
    authConfig: { activeDirectoryAuth: 'Enabled', passwordAuth: 'Disabled', tenantId: tenant().tenantId }
    network: {
      delegatedSubnetResourceId: network.properties.subnets[1].id
      privateDnsZoneArmResourceId: zone.id
    }
  }
  dependsOn: [zoneLink]
}

module serverAdmin 'database-admin.bicep' = {
  name: 'database-admin'
  params: {
    serverName: server.name
    principalId: databaseAdmin.properties.principalId
    principalName: databaseAdmin.name
  }
}

resource database 'Microsoft.DBforPostgreSQL/flexibleServers/databases@2024-08-01' = {
  parent: server
  name: databaseName
  dependsOn: [serverAdmin]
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
}

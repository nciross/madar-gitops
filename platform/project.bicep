extension microsoftGraphV1

param location string

@description('Service principals that may update the app registration, such as the platform pipeline.')
param ownerIds string[]
param name string
param displayName string
param environment string
param appRoles string[]
@description('Where a developer runs the app on their own machine, so sign-in works there. Only Madar has one: generated apps never do.')
param localRedirectUris string[] = []
param defaultDomain string
param logAnalyticsWorkspaceId string

var registrationName = '${name}-${environment}'
var scopeName = 'access_as_user'
var identifierUri = 'api://${tenant().tenantId}/${registrationName}'

// Single sign-on. A public client with PKCE: no client secret exists.
resource registration 'Microsoft.Graph/applications@v1.0' = {
  uniqueName: 'madar-${registrationName}'
  displayName: environment == 'prod' ? displayName : '${displayName} (${environment})'
  signInAudience: 'AzureADMyOrg'
  owners: { relationships: ownerIds }
  identifierUris: [identifierUri]
  spa: { redirectUris: concat(['https://ca-${registrationName}.${defaultDomain}'], localRedirectUris) }
  api: {
    requestedAccessTokenVersion: 2
    oauth2PermissionScopes: [
      {
        id: guid(registrationName, scopeName)
        value: scopeName
        type: 'User'
        isEnabled: true
        adminConsentDisplayName: 'Use ${displayName}'
        adminConsentDescription: 'Lets the signed-in user use ${displayName}.'
        userConsentDisplayName: 'Use ${displayName}'
        userConsentDescription: 'Lets you use ${displayName}.'
      }
    ]
  }
  appRoles: [for role in appRoles: {
    id: guid(registrationName, role)
    value: role
    displayName: role
    description: role
    allowedMemberTypes: ['User']
    isEnabled: true
  }]
}

resource enterpriseApplication 'Microsoft.Graph/servicePrincipals@v1.0' = {
  appId: registration.appId
  owners: { relationships: ownerIds }
}

resource vault 'Microsoft.KeyVault/vaults@2023-07-01' = {
  name: 'kv-${uniqueString(resourceGroup().id, name, environment)}'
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

resource auditLog 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'audit'
  scope: vault
  properties: {
    workspaceId: logAnalyticsWorkspaceId
    logs: [{ categoryGroup: 'audit', enabled: true }]
  }
}

output vaultName string = vault.name

@description('What the project needs to know about itself. Identifiers only, no secret.')
output tags object = {
  keyVaultUri: vault.properties.vaultUri
  entraClientId: registration.appId
  entraScope: '${identifierUri}/${scopeName}'
}

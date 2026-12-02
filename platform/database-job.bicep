param location string
param image string
param registry string
param identityId string
param identityClientId string
param identityName string
param containerEnvironmentId string
param databaseHost string
param databaseName string
param projects array

resource job 'Microsoft.App/jobs@2024-03-01' = {
  name: 'job-madar-databases'
  location: location
  identity: { type: 'UserAssigned', userAssignedIdentities: { '${identityId}': {} } }
  properties: {
    environmentId: containerEnvironmentId
    configuration: {
      triggerType: 'Manual'
      manualTriggerConfig: { parallelism: 1, replicaCompletionCount: 1 }
      replicaTimeout: 600
      replicaRetryLimit: 0
      registries: [{ server: registry, identity: identityId }]
    }
    template: {
      containers: [
        {
          name: 'provision'
          image: image
          args: ['provision-databases']
          resources: { cpu: json('0.25'), memory: '0.5Gi' }
          env: [
            { name: 'AZURE_CLIENT_ID', value: identityClientId }
            { name: 'AZURE_TOKEN_CREDENTIALS', value: 'ManagedIdentityCredential' }
            { name: 'Provisioning__ConnectionString', value: 'Host=${databaseHost};Username=${identityName};SSL Mode=VerifyFull' }
            { name: 'Provisioning__Database', value: databaseName }
            { name: 'Provisioning__Projects', value: string(projects) }
          ]
        }
      ]
    }
  }
}

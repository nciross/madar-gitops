using '../main.bicep'

param appName = 'madar'
param environment = 'prod'

// The version that runs. Changing this line deploys it.
param imageTag = '0.1.1'

// Supplied by the pipeline from the madar-platform-prod variable group.
param entraClientId = readEnvironmentVariable('ENTRA_CLIENT_ID', '')
param containerEnvironmentId = readEnvironmentVariable('CONTAINER_ENVIRONMENT_ID', '')
param registryName = readEnvironmentVariable('REGISTRY_NAME', '')
param registryResourceGroup = readEnvironmentVariable('REGISTRY_RESOURCE_GROUP', '')
param logAnalyticsWorkspaceId = readEnvironmentVariable('LOG_ANALYTICS_WORKSPACE_ID', '')

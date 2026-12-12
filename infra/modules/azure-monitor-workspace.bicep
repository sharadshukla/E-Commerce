targetScope = 'resourceGroup'

@description('Azure Monitor workspace name')
param workspaceName string

@description('Azure region')
param location string = resourceGroup().location

resource metricsWorkspace 'Microsoft.Monitor/accounts@2023-04-03' = {
  name: workspaceName
  location: location
  properties: {
    publicNetworkAccess: 'Enabled'
  }
  tags: {
    project: 'ecommerce-aks'
    lifecycle: 'disposable'
    component: 'prometheus-metrics'
  }
}

output workspaceId string = metricsWorkspace.id
output workspaceName string = metricsWorkspace.name

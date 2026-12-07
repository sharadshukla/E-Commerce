targetScope = 'resourceGroup'

@description('Azure Managed Grafana instance name')
param grafanaName string

@description('Azure region')
param location string = resourceGroup().location

@description('Dedicated Azure Monitor workspace name')
param metricsWorkspaceName string

@description('Dedicated Azure Monitor workspace resource ID')
param metricsWorkspaceId string

// The workspace is created separately by the metrics workspace module.
resource metricsWorkspace 'Microsoft.Monitor/accounts@2023-04-03' existing = {
  name: metricsWorkspaceName
}

resource grafana 'Microsoft.Dashboard/grafana@2025-08-01' = {
  name: grafanaName
  location: location

  sku: {
    name: 'Standard'
  }

  identity: {
    type: 'SystemAssigned'
  }

  properties: {
    apiKey: 'Disabled'
    publicNetworkAccess: 'Enabled'
    grafanaIntegrations: {
      azureMonitorWorkspaceIntegrations: [
        {
          azureMonitorWorkspaceResourceId: metricsWorkspaceId
        }
      ]
    }
  }

  tags: {
    project: 'ecommerce-aks'
    lifecycle: 'disposable'
    component: 'metrics-visualization'
  }
}

// Grant Grafana read access only to the project-owned metrics workspace.
resource grafanaMetricsReader 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(metricsWorkspace.id, grafana.id, 'MonitoringDataReader')
  scope: metricsWorkspace
  properties: {
    roleDefinitionId: subscriptionResourceId(
      'Microsoft.Authorization/roleDefinitions',
      'b0d8363b-8ddd-447d-831f-62ca05bff136'
    )
    principalId: grafana.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

output grafanaId string = grafana.id
output grafanaPrincipalId string = grafana.identity.principalId

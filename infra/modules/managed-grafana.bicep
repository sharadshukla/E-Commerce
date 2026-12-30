targetScope = 'resourceGroup'

@description('Azure Managed Grafana instance name')
param grafanaName string

@description('Azure region')
param location string = resourceGroup().location

@description('Dedicated Azure Monitor workspace name')
param metricsWorkspaceName string

@description('Dedicated Azure Monitor workspace resource ID')
param metricsWorkspaceId string

@description('Dedicated Log Analytics workspace name')
param logAnalyticsWorkspaceName string

@description('Object ID of the persistent Microsoft Entra security group for Grafana administrators')
param grafanaAdminGroupObjectId string

// The workspace is created separately by the metrics workspace module.
resource metricsWorkspace 'Microsoft.Monitor/accounts@2023-04-03' existing = {
  name: metricsWorkspaceName
}

// Reference the existing (law-ecommerce-aks) Log Analytics workspace.
resource logAnalyticsWorkspace 'Microsoft.OperationalInsights/workspaces@2023-09-01' existing = {
  name: logAnalyticsWorkspaceName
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

// Grant Grafana read access to the existing (law-ecommerce-aks) Log Analytics workspace.
resource grafanaLogsReader 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(logAnalyticsWorkspace.id, grafana.id, 'LogAnalyticsReader')
  scope: logAnalyticsWorkspace
  properties: {
    roleDefinitionId: subscriptionResourceId(
      'Microsoft.Authorization/roleDefinitions',
      '73c42c96-874c-492b-b04d-ab87d138a893'
    )
    principalId: grafana.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

// Grant administrative access to the designated Entra security group, not to
// the Azure DevOps service principal or an individual user's object ID.
resource grafanaAdmins 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(grafana.id, grafanaAdminGroupObjectId, 'GrafanaAdmin')
  scope: grafana
  properties: {
    roleDefinitionId: subscriptionResourceId(
      'Microsoft.Authorization/roleDefinitions',
      '22926164-76b3-42b3-bc55-97df8dab3e41'
    )
    principalId: grafanaAdminGroupObjectId
    principalType: 'Group'
  }
}

output grafanaId string = grafana.id
output grafanaPrincipalId string = grafana.identity.principalId

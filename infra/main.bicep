targetScope = 'resourceGroup'

@description('Deploy Azure Container Registry')
param deployAcr bool = true

@description('Deploy Azure Kubernetes Service')
param deployAks bool = true

@description('Object ID of the Microsoft Entra group for AKS administrators')
param aksAdminGroupObjectId string

@description('Azure region for the resources')
param location string = resourceGroup().location

@description('Azure Container Registry name')
param acrName string

@description('Email recipient for E-Commerce monitoring alerts')
@secure()
param alertEmail string


resource acr 'Microsoft.ContainerRegistry/registries@2023-07-01' = if (deployAcr) {
  name: acrName
  location: location
  sku: {
    name: 'Basic'
  }
  properties: {
    adminUserEnabled: false
  }
}

output acrLoginServer string? = deployAcr ? acr!.properties.loginServer : null

@description('Name of the AKS cluster')
param aksName string = 'ecommerce-aks'

module aks './modules/aks.bicep' = if (deployAks) {
  name: 'aks-deployment'
  params: {
    aksName: aksName
    aksAdminGroupObjectId: aksAdminGroupObjectId
    location: location
    nodeVmSize: 'Standard_D2as_v6'
    minNodeCount: 1
    maxNodeCount: 3
  }
}

output aksClusterName string? = deployAks ? aks!.outputs.aksClusterName : null

module acrPullRole './modules/acr-pull-role.bicep' = if (deployAcr && deployAks) {
  name: 'aks-acr-pull-role'
  params: {
    acrName: acrName
    kubeletObjectId: aks!.outputs.aksKubeletObjectId
  }
  dependsOn: [
    acr
  ]
}

@description('Log Analytics workspace for AKS observability')
param logAnalyticsWorkspaceName string = 'law-ecommerce-aks'

// Provision application-scoped monitoring infrastructure.
module logAnalytics './modules/log-analytics.bicep' = if (deployAks) {
  name: 'log-analytics-deployment'
  params: {
    workspaceName: logAnalyticsWorkspaceName
    location: location
    retentionInDays: 30
  }
}

// Return the workspace ID only when monitoring infrastructure is deployed.
output logAnalyticsWorkspaceId string? = deployAks ? logAnalytics!.outputs.workspaceId : null


// Container Insights is deliberately enabled ONCE by the infrastructure pipeline
// using `az aks enable-addons --addons monitoring --data-collection-settings`.
// Azure owns the generated Container Insights DCR and its association.
// Do not also deploy modules/container-insights-dcr.bicep: that would create a competing DCR.

// Provision a scheduled query alert for AKS container restarts.
module monitoringAlerts './modules/monitoring-alerts.bicep' = if (deployAks) {
  name: 'monitoring-alerts-deployment'
  params: {
    location: location
    workspaceId: logAnalytics!.outputs.workspaceId
    alertEmail: alertEmail
  }
}

// Provision a dedicated Azure Monitor workspace for AKS Managed Prometheus metrics
@description('Enable deployment of the dedicated Prometheus metrics workspace')
param deployMetricsWorkspace bool = false

@description('Name of the Azure Monitor workspace for Prometheus metrics')
param metricsWorkspaceName string = 'amw-ecommerce-aks'

module metricsWorkspace './modules/azure-monitor-workspace.bicep' =
if (deployAks && deployMetricsWorkspace) {
  name: 'azure-monitor-workspace-deployment'
  params: {
    workspaceName: metricsWorkspaceName
    location: location
  }
}

output metricsWorkspaceId string? = (deployAks && deployMetricsWorkspace)
? metricsWorkspace!.outputs.workspaceId : null

// Provision Azure Managed Grafana for Prometheus metrics visualization.
// Grafana uses its managed identity to access the dedicated metrics workspace.
@description('Name of the Azure Managed Grafana instance')
param grafanaName string = 'grafana-ecommerce-aks'

@description('Object ID of the persistent Microsoft Entra security group for Grafana administrators')
param grafanaAdminGroupObjectId string = ''

// Grafana is deployed only when the metrics workspace is enabled.
module managedGrafana './modules/managed-grafana.bicep' = if (deployAks && deployMetricsWorkspace) {
  name: 'managed-grafana-deployment'
  params: {
    grafanaName: grafanaName
    location: location
    metricsWorkspaceName: metricsWorkspaceName
    metricsWorkspaceId: metricsWorkspace!.outputs.workspaceId
    grafanaAdminGroupObjectId: grafanaAdminGroupObjectId
    logAnalyticsWorkspaceName: logAnalyticsWorkspaceName
  }
  dependsOn: [
    logAnalytics
  ]
}

output managedGrafanaId string? = (deployAks && deployMetricsWorkspace)
  ? managedGrafana!.outputs.grafanaId
  : null

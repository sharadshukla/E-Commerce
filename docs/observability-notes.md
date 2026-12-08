# E-Commerce v1.4.1 — Managed Prometheus and Grafana

This document records the implementation and verification state of the v1.4.1 metrics-observability milestone. The v1.4.0 logging and alerting baseline is in [observability-v1.4.0-notes.md](observability-v1.4.0-notes.md).

## Contents

- [Scope and status](#scope-and-status)
- [Architecture and resource ownership](#architecture-and-resource-ownership)
- [Pipeline configuration](#pipeline-configuration)
- [Dashboard import](#dashboard-import)
- [Authorization model](#authorization-model)
- [Deployment and cleanup behavior](#deployment-and-cleanup-behavior)
- [Verification evidence](#verification-evidence)
- [Engineering learnings](#engineering-learnings)
- [Operational checks and limitations](#operational-checks-and-limitations)

## Scope and status

v1.4.1 adds a dedicated Azure Monitor Workspace, AKS Managed Prometheus, Azure Managed Grafana, and a reusable four-panel dashboard. It extends Container Insights; it does not replace Log Analytics or the v1.4.0 log collection and alerting.

| Item | Implementation | Evidence/status |
|---|---|---|
| Azure Monitor Workspace | Bicep creates it when metrics deployment is enabled. | Provisioned previously; metrics ingestion validated. |
| AKS Managed Prometheus | Infrastructure pipeline enables it and associates the project workspace. | Metrics ingestion validated. |
| Azure Managed Grafana | Bicep creates it with a system-assigned identity and workspace integration. | Deployment/query access previously validated. |
| Grafana Admin access | Bicep assigns Grafana Admin to the configured persistent Entra group. | Group authorization previously validated. |
| Four-panel dashboard | Source JSON is docs/grafana/ecommerce-aks-workload-dashboard.json. | Manually imported; all panels showed live metrics. |
| Automated dashboard import | infra-deploy.ps1 imports the original JSON by absolute path and verifies dashboard UID and panel count. | Operator confirmed fresh end-to-end import and live panel verification after the latest change. |
| Grafana endpoint | infra-deploy.ps1 queries and prints the endpoint. | Visible in the supplied deployment screenshot. |
| Deployment duration | Script prints elapsed time on success. | Operator confirmed successful deployment duration output. |
| Cleanup | Script targets AKS, ACR, monitoring, agent, and supporting ephemeral resources. | Operator confirmed successful cleanup retest after the workspace-delete --yes change; 26 discovered targets were removed with shared resources preserved. |

## Architecture and resource ownership

~~~mermaid
flowchart TB
    subgraph AKS["AKS"]
        Workloads["Robot Shop pods"]
    end
    Workloads --> Scrape["Managed Prometheus collection"]
    Scrape --> AMW["Azure Monitor Workspace<br/>amw-ecommerce-aks"]
    AMW --> Grafana["Azure Managed Grafana<br/>system-assigned identity"]
    Grafana --> Dashboard["Ready Pods · CPU · Memory · Restarts"]
~~~

Bicep in infra/main.bicep conditionally deploys the metrics workspace and Grafana when AKS and deployMetricsWorkspace are enabled. infra/modules/managed-grafana.bicep:

- Configures Grafana’s Azure Monitor Workspace integration.
- Grants Grafana’s managed identity Monitoring Data Reader on the project workspace.
- Grants Grafana Admin to the configured Entra group at the Grafana resource scope.

The infrastructure template then uses az aks update --enable-azure-monitor-metrics to associate AKS with the workspace. Container Insights is a separate pipeline operation that sends logs and Kubernetes inventory to Log Analytics. See the [v1.4.0 notes](observability-v1.4.0-notes.md) for its DCR, KQL, and alert details.

## Pipeline configuration

Set these Azure DevOps master pipeline variables before running the bootstrap:

| Variable | Required value | Secret? |
|---|---|---|
| deployMetricsWorkspace | true for v1.4.1. The pipeline accepts true/false; Bicep defaults to false. | No |
| grafanaAdminGroupObjectId | Object ID of persistent group sg-ecommerce-grafana-admins. | No |
| aksAdminGroupObjectId | Object ID of the AKS administrator group. | No |
| monitoringAlertEmail | Recipient for the v1.4.0 restart alert. | Yes |

The Grafana Admin group and conditional Azure DevOps role-assignment delegation are prerequisites configured outside Bicep. The pipeline identity must be authorized to create project role assignments at the required scopes. The local operator running infra-deploy.ps1 must sign in as a member of the Grafana Admin group before the post-pipeline import. Allow role-assignment propagation before deployment.

## Dashboard import

The checked-in dashboard has a stable UID and four panels:

1. **Ready Pods** — pods reporting Ready in the robot-shop namespace.
2. **Container CPU Usage by Pod** — CPU usage rates grouped by pod.
3. **Container Memory Usage by Pod** — working-set memory grouped by pod.
4. **Container Restarts (15 min)** — restart increases over a 15-minute window.

After the master pipeline succeeds, the local PowerShell script:

1. Queries and prints the Azure Managed Grafana endpoint.
2. Locates the dashboard JSON from the repository root and checks for four panels and a UID.
3. Reads the source JSON as UTF-8 and runs az grafana dashboard import with the resolved path and --overwrite true.
4. Runs az grafana dashboard show and verifies the imported UID and panel count.
5. Prints its success message and total deployment time.

The final implementation does not transform a copy, rewrite the data-source UID, or create a temporary file. The dashboard JSON uses the Prometheus data-source UID amw-ecommerce-aks. That UID worked in the independent live import test and in the subsequent fresh end-to-end deployment.

The Azure DevOps master pipeline does not import the dashboard. The local bootstrap performs this post-pipeline operation through the signed-in Azure CLI user, who must have Grafana Admin access. The operator confirmed the final import path completed during a fresh full deployment.

## Authorization model

| Principal | Permission | Scope and purpose |
|---|---|---|
| Grafana managed identity | Monitoring Data Reader | Project Azure Monitor Workspace; read metrics for Grafana queries. |
| Persistent Entra group | Grafana Admin | Project Grafana resource; designated human administrators can manage Grafana and import dashboards. |
| AKS kubelet managed identity | AcrPull | ACR; allows AKS nodes to pull the ten app images. |
| Azure DevOps WIF identities | Scoped Azure RBAC and Kubernetes RBAC | Pipeline operations; exact service-connection grants and conditional delegation are configured outside the repository. |

Azure RBAC and Kubernetes RBAC authorize different operations. Robot Shop pods do not use Azure Workload Identity in v1.4.1.

## Deployment and cleanup behavior

The master pipeline is Infrastructure → Docker CI → Helm CD. Infrastructure provisions Azure resources and enables both monitoring paths; Docker CI publishes ten tagged images to ACR; Helm CD deploys Robot Shop and checks rollouts. The local bootstrap then discovers the application endpoint, prints Grafana’s endpoint, imports the dashboard, and reports elapsed time on successful completion.

Cleanup is preview-first. It preserves the three resource groups, shared Key Vault and PAT secret, Azure DevOps pool/pipelines/service connections, persistent role grants, and default/shared Azure Monitor Workspace. It targets the app cluster, ACR, project monitoring resources, Grafana, temporary agent VM/networking, and temporary VM secret-access assignment. It is not a subscription-wide deletion. If AKS deletion fails, inspect Azure operation status and remaining resources before retrying; avoid routine manual deletion of AKS-managed disks, VMSS instances, or load balancers.

## Verification evidence

| Check | Result |
|---|---|
| Azure DevOps stages | Supplied screenshot shows Infrastructure, Docker CI, AKS access validation, and Helm deployment succeeded. It records commit 1eebaaa7; later branch-tip changes were limited to the local deploy script and ignore rules, not pipeline YAML. |
| Application/Grafana endpoints | Both are visible in the supplied deployment summary screenshot. |
| Metrics dashboard | Supplied Grafana screenshot shows Ready Pods = 12 and populated CPU, memory, and restart panels. |
| Direct dashboard import | Operator reports the final import section was independently executed against the running infrastructure; all four panels displayed live metrics without data-source errors. |
| Fresh deployment with final importer | Operator confirmed the importer worked with the newly provisioned Grafana instance and the final completion output was checked. |
| Deployment duration output | Operator confirmed the successful deployment elapsed-time output. |
| Cleanup | Operator confirmed a successful retest after the workspace deletion --yes adjustment; the cleanup removed 26 discovered targets and preserved shared resources. The elapsed-time line is reached after successful cleanup; an exception can skip it. |

## Engineering learnings

The first import implementation dynamically resolved a Prometheus data-source UID, modified the dashboard in memory, serialized a temporary JSON, and passed that file to the CLI. This encountered CLI definition-argument handling and encoding issues; the dashboard could be created while panels showed data-source errors.

The validated approach imports the original UTF-8 source JSON from its resolved absolute path using the CLI overwrite option, then checks the imported UID and panel count. It was tested independently against the live infrastructure and then verified in a fresh end-to-end deployment; all four panels showed metrics and the source file remains unchanged.

The practical lesson: isolate a component, test against the real service, retain the simplest validated implementation, then run it through the full deployment path.

## Operational checks and limitations

- Confirm Grafana’s workspace integration and its managed identity’s Monitoring Data Reader role at the dedicated workspace scope.
- Confirm Managed Prometheus is enabled on AKS and associated with amw-ecommerce-aks.
- If the dashboard imports but panels are empty, compare the dashboard UID with Grafana’s configured Prometheus data source. The final implementation intentionally does not rewrite the UID.
- Dashboard import requires local Grafana Admin access; a successful Azure DevOps run alone does not prove the local import succeeded.
- Cleanup is scoped to known project resources and preserves shared monitoring resources; inspect the preview before execution.
- Dashboard import and elapsed-time messages occur after the master pipeline. If a post-pipeline operation fails, infrastructure/application deployment may have succeeded even though the bootstrap does not print its final success message.


# Observability notes — through v1.4.3

v1.4.0 established managed-identity Container Insights and centralized logs. v1.4.1 extended the platform with managed metrics and Grafana; v1.4.2 added independent k6 testing. v1.4.3 reuses the logging path to derive gateway-observed service reliability, adding a second dashboard rather than conflating resource health with application success.

These notes focus on telemetry collection, access and import design. For SLI definitions and experiments, see [service reliability](service-reliability.md). For client testing, see [performance testing](performance-testing.md).

See [business value: operational visibility and cost control](business-value.md#cross-release-capability-and-value-matrix) for the organizational needs addressed by observability and monitoring lifecycle decisions.

## Contents

- [Why metrics observability](#why-metrics-observability)
- [Architecture and data flow](#architecture-and-data-flow)
- [Provisioning and access](#provisioning-and-access)
- [Dashboard and import workflow](#dashboard-and-import-workflow)
  - [Interpreting workload metrics during performance testing](#interpreting-workload-metrics-during-performance-testing)
  - [Reliability dashboard](#reliability-dashboard)
  - [Import workflow](#import-workflow)
- [Dashboard import design evolution](#dashboard-import-design-evolution)
- [Validation and outcome](#validation-and-outcome)
- [Cleanup behavior and lesson](#cleanup-behavior-and-lesson)
- [Operational requirements and limits](#operational-requirements-and-limits)

## Why metrics observability

The v1.4.0 milestone established Container Insights, Log Analytics, KQL investigations, and restart alerting. v1.4.1 extends that foundation with Prometheus metrics and Grafana for workload readiness and resource usage. The paths remain separate: logs and Kubernetes inventory go to Log Analytics, while metrics go to Azure Monitor Workspace (AMW).

This separation avoids treating metrics and logs as the same data source. The Azure Monitor Agent handles Container Insights, AKS Managed Prometheus collects metrics, and Azure Managed Grafana queries both project workspaces through distinct data sources. In v1.4.3, the NGINX gateway emits structured HTTP events on stdout; existing Container Insights collects these into `ContainerLogV2`. No new workspace or log shipper is required.

## Architecture and data flow

~~~mermaid
flowchart TD
    subgraph Cluster["AKS"]
        App["Robot Shop workloads"]
        AMA["Azure Monitor Agent"]
        App --> AMA
    end
    App --> Prom["AKS Managed Prometheus"]
    Prom --> AMW["Azure Monitor Workspace"]
    AMW --> Grafana["Azure Managed Grafana"]
    Grafana --> Dashboard["Four workload panels"]
    AMA --> LAW["Log Analytics Workspace"]
    LAW --> KQL["KQL investigations and restart alert"]
    App --> N["NGINX gateway_http JSON on stdout"]
    N --> AMA
    LAW -->|KQL via Azure Monitor| Grafana
    Grafana --> Reliability["Eight reliability panels"]
    classDef rel fill:#dbeafe,stroke:#2563eb,color:#1e3a8a
    class N,LAW,Reliability rel
~~~

Bicep provisions the dedicated workspace `amw-ecommerce-aks` and Azure Managed Grafana `grafana-ecommerce-aks` when metrics deployment is enabled. The infrastructure pipeline enables Managed Prometheus on AKS with `az aks update --enable-azure-monitor-metrics` and associates the cluster with the project workspace. Container Insights remains a separate pipeline operation and continues to send logs and Kubernetes inventory to Log Analytics.

## Provisioning and access

The master-pipeline variable `deployMetricsWorkspace` controls whether the project AMW and Grafana are deployed. The pipeline validates it as `true` or `false`; Bicep defaults it to `false`, and the documented deployment sets it to `true`. The Grafana administrator group ID is supplied through `grafanaAdminGroupObjectId`; the persistent Entra group itself is configured outside this repository.

| Pipeline variable | Type | Purpose |
|---|---|---|
| `deployMetricsWorkspace` | Regular | Enables the AMW and Grafana resources when set to `true`. |
| `grafanaAdminGroupObjectId` | Regular | Object ID of the persistent Grafana Admin Entra group. |
| `aksAdminGroupObjectId` | Regular | Object ID of the AKS administrator group used by infrastructure deployment. |
| `monitoringAlertEmail` | Secret | Recipient for the v1.4.0 Container Insights restart alert. |

| Identity | Access | Purpose |
|---|---|---|
| Infrastructure, Docker CI, and Helm CD WIF connection | `sc-az-ecommerce-wif`; scoped Azure RBAC and AKS access | Authenticates pipeline tasks without a client secret in YAML; its grants support Bicep deployment, ACR publishing, and Helm access to AKS. |
| AKS RBAC bootstrap WIF connection | `sc-az-ecommerce-aks-bootstrap-wif`; Kubernetes API access | Authenticates the step that creates the namespace-scoped Kubernetes Role and RoleBinding. |
| Grafana system-assigned managed identity | `Monitoring Data Reader` on AMW; `Log Analytics Reader` on project Log Analytics workspace | Grants read access to both monitoring data paths. |
| Persistent Grafana administrator Entra group | `sg-ecommerce-grafana-admins`; `Grafana Admin` on the Grafana resource | Lets designated users manage Grafana and import dashboards. |
| AKS kubelet managed identity | `AcrPull` on ACR | Lets AKS nodes pull the ten application images. |
| Local Entra identity | Grafana access through Azure sign-in | The signed-in user imports both dashboards after the Azure DevOps master pipeline completes. |

Azure RBAC authorizes Azure resource operations; Kubernetes RBAC authorizes Kubernetes API operations. These controls solve different access problems. `infra-deploy.ps1` runs locally under the signed-in Azure CLI identity, which needs membership in the Grafana administrator group. The Azure DevOps pipeline does not perform the dashboard import. WIF service connections, persistent Entra groups, and conditional role-assignment delegation are prerequisites configured outside Bicep; Bicep creates the project role assignments but not the groups or prerequisite delegation.

Before deployment, configure the WIF service connections, group memberships, role-assignment delegation, `deployMetricsWorkspace=true`, and `grafanaAdminGroupObjectId`. The conditional role delegation must allow Log Analytics Reader for service principals in both create and delete operations, in addition to the existing role allowlist. The condition is maintained outside Bicep. The implementation encountered an authorization rejection until this prerequisite was corrected; the failed job subsequently succeeded and a fresh automated deployment passed. See [the access model](service-reliability.md#2-secure-and-repeatable-dashboard-integration). Allow time for Entra and Azure role assignments to propagate. These are setup prerequisites; the bootstrap automates the lifecycle after they are in place.

## Dashboard and import workflow

The workload dashboard definition is source-controlled at [`docs/grafana/ecommerce-aks-workload-dashboard.json`](grafana/ecommerce-aks-workload-dashboard.json). It contains four panels:

1. **Ready Pods** — count of ready pods in the `robot-shop` namespace.
2. **Container CPU Usage by Pod** — CPU usage series grouped by pod.
3. **Container Memory Usage by Pod** — working-set memory grouped by pod.
4. **Container Restarts (15 min)** — restart increases over a 15-minute window.

### Interpreting workload metrics during performance testing

| Metric | Interpretation |
|---|---|
| CPU usage by pod (cores) | Aggregated CPU usage rate over the query window. For example, 0.09 cores equals 90 millicores, or 9% of one CPU core; it is not 9% of the node capacity or the pod's CPU limit. |
| Memory usage by pod (MiB) | Aggregated container working-set memory, expressed in mebibytes. Compare it with configured requests and limits to assess memory headroom; the value alone is not a utilization percentage. |
| Ready pods | Number of pods reporting readiness at the evaluation time. Compare changes with the test window and rollout state. |
| Container restarts (15 min) | Increase in container restart counters over the rolling 15-minute window, grouped by pod. A zero increase indicates no observed restarts in that window, not zero lifetime restarts. |

Use these metrics alongside k6 latency, failure rate and checks for the same time range. CPU and memory changes indicate workload behavior, but alone cannot identify a bottleneck or establish production capacity.

### Reliability dashboard

The [eight-panel reliability definition](grafana/ecommerce-aks-reliability-dashboard.json) queries structured NGINX events in Log Analytics. It includes a per-route table and seven summary panels for eligible and failed requests, success rate, latency compliance, successful-request P95, and HTTP error budget consumed and remaining.

| Dashboard | Stable dashboard UID | Data-source UID | Query language |
|---|---|---|---|
| Workload | `sh5fs2d` | `amw-ecommerce-aks` | PromQL |
| Reliability | `ecommerce-aks-reliability` | `azure-monitor-oob` | KQL |

Workload metrics cannot identify every API failure; the gateway data does not cover requests that never arrive or calls that bypass the gateway. The two signals are complementary.

![Both dashboards and reliability tags](images/v143-grafana-dashboards-and-tags.png)

*Figure 1 — The two dashboards remain independently navigable.*

### Import workflow

After the master pipeline succeeds, the [local PowerShell bootstrap](../infra/bootstrap/infra-deploy.ps1):

1. Reports the application and Azure Managed Grafana endpoints.
2. Imports the checked-in workload JSON directly using its absolute path and verifies its UID and four-panel count.
3. Resolves the current Log Analytics workspace resource ID; replaces the `__LOG_ANALYTICS_RESOURCE_ID__` placeholder in an in-memory copy of the reliability JSON.
4. Validates the reliability UID, eight panels and expected Azure Monitor queries; writes a temporary UTF-8 JSON definition for import.
5. Imports the reliability dashboard, reads it back and verifies its UID and eight-panel count. Removes the temporary file.
6. Optionally queues the selected k6 tests and reports workflow status.

The source JSON files remain unchanged. The import uses the locally authenticated Azure CLI identity with Grafana Admin access. The master pipeline provisions resources and deploys the application; dashboard import is a local post-pipeline operation.

## Dashboard import design evolution

In v1.4.1, dynamically rewriting the workload export caused CLI, encoding and data-source resolution issues. Direct import of the original JSON with a stable source UID resolved them. In v1.4.3, the second dashboard requires the deployment-specific Log Analytics resource ID; narrowly replacing one explicit placeholder, rather than reserializing the export, keeps the current resource binding portable without reintroducing broad JSON rewriting.

**Engineering lesson:** existence of a dashboard is not evidence that its queries work. Verify the correct UID and panel count, then inspect live metrics and log-query results.

![Fresh AKS workload dashboard with 12 pods ready](images/v143-workloads-fresh-deployment.png)

*Figure 2 — The workload dashboard continues to operate during fresh v1.4.3 deployment.*

## Validation and outcome

Historical v1.4.1 validation established the four live workload panels and guarded cleanup of 26 discovered project targets. v1.4.3 validation confirmed a fresh automated deployment, both dashboard imports and live data, integrated smoke testing, standalone smoke/load and a manual Catalogue failure/recovery experiment.

![Workload dashboard after restoration of Catalogue](images/v143-workloads-after-catalogue-recovery.png)

*Figure 3 — All 12 pods are ready after restoration. The short disruption is not isolated by the workload chart; the [failure-window reliability dashboard](images/v143-reliability-controlled-failure.png) records 9 failed requests. A replaced pod does not necessarily produce a container restart.*

The experiment illustrates why workload metrics and service-level observations should be evaluated together. A newly ready pod may still fail an initial external API probe. Log Analytics ingestion and dashboard refresh also affect when measurements become visible; a transient panel issue cleared on manual refresh, and the precise cause was not established. See [the controlled experiment](service-reliability.md#5-controlled-failure-and-recovery-experiment).

## Cleanup behavior and lesson

The cleanup script removes the project AKS cluster, ACR, dedicated Log Analytics and metrics workspaces, Container Insights and Prometheus data-collection resources, Grafana, alert resources, the temporary Linux agent VM and networking, and related temporary role assignments. It preserves the shared resource groups, Key Vault and PAT secret, Azure DevOps configuration, persistent role grants, and default/shared Azure Monitor Workspace.

During v1.4.1 cleanup validation, AKS deletion was blocked while a PVC-backed disk and LoadBalancer public IP were still attached to AKS-managed resources. Inspecting and resolving these dependencies allowed a subsequent guarded cleanup to complete. The final verification reported 26 project targets removed while shared resources remained.

**Engineering lesson:** AKS cleanup is dependency-aware. When deletion stalls, inspect Azure's operation status and remaining references before retrying. Avoid routine manual deletion of AKS-managed disks, VM scale sets, or load balancers because those resources may still be managed by the cluster.

## Operational requirements and limits

- Keep the Grafana dashboard's Prometheus data-source UID aligned with the data source configured in Grafana. The current fixed UID passed a fresh deployment test; if the data-source configuration changes, verify the dashboard queries again.
- Keep the Grafana managed identity’s `Monitoring Data Reader` and `Log Analytics Reader` assignments scoped to their respective project workspaces.
- The Grafana endpoint requires authorized Microsoft Entra sign-in and a Grafana role. The URL is an endpoint, not a credential.
- Dashboard import runs locally after the pipeline and requires an authenticated Azure CLI session with Grafana Admin authorization.
- Robot Shop pods do not use Azure Workload Identity. Application secret integration with Key Vault and pod-level Azure access are outside this release.
- Gateway logs intentionally omit request bodies, customer identifiers, headers and credentials from the new format. Other logs may contain sensitive data; review before sharing.
- The reliability dashboard is not a production SLO monitoring service with a fixed reporting period or automated burn-rate alerts.
- The public storefront endpoint uses HTTP on port 8080. This sample deployment is for learning and demonstration, not production commerce.

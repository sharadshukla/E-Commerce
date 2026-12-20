# v1.4.1 Observability Notes

The v1.4.1 observability work adds managed metrics collection and visualization to the Azure E-Commerce platform. These notes explain the design, its integration with the existing logging path, the dashboard-import challenge, and the verified outcome.

v1.4.2 adds a separate [k6 performance-testing workflow](performance-testing.md). During a test, use the Grafana dashboard to inspect pod readiness, CPU, memory and restarts over the same time window. k6 results are Azure DevOps artifacts; they are not ingested into Managed Prometheus or Grafana by this implementation. The [v1.4.2 dashboard evidence](../README.md#workload-metrics-during-testing) shows 12 ready pods and CPU, memory and restart panels. Compare the dashboard time range with the test run; workload metrics alone cannot attribute a change to a specific k6 profile.

## Contents

- [Why metrics observability](#why-metrics-observability)
- [Architecture and data flow](#architecture-and-data-flow)
- [Provisioning and access](#provisioning-and-access)
- [Dashboard and import workflow](#dashboard-and-import-workflow)
- [The import challenge and resolution](#the-import-challenge-and-resolution)
- [Validation and outcome](#validation-and-outcome)
- [Cleanup behavior and lesson](#cleanup-behavior-and-lesson)
- [Operational requirements and limits](#operational-requirements-and-limits)

## Why metrics observability

The v1.4.0 milestone established Container Insights, Log Analytics, KQL investigations, and restart alerting. v1.4.1 extends that foundation with Prometheus metrics and Grafana for workload readiness and resource usage. The paths remain separate: logs and Kubernetes inventory go to Log Analytics, while metrics go to Azure Monitor Workspace (AMW).

This separation avoids treating metrics and logs as the same data source. It also makes the ownership clear: the Azure Monitor Agent handles Container Insights, AKS Managed Prometheus collects metrics, and Azure Managed Grafana queries the metrics workspace.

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
~~~

Bicep provisions the dedicated workspace `amw-ecommerce-aks` and Azure Managed Grafana `grafana-ecommerce-aks` when metrics deployment is enabled. The infrastructure pipeline enables Managed Prometheus on AKS with `az aks update --enable-azure-monitor-metrics` and associates the cluster with the project workspace. Container Insights remains a separate pipeline operation and continues to send logs and Kubernetes inventory to Log Analytics.

## Provisioning and access

The master-pipeline variable `deployMetricsWorkspace` controls whether the project AMW and Grafana are deployed. The pipeline validates it as `true` or `false`; Bicep defaults it to `false`, and v1.4.1 deployment sets it to `true`. The Grafana administrator group ID is supplied through `grafanaAdminGroupObjectId`; the persistent Entra group itself is configured outside this repository.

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
| Grafana system-assigned managed identity | `Monitoring Data Reader` on AMW | Lets Grafana query the managed metrics workspace. |
| Persistent Grafana administrator Entra group | `sg-ecommerce-grafana-admins`; `Grafana Admin` on the Grafana resource | Lets designated users manage Grafana and import dashboards. |
| AKS kubelet managed identity | `AcrPull` on ACR | Lets AKS nodes pull the ten application images. |
| Local Entra identity | Grafana access through Azure sign-in | The signed-in user imports the dashboard after the Azure DevOps master pipeline completes. |

Azure RBAC authorizes Azure resource operations; Kubernetes RBAC authorizes Kubernetes API operations. These controls solve different access problems. `infra-deploy.ps1` runs locally under the signed-in Azure CLI identity, which needs membership in the Grafana administrator group. The Azure DevOps pipeline does not perform the dashboard import. WIF service connections, persistent Entra groups, and conditional role-assignment delegation are prerequisites configured outside Bicep; Bicep creates the project role assignments but not the groups or prerequisite delegation.

Before deployment, configure the WIF service connections, group memberships, role-assignment delegation, `deployMetricsWorkspace=true`, and `grafanaAdminGroupObjectId`. Allow time for Entra and Azure role assignments to propagate. These are setup prerequisites; the bootstrap automates the lifecycle after they are in place.

## Dashboard and import workflow

The dashboard definition is source-controlled at [`docs/grafana/ecommerce-aks-workload-dashboard.json`](grafana/ecommerce-aks-workload-dashboard.json). It contains four panels:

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

### Import workflow

After the master pipeline succeeds, the local PowerShell bootstrap:

1. Reports the application and Azure Managed Grafana endpoints.
2. Resolves the dashboard JSON path from the repository root and validates its UID and panel structure.
3. Imports the source-controlled JSON using `az grafana dashboard import --overwrite true`.
4. Reads the imported dashboard back and verifies its UID and four-panel count.
5. Reports successful completion and elapsed deployment time.

The import uses the locally authenticated Azure CLI identity, which needs Grafana Admin access. Publishing images and deploying Robot Shop are pipeline work; importing the dashboard is a local post-pipeline step.

**Figure 1 — Live v1.4.1 workload dashboard.** All four panels displayed data after import into the freshly provisioned Grafana instance.

![Azure Managed Grafana dashboard with live AKS metrics](images/grafana-workload-dashboard-v1.4.1.webp)

The dashboard JSON has dashboard UID `sh5fs2d` and uses the Prometheus data-source UID `amw-ecommerce-aks`. The dashboard UID identifies the dashboard in Grafana; the data-source UID identifies the configured metrics source.

## The import challenge and resolution

The first import approach tried to make the dashboard adaptive by looking up the Prometheus data-source UID, changing the dashboard JSON in memory, writing a temporary JSON file, and importing that generated file. This introduced several failure points:

- Azure CLI interpreted the dashboard definition argument differently than intended in the initial import attempts.
- Reading and writing temporary JSON introduced encoding issues, including a corrupted dashboard title.
- Grafana could create the dashboard while the panels still failed to resolve their data source. The dashboard existed, but showed data-source errors or no metrics.

The final implementation removes JSON rewriting and temporary-file handling. It imports the original checked-in JSON from its resolved absolute path using `az grafana dashboard import --resource-group e-commerce-app --name grafana-ecommerce-aks --definition <absolute-dashboard-path> --overwrite true`, then runs `az grafana dashboard show` to verify the dashboard UID and four-panel count. The source file and configured data-source UID remain unchanged.

This implementation passed an isolated live test and a fresh end-to-end deployment. During the end-to-end run, the dashboard imported into the new Grafana instance and all four panels showed live Prometheus metrics without data-source errors.

**Engineering lesson:** verify the application outcome, not only resource creation. A successful dashboard-import response is not enough; the panels must resolve the intended data source and return metrics. Testing the import independently isolated the CLI and JSON-handling problems before the full deployment was run again.

## Validation and outcome

End-to-end validation covered the full Infrastructure → Docker CI → Helm CD workflow and the post-pipeline dashboard import:

- Ten Robot Shop application images were published to ACR.
- Helm deployed the application to AKS, where 12 pods were ready during dashboard validation.
- All four Grafana panels displayed live metrics without data-source errors.
- The bootstrap reported both the public application endpoint and Azure Managed Grafana endpoint, along with successful deployment timing.
- Guarded cleanup removed 26 discovered project targets while preserving shared resources.

The root README presents the release narrative, deployment figures, and project history. This note gives the implementation detail behind the metrics path and dashboard-import lesson.

## Cleanup behavior and lesson

The cleanup script removes the project AKS cluster, ACR, dedicated Log Analytics and metrics workspaces, Container Insights and Prometheus data-collection resources, Grafana, alert resources, the temporary Linux agent VM and networking, and related temporary role assignments. It preserves the shared resource groups, Key Vault and PAT secret, Azure DevOps configuration, persistent role grants, and default/shared Azure Monitor Workspace.

During cleanup validation, AKS deletion was blocked while a PVC-backed disk and LoadBalancer public IP were still attached to AKS-managed resources. Inspecting and resolving these dependencies allowed a subsequent guarded cleanup to complete. The final verification reported 26 project targets removed while shared resources remained.

**Engineering lesson:** AKS cleanup is dependency-aware. When deletion stalls, inspect Azure's operation status and remaining references before retrying. Avoid routine manual deletion of AKS-managed disks, VM scale sets, or load balancers because those resources may still be managed by the cluster.

## Operational requirements and limits

- Keep the Grafana dashboard's Prometheus data-source UID aligned with the data source configured in Grafana. The current fixed UID passed a fresh deployment test; if the data-source configuration changes, verify the dashboard queries again.
- Keep the Grafana managed identity's `Monitoring Data Reader` assignment scoped to the intended AMW.
- The Grafana endpoint requires authorized Microsoft Entra sign-in and a Grafana role. The URL is an endpoint, not a credential.
- Dashboard import runs locally after the pipeline and requires an authenticated Azure CLI session with Grafana Admin authorization.
- Robot Shop pods do not use Azure Workload Identity. Application secret integration with Key Vault and pod-level Azure access are not part of v1.4.1.
- The public storefront endpoint uses HTTP on port 8080. This sample deployment is for learning and demonstration, not production commerce.

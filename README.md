# Azure Cloud-Native E-Commerce Platform

This repository extends the open-source [Instana Robot Shop](https://github.com/instana/robot-shop) microservices demo with Azure infrastructure, CI/CD, identity controls, observability, and cleanup automation. Robot Shop provides the sample workload; the implementation focuses on the platform that provisions, builds, deploys, observes, and removes it. The project is intended for learning and demonstration, not production commerce.

Robot Shop includes ten application images and supporting Redis and RabbitMQ services. The platform work covers the Azure resources and delivery workflow needed to run this distributed sample on AKS.

**Current implementation: v1.4.1 — managed metrics observability with Azure Monitor and Grafana.**

## Contents

- [Project evolution](#project-evolution)
- [v1.4.1 capabilities](#v141-capabilities)
- [Architecture and workflow](#architecture-and-workflow)
- [Identity and access decisions](#identity-and-access-decisions)
- [Deployment prerequisites](#deployment-prerequisites)
- [Run the platform](#run-the-platform)
- [Application and Grafana access](#application-and-grafana-access)
- [Clean up temporary resources](#clean-up-temporary-resources)
- [End-to-end results](#end-to-end-results)
- [Engineering decisions and lessons](#engineering-decisions-and-lessons)
- [Security and limitations](#security-and-limitations)
- [Next steps](#next-steps)
- [Repository guide](#repository-guide)

## Project evolution

Each release builds on the previous platform milestone. The release history gives the context; this README focuses on the v1.4.1 implementation.

| Release | Main platform milestone |
|---|---|
| [v1.0.0](https://github.com/sharadshukla/E-Commerce/releases/tag/v1.0.0) | Established the Azure baseline with Bicep-provisioned ACR and AKS, Azure DevOps infrastructure deployment, Helm, and a public LoadBalancer. Image publishing, image-pull permissions, and application deployment were manual. |
| [v1.1.0](https://github.com/sharadshukla/E-Commerce/releases/tag/v1.1.0) | Automated building and publishing of the ten Robot Shop application images to ACR using Azure DevOps and workload identity federation. |
| [v1.2.0](https://github.com/sharadshukla/E-Commerce/releases/tag/v1.2.0) | Added Helm CD with workload identity federation and namespace-scoped Kubernetes RBAC. AKS nodes pull images through the kubelet managed identity. |
| [v1.3.0](https://github.com/sharadshukla/E-Commerce/releases/tag/v1.3.0) | Added PowerShell lifecycle orchestration, a temporary Linux self-hosted agent, the Infrastructure → Docker CI → Helm CD master pipeline, and guarded cleanup. |
| [v1.4.0](https://github.com/sharadshukla/E-Commerce/releases/tag/v1.4.0) | Added managed-identity Container Insights, Log Analytics, KQL investigations, restart alerting, and monitoring-resource cleanup. |
| **v1.4.1** | Added Azure Monitor Workspace, AKS Managed Prometheus, Azure Managed Grafana, and a four-panel workload dashboard. |

## v1.4.1 capabilities

This release extends the v1.4.0 logging and alerting foundation with a metrics view. Logs help investigate events and restart patterns; Prometheus metrics make workload readiness and resource usage visible. The two monitoring paths have separate destinations and purposes.

| Capability | Rationale | Implementation and outcome |
|---|---|---|
| Azure Monitor Workspace (AMW) and AKS Managed Prometheus | Collect and retain Kubernetes metrics without operating a Prometheus server in the cluster. | Bicep provisions the dedicated `amw-ecommerce-aks` workspace when enabled; the infrastructure pipeline associates AKS with it. |
| Azure Managed Grafana | Query and visualize managed metrics with Azure-managed Grafana. | Bicep provisions `grafana-ecommerce-aks` and grants its managed identity `Monitoring Data Reader` on AMW. |
| Source-controlled Grafana dashboard | Keep workload monitoring repeatable and versioned with the infrastructure. | Four panels show Ready Pods, CPU by pod, memory by pod, and container restarts over 15 minutes. |
| Dashboard import and endpoint reporting | Make the dashboard and its access URLs part of the deployment lifecycle. | After the master pipeline succeeds, the local bootstrap imports and verifies the dashboard, then reports the application and Grafana endpoints. |

The metrics workspace and Grafana are conditional infrastructure. The Azure DevOps master-pipeline variable `deployMetricsWorkspace` must be set to `true` for this release configuration; Bicep defaults it to `false`.

## Architecture and workflow

The PowerShell bootstrap validates the local checkout, provisions a temporary Linux self-hosted agent, waits for it to come online, queues the Azure DevOps master pipeline, and monitors its completion. The pipeline provisions the platform, publishes images, and deploys the application. Afterward, the local bootstrap discovers the endpoints and imports the dashboard using the signed-in Azure CLI identity.

~~~mermaid
flowchart TD
    Operator["Local workstation"] --> Bootstrap["PowerShell bootstrap"]
    Bootstrap --> Agent["Temporary Linux self-hosted agent"]
    Agent --> Pipeline["Azure DevOps master pipeline"]
    Pipeline --> Infra["Infrastructure: Bicep and monitoring"]
    Infra --> Build["Docker CI: ten images to ACR"]
    Build --> Deploy["Helm CD: Robot Shop to AKS"]
    Deploy --> Post["Local endpoint discovery and Grafana dashboard import"]
~~~

The master pipeline has three responsibilities:

1. **Infrastructure:** deploys ACR, AKS, Kubernetes access, Log Analytics and Container Insights alerting; when enabled, it also deploys AMW and Grafana and enables Managed Prometheus.
2. **Docker CI:** builds and pushes the ten application images to ACR with a shared pipeline Build ID tag.
3. **Helm CD:** validates AKS access and namespace permissions, deploys Robot Shop, and checks the Kubernetes rollout.

### Metrics and logging paths

~~~mermaid
flowchart TD
    Workloads["Robot Shop on AKS"] --> Metrics["Managed Prometheus"]
    Metrics --> AMW["Azure Monitor Workspace"]
    AMW --> Grafana["Azure Managed Grafana"]
    Workloads --> Agent["Azure Monitor Agent"]
    Agent --> Logs["Log Analytics Workspace"]
    Logs --> KQL["KQL investigations and restart alert"]
~~~

The two paths complement one another: Managed Prometheus sends metrics to AMW for Grafana queries, while Container Insights sends logs and Kubernetes inventory to Log Analytics.

### Identity and authorization flow

~~~mermaid
flowchart TD
    Human["Human Entra identity"] --> Local["Local PowerShell bootstrap"]
    Local --> Queue["Queue master pipeline"]
    Local --> Import["Import dashboard"]
    Human --> GrafanaGroup["Grafana Admin Entra group"]
    GrafanaGroup -->|"authorizes"| Grafana["Azure Managed Grafana"]
    Import --> Grafana
    Pipeline["Azure DevOps pipeline jobs"] --> WIF["WIF service connections"]
    WIF --> AzureRBAC["Azure RBAC"]
    WIF --> K8sRBAC["Kubernetes RBAC"]
    AzureRBAC --> Resources["ARM, ACR, AKS, AMW"]
    K8sRBAC --> Namespace["robot-shop namespace"]
    Queue --> Pipeline
~~~

The human sign-in used by the local post-pipeline import is separate from pipeline authentication. WIF obtains Azure access for pipeline jobs; Azure RBAC and Kubernetes RBAC authorize those jobs against different APIs and scopes.

## Identity and access decisions

| Identity | Purpose and access |
|---|---|
| Human Entra identity | Signs in locally to Azure and Azure DevOps. Dashboard import uses the signed-in identity, which needs membership in `sg-ecommerce-grafana-admins`. |
| Infrastructure, Docker CI, and Helm CD WIF connection | `sc-az-ecommerce-wif` authenticates pipeline jobs without a client secret in YAML. Its scoped grants support Bicep deployment, ACR publishing, and AKS access. |
| AKS RBAC bootstrap WIF connection | `sc-az-ecommerce-aks-bootstrap-wif` authenticates the step that creates the namespace-scoped Kubernetes Role and RoleBinding. |
| Temporary Linux VM system-assigned identity | Uses `Key Vault Secrets User` scoped to the `azdo-agent-registration-pat` secret. The VM and its role assignment are temporary. |
| AKS control-plane identity | Performs Azure-side cluster operations such as managing supporting resources. |
| AKS kubelet managed identity | Pulls the application images from ACR using `AcrPull`. |
| Grafana system-assigned identity | Reads metrics from the project AMW through `Monitoring Data Reader`. |
| Persistent Grafana administrator Entra group | `sg-ecommerce-grafana-admins` receives Grafana Admin at the Grafana resource scope. |
| Helm CD service principal | Uses a namespace-scoped Kubernetes RoleBinding to manage Robot Shop resources. ReplicaSet permissions are read-only (`get`, `list`, `watch`). |

Azure RBAC governs Azure resources; Kubernetes RBAC governs Kubernetes API operations. Service-connection grants, persistent Entra groups, and prerequisite role-assignment delegation are configured outside the Bicep deployment. Bicep creates project role assignments but does not create the persistent groups or prerequisite delegation. Robot Shop pods do not use Azure Workload Identity in v1.4.1.

## Deployment prerequisites

The bootstrap automates the deployment after Azure and Azure DevOps prerequisites are configured. It is not a zero-setup deployment.

- An Azure subscription with permissions to provision the project resources and create the required scoped role assignments.
- The resource groups `e-commerce-app`, `ecommerce-bootstrap-rg`, and `ecommerce-security-rg`.
- Azure RBAC-enabled Key Vault in `ecommerce-security-rg` with the agent-registration PAT stored as `azdo-agent-registration-pat`. The PAT is not committed to the repository.
- Azure DevOps organization/project, agent pool `ecommerce-linux-pool`, master pipeline `ecommerce-master-deployment`, and WIF service connections `sc-az-ecommerce-wif` and `sc-az-ecommerce-aks-bootstrap-wif`.
- Persistent AKS administrator and Grafana administrator Entra groups. The Grafana group is `sg-ecommerce-grafana-admins`; the signed-in user needs membership before dashboard import.
- Scoped role grants for the service connections, including conditional role-assignment delegation required by Bicep. The Helm RoleBinding subject must match the service principal used by the Helm connection.
- These master-pipeline variables:

| Variable | Type | Purpose |
|---|---|---|
| `aksAdminGroupObjectId` | Regular | Object ID of the AKS administrator group. |
| `monitoringAlertEmail` | Secret | Recipient for the Container Insights restart alert. |
| `deployMetricsWorkspace` | Regular | Set to `true` to deploy the v1.4.1 metrics workspace and Grafana. |
| `grafanaAdminGroupObjectId` | Regular | Object ID of `sg-ecommerce-grafana-admins`. |

- A local workstation with Git, PowerShell, Azure CLI and Bicep, the Azure DevOps CLI extension, `kubectl`, and `kubelogin`. The bootstrap expects the SSH public key at `$HOME/.ssh/ecommerce-agent.pub`.
- Authenticated Azure CLI and Azure DevOps CLI sessions for the configured organization. If PAT login is used for Azure DevOps CLI, enter the PAT interactively rather than placing it in a command.

The temporary VM retrieves the agent-registration PAT from Key Vault at runtime. Never put the PAT in a command, YAML file, or repository. The deployment script selects the first Key Vault in `ecommerce-security-rg`, while cleanup expects the configured project vault name; the current setup assumes one intended vault there. Resource names and locations are configured in scripts and pipelines and must stay aligned if changed.

## Run the platform

Use a clean `main` checkout after the release has been merged. Sign in to Azure and configure Azure DevOps CLI authentication for the project before starting the bootstrap.

~~~powershell
git switch main
git fetch origin
git pull --ff-only origin main
git status --short

az login
az account set --subscription '<subscription-id>'
# Authenticate Azure DevOps CLI for the configured organization.

.\infra\bootstrap\infra-deploy.ps1
~~~

The script provisions the temporary agent, waits for it to come online, queues the master pipeline for the checked-out commit, and monitors its completion. Afterward, it prints the application and Grafana endpoints, imports the dashboard, and reports elapsed time on success. A standalone Helm CD run requires an explicit image tag; the master pipeline supplies the common Build ID.

### Application and Grafana access

The bootstrap prints the Robot Shop public LoadBalancer URL and Azure Managed Grafana endpoint. The application uses HTTP on port 8080. These URLs are endpoints, not credentials; Grafana still requires authorized Microsoft Entra sign-in and a Grafana role.

To look up the application endpoint from PowerShell:

~~~powershell
az aks get-credentials --resource-group e-commerce-app --name ecommerce-aks
kubelogin convert-kubeconfig -l azurecli
kubectl get service web --namespace robot-shop
~~~

To retrieve and open the Grafana endpoint later:

~~~powershell
$grafanaUrl = az grafana show --resource-group e-commerce-app --name grafana-ecommerce-aks --query properties.endpoint -o tsv
$grafanaUrl
Start-Process $grafanaUrl
~~~

The dashboard definition is [docs/grafana/ecommerce-aks-workload-dashboard.json](docs/grafana/ecommerce-aks-workload-dashboard.json).

### Clean up temporary resources

Run cleanup locally. First inspect the preview:

~~~powershell
$subscriptionId = az account show --query id -o tsv
.\infra\bootstrap\infra-cleanup.ps1 -SubscriptionId $subscriptionId
~~~

If the preview is correct, execute the guarded cleanup and enter the confirmation phrase when prompted:

~~~powershell
.\infra\bootstrap\infra-cleanup.ps1 -SubscriptionId $subscriptionId -Execute
~~~

The cleanup validates the subscription and resource inventory, blocks unexpected targets and active agent jobs, removes AKS, ACR, project monitoring components, and temporary agent VM/networking, then reports each target's status. It preserves the resource groups, shared Key Vault and secret, Azure DevOps pool/pipelines/service connections, persistent role grants, and default/shared Azure Monitor Workspace. It is scoped to known project resources, not a subscription-wide deletion. If AKS deletion fails because a dependent disk or LoadBalancer resource remains attached, inspect Azure operation status and the remaining dependencies before retrying; avoid routine manual deletion of AKS-managed resources.

## End-to-end results

The full Infrastructure → Docker CI → Helm CD workflow completed successfully. Ten application images were published to ACR, and the Robot Shop release ran on AKS. The application endpoint was reachable; the dashboard imported into a freshly provisioned Grafana instance; and all four panels displayed live metrics. The Ready Pods panel showed 12 ready pods. The guarded cleanup removed 26 discovered project targets while preserving shared resources.

The following figures connect the successful pipeline stages to the deployed application and the v1.4.1 observability result. The pipeline capture records a successful run during implementation; later changes refined the local dashboard-import and cleanup flows and documentation without changing the pipeline stages. The final deployment and cleanup were validated end to end.

**Figure 1 — Azure DevOps master pipeline.** Infrastructure provisioning, Docker image publishing, AKS access validation, and Helm deployment all succeeded.

![Azure DevOps master pipeline showing successful deployment jobs](docs/images/azure-devops-master-pipeline-v1.4.1.webp)

**Figure 2 — Robot Shop storefront.** The sample application provides context for the workload deployed by the platform; the v1.4.1 deployment and monitoring outcomes are shown in Figures 3 and 4.

![Robot Shop storefront](docs/images/robot-shop-application.png)

**Figure 3 — Application and Grafana endpoints.** The successful bootstrap reports both URLs after deployment. These endpoints are temporary and are not credentials.

![Application and Azure Managed Grafana endpoints](docs/images/deployment-endpoints-v1.4.1.png)

**Figure 4 — AKS workload metrics in Azure Managed Grafana.** The dashboard shows Ready Pods, CPU, memory, and container restarts; all four panels returned live data during validation.

![Grafana dashboard showing live AKS workload metrics](docs/images/grafana-workload-dashboard-v1.4.1.webp)

## Engineering decisions and lessons

The main v1.4.1 engineering challenge was making the Grafana dashboard import repeatable. The initial approach resolved the Prometheus data-source UID dynamically, rewrote the dashboard JSON in memory, and imported a temporary file. Azure CLI argument handling and JSON encoding introduced failure modes. Grafana could create the dashboard while its panels failed to resolve the configured data source, leaving errors or no metrics on the panels.

The final flow imports the original source-controlled dashboard JSON from its resolved absolute path with `az grafana dashboard import --overwrite true`. It then checks the imported dashboard UID and four-panel count. The import passed an isolated live test and a fresh end-to-end deployment, where all four panels showed live Prometheus metrics.

Cleanup validation also exposed an Azure dependency-ordering issue: AKS deletion was blocked while a PVC-backed disk and LoadBalancer public IP remained attached. Inspecting and resolving the dependencies allowed the guarded cleanup to complete, remove 26 project targets, and preserve shared resources. This is why the cleanup previews targets and verifies resource removal rather than assuming that a successful delete request means the whole environment is gone.

The key learning is to keep deployment artifacts unchanged where possible and validate the outcome, not just resource creation. A dashboard that exists is not necessarily a working dashboard. Azure RBAC and Kubernetes RBAC govern different APIs; `AcrPull` belongs on the AKS kubelet identity because that is the identity nodes use to pull images.

## Security and limitations

- Robot Shop is an upstream demonstration application, not a production-ready commerce system.
- The storefront uses a public HTTP LoadBalancer on port 8080. TLS, ingress, and a custom domain are not configured.
- The pipeline avoids a client secret for Azure authentication through WIF, but Azure DevOps setup, PAT storage, Entra group membership, and scoped role grants remain manual prerequisites.
- Application pods do not use Azure Workload Identity, and application secrets are not integrated with Key Vault.
- Dashboard import is a local post-pipeline step and requires the signed-in Azure CLI user to have Grafana Admin access.
- Review Azure costs while resources are running and use the preview-first cleanup before deleting them.

## Next steps

Potential next steps include:

1. Moving orchestration from the local Windows workstation to Microsoft-hosted agents or an Azure Linux host; an on-demand agent VM lifecycle, potentially orchestrated with Azure Functions, is a longer-term direction.
2. Extending AKS observability and alerting based on operational needs.
3. Evaluating Key Vault integration for application secrets where the sample application supports it.
4. Exploring AI-assisted Kubernetes troubleshooting using verified logs and metrics, with controlled and auditable actions.

## Repository guide

- `infra/main.bicep` and `infra/modules/` — AKS, ACR, Log Analytics, alerts, Azure Monitor Workspace, and Azure Managed Grafana.
- `infra/bootstrap/` — temporary agent infrastructure, deployment orchestration, and guarded cleanup.
- `ansible/` — Linux agent setup and toolchain configuration.
- `azure-pipelines-master.yml` and `pipelines/` — Infrastructure → Docker CI → Helm CD orchestration.
- `AKS/rbac/` and `AKS/helm/` — Kubernetes permissions and the Robot Shop Helm chart.
- `docs/grafana/ecommerce-aks-workload-dashboard.json` — source-controlled dashboard definition.
- [`docs/observability-notes.md`](docs/observability-notes.md) — v1.4.1 metrics architecture, implementation decisions, validation, and operating notes.

The upstream application is distributed under the included [LICENSE](LICENSE). Optional Fluentd and load-generation materials are separate from the verified AKS deployment path.

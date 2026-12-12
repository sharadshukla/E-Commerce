# Azure Cloud-Native E-Commerce Platform

I use the open-source [Instana Robot Shop](https://github.com/instana/robot-shop) microservices application to explore how an Azure platform can provision infrastructure, build and deploy workloads, observe their health, and clean up temporary resources. The application is a demonstration workload; my work focuses on the platform and delivery lifecycle around it.

**Current release: v1.4.1 — managed metrics observability with Azure Monitor and Grafana.**

## Contents

- [Project evolution](#project-evolution)
- [What I added in v1.4.1](#what-i-added-in-v141)
- [Architecture and workflow](#architecture-and-workflow)
- [Identity and access decisions](#identity-and-access-decisions)
- [Deployment prerequisites](#deployment-prerequisites)
- [Run the platform](#run-the-platform)
- [What I validated](#what-i-validated)
- [Engineering challenge and learning](#engineering-challenge-and-learning)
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
| v1.4.0 | Added managed-identity Container Insights, Log Analytics, KQL investigations, restart alerting, and monitoring-resource cleanup. |
| **v1.4.1** | Added Azure Monitor Workspace, AKS Managed Prometheus, Azure Managed Grafana, and a four-panel workload dashboard. |

## What I added in v1.4.1

I wanted to add a metrics view to the logging and alerting foundation from v1.4.0. Logs help investigate events and restart patterns; Prometheus metrics make current workload health and resource usage visible. I kept these as separate monitoring paths so each has a clear destination and purpose.

| Capability | Why I added it | Result |
|---|---|---|
| Azure Monitor Workspace (AMW) and AKS Managed Prometheus | To collect and retain Kubernetes metrics without operating a Prometheus server in the cluster. | AKS sends managed Prometheus metrics to the project workspace. |
| Azure Managed Grafana | To query and visualize the managed metrics. | Grafana uses its managed identity to read from AMW. |
| Source-controlled Grafana dashboard | To make the workload view repeatable and keep its definition alongside the infrastructure. | The dashboard presents Ready Pods, CPU by pod, memory by pod, and container restarts over 15 minutes. |
| Dashboard import and endpoint reporting in the local bootstrap | To make the dashboard and its access URL part of the repeatable deployment lifecycle. | After the master pipeline, the bootstrap imports and verifies the dashboard, then reports the application and Grafana endpoints. |

The metrics workspace and Grafana are conditional infrastructure. The master pipeline variable `deployMetricsWorkspace` must be set to `true` for this release configuration.

## Architecture and workflow

The local bootstrap prepares the temporary Linux agent and queues the Azure DevOps master pipeline. The pipeline then provisions the platform, publishes images, and deploys the application. After the pipeline finishes, the local bootstrap discovers the endpoints and imports the dashboard using the signed-in Azure CLI identity.

~~~mermaid
flowchart TD
    Operator["Local operator"] --> Bootstrap["PowerShell bootstrap"]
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

## Identity and access decisions

I separated human, pipeline, and workload permissions so each identity receives access for its own task.

| Identity | Purpose and access |
|---|---|
| My human Entra identity | I sign in locally to Azure and Azure DevOps. I use this identity to import the dashboard, so it needs Grafana access. |
| Azure DevOps workload identity federation (WIF) connections | Authenticate pipeline jobs to Azure without storing a client secret in pipeline YAML. Azure RBAC and Kubernetes RBAC then authorize specific operations. |
| Temporary Linux VM system-assigned identity | Reads the agent-registration PAT from Key Vault during bootstrap. The VM and its access assignment are temporary. |
| AKS control-plane identity | Performs Azure-side cluster operations such as managing supporting resources. |
| AKS kubelet managed identity | Pulls the application images from ACR using `AcrPull`. |
| Grafana system-assigned identity | Reads metrics from the project AMW through `Monitoring Data Reader`. |
| Persistent Grafana administrator Entra group | Receives Grafana Admin at the Grafana resource scope. |
| Helm CD service principal | Uses a namespace-scoped Kubernetes RoleBinding to manage Robot Shop resources. ReplicaSet permissions are read-only (`get`, `list`, `watch`). |

Azure RBAC governs Azure resources; Kubernetes RBAC governs Kubernetes API operations. I configure WIF service connections, persistent Entra groups, and the required scoped role grants as prerequisites outside the Bicep deployment. Robot Shop pods do not use Azure Workload Identity in v1.4.1.

## Deployment prerequisites

The bootstrap automates the deployment after I configure the Azure and Azure DevOps prerequisites. It is not a zero-setup deployment.

- An Azure subscription with permissions to provision the project resources and create the required scoped role assignments.
- The resource groups `e-commerce-app`, `ecommerce-bootstrap-rg`, and `ecommerce-security-rg`.
- Azure RBAC-enabled Key Vault in `ecommerce-security-rg` with the agent-registration PAT stored as `azdo-agent-registration-pat`. The PAT is not committed to the repository.
- Azure DevOps organization/project, agent pool, master pipeline, and WIF service connections configured as expected by the scripts and YAML.
- Persistent AKS administrator and Grafana administrator Entra groups; the local user must belong to the Grafana Admin group before dashboard import.
- These master-pipeline variables:

  | Variable | Purpose |
  |---|---|
  | `aksAdminGroupObjectId` | Object ID of the AKS administrator group. |
  | `monitoringAlertEmail` | Recipient for the Container Insights restart alert (secret variable). |
  | `deployMetricsWorkspace` | Set to `true` to deploy the v1.4.1 metrics workspace and Grafana. |
  | `grafanaAdminGroupObjectId` | Object ID of the persistent Grafana administrator group. |

- A local workstation with Git, PowerShell, Azure CLI and Bicep, Azure DevOps CLI extension, `kubectl`, and `kubelogin`. The bootstrap expects the SSH public key at `$HOME/.ssh/ecommerce-agent.pub`.

The temporary VM retrieves the agent PAT from Key Vault at runtime. Never put the PAT in a command, YAML file, or repository. The deployment script selects the first Key Vault in the security resource group, while cleanup expects the configured project vault name; keep to the documented single-vault setup unless both scripts are updated together.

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

The script provisions the temporary agent, queues and monitors the master pipeline, then prints the application and Grafana endpoints. It imports the dashboard after the pipeline completes. A standalone Helm CD run requires an explicit image tag; the master pipeline supplies the common Build ID.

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

The cleanup removes project resources such as AKS, ACR, project monitoring components, and the temporary agent VM and networking. It preserves the resource groups, shared Key Vault and secret, Azure DevOps configuration, persistent authorization, and default/shared Azure Monitor Workspace. It is scoped to known project resources, not a subscription-wide deletion.

## What I validated

I ran the Infrastructure → Docker CI → Helm CD workflow end to end. The pipeline completed successfully, the ten application images were published to ACR, and the Robot Shop release ran on AKS. I also verified the application endpoint, imported the dashboard into a freshly provisioned Grafana instance, and confirmed that all four panels displayed live metrics. The Ready Pods panel showed 12 ready pods. I then ran the cleanup workflow and confirmed that it removed 26 discovered project targets while preserving shared resources.

The following figures show the deployed application, deployment endpoints, and live metrics view. Together they show what I deployed and the observability outcome I added in v1.4.1.

**Figure 1 — Robot Shop storefront.** I include the sample application to show the workload behind the platform; the v1.4.1 deployment and monitoring outcomes are shown in Figures 2 and 3.

![Robot Shop storefront](docs/images/robot-shop-application.png)

**Figure 2 — Application and Grafana endpoints.** The successful bootstrap reports both URLs after deployment. These endpoints are temporary and are not credentials.

![Application and Azure Managed Grafana endpoints](docs/images/deployment-endpoints-v1.4.1.png)

**Figure 3 — AKS workload metrics in Azure Managed Grafana.** The dashboard shows Ready Pods, CPU, memory, and container restarts; all four panels returned live data during validation.

![Grafana dashboard showing live AKS workload metrics](docs/images/grafana-workload-dashboard-v1.4.1.webp)

## Engineering challenge and learning

The most time-consuming v1.4.1 issue was making the Grafana dashboard import repeatable. My first approach resolved the Prometheus data-source UID dynamically, rewrote the dashboard JSON in memory, and imported a temporary file. The CLI argument handling and JSON encoding introduced extra failure modes. In one case, Grafana created the dashboard but its panels could not resolve the configured data source, so the dashboard appeared while showing errors or no metrics.

I simplified the flow: the bootstrap imports the original source-controlled dashboard JSON from its resolved absolute path with `az grafana dashboard import --overwrite true`. It then checks the imported dashboard UID and panel count. I tested the import against the live service and again during a fresh end-to-end deployment; the four panels showed live Prometheus metrics.

My main learning was to keep deployment artifacts unchanged where possible and validate the outcome, not just the resource creation. A dashboard that exists is not necessarily a working dashboard. I also kept Azure RBAC and Kubernetes RBAC distinct, and assigned `AcrPull` to the AKS kubelet identity—the identity that actually pulls the images.

## Security and limitations

- Robot Shop is an upstream demonstration application, not a production-ready commerce system.
- The storefront uses a public HTTP LoadBalancer on port 8080. TLS, ingress, and a custom domain are not configured.
- The pipeline avoids a client secret for Azure authentication through WIF, but Azure DevOps setup, PAT storage, Entra group membership, and scoped role grants remain manual prerequisites.
- Application pods do not use Azure Workload Identity, and application secrets are not integrated with Key Vault.
- Dashboard import is a local post-pipeline step and requires the signed-in Azure CLI user to have Grafana Admin access.
- Review Azure costs while resources are running and use the preview-first cleanup before deleting them.

## Next steps

I plan to continue from v1.4.1 by:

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

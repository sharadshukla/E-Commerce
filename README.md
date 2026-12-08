# Azure Cloud-Native E-Commerce Platform

**Current implementation: v1.4.1 — Azure infrastructure lifecycle, secure AKS delivery, and managed metrics observability.**

This repository extends the open-source [Instana Robot Shop](https://github.com/instana/robot-shop) microservices demo with Azure infrastructure, CI/CD, identity controls, monitoring, and cleanup automation. Robot Shop is the sample workload; this portfolio project focuses on the platform that builds, deploys, observes, and removes it. It is for learning and demonstration, not production commerce.

## Contents

- [Application and project evolution](#application-and-project-evolution)
- [v1.4.1 capabilities](#v141-capabilities)
- [Architecture](#architecture)
- [Identity and access](#identity-and-access)
- [Prerequisites and manual setup](#prerequisites-and-manual-setup)
- [Deploy](#deploy)
- [Application and Grafana access](#application-and-grafana-access)
- [Cleanup](#cleanup)
- [Verification and engineering learnings](#verification-and-engineering-learnings)
- [Security and limitations](#security-and-limitations)
- [Next iterations](#next-iterations)
- [Repository map](#repository-map)

## Application and project evolution

| Version | Platform milestone |
|---|---|
| [v1.0.0](https://github.com/sharadshukla/E-Commerce/releases/tag/v1.0.0) | Azure baseline with Bicep-provisioned ACR and AKS, Azure DevOps infrastructure deployment, Helm, and a public LoadBalancer. Image publishing, image-pull permissions, and Helm installation were manual. |
| [v1.1.0](https://github.com/sharadshukla/E-Commerce/releases/tag/v1.1.0) | Automated build and publishing of ten Robot Shop images to ACR using Azure DevOps and workload identity federation. |
| [v1.2.0](https://github.com/sharadshukla/E-Commerce/releases/tag/v1.2.0) | Added Helm CD with workload identity federation and namespace-scoped Kubernetes RBAC. ACR image pulls use the AKS kubelet managed identity. |
| [v1.3.0](https://github.com/sharadshukla/E-Commerce/releases/tag/v1.3.0) | Added PowerShell orchestration, a temporary Linux self-hosted agent, Infrastructure → Docker CI → Helm CD master pipeline, and guarded cleanup. |
| [v1.4.0](https://github.com/sharadshukla/E-Commerce/releases/tag/v1.4.0) | Added managed-identity Container Insights, Log Analytics, KQL investigations, restart alerting, and monitoring-resource cleanup. |
| **v1.4.1** | Adds Azure Monitor Workspace, AKS Managed Prometheus, Azure Managed Grafana, and automated import of a four-panel workload dashboard. |

Robot Shop is an upstream sample with ten application images plus Redis and RabbitMQ. The project’s work is the Azure platform and delivery lifecycle around that application.

## v1.4.1 capabilities

- Bicep provisions ACR, AKS, a dedicated Azure Monitor Workspace, and Azure Managed Grafana. The metrics workspace and Grafana are conditional on the Azure DevOps variable **deployMetricsWorkspace=true**.
- The infrastructure pipeline enables AKS Managed Prometheus and associates it with the dedicated workspace. Container Insights continues to send logs and Kubernetes inventory to Log Analytics.
- Grafana’s managed identity receives Monitoring Data Reader on the metrics workspace. A persistent Microsoft Entra security group receives Grafana Admin at the Grafana resource scope.
- After the master pipeline completes, the local PowerShell bootstrap reports the application and Grafana endpoints, imports the checked-in dashboard JSON, verifies its UID and four-panel count, and reports elapsed time on successful completion.
- Dashboard panels: Ready Pods, CPU Usage by Pod, Memory Usage by Pod, and Container Restarts over 15 minutes.
- Preview-first cleanup targets temporary application and agent resources while preserving shared resource groups, Key Vault configuration, Azure DevOps setup, persistent authorization, and the default Azure Monitor workspace.

The lifecycle is automated after Azure and Azure DevOps setup is complete. Resource groups, identities, role assignments, pipeline variables, Key Vault content, and local authentication are prerequisites; this is not a zero-setup or production deployment.

## Architecture

~~~mermaid
flowchart TD
    Operator["Operator<br/>PowerShell + Azure CLI + Azure DevOps CLI"]
    Setup["Prerequisites<br/>Resource groups · Key Vault/PAT<br/>WIF · RBAC · pipeline variables"]
    Bootstrap["Bootstrap Bicep<br/>Temporary Linux agent VM + managed identity"]
    Master["Azure DevOps master pipeline<br/>Infrastructure → Docker CI → Helm CD"]
    Runtime["Azure resources<br/>ACR + AKS + monitoring"]
    App["Robot Shop<br/>Helm workloads · public web LoadBalancer"]

    Operator --> Setup
    Operator --> Bootstrap
    Setup --> Bootstrap
    Bootstrap --> Master
    Master --> Runtime
    Runtime --> App
~~~

The bootstrap script validates the local checkout, deploys the temporary Linux agent, waits for the agent to come online, queues the master pipeline for the checked-out commit, and monitors it. The pipeline has three stages:

1. **Infrastructure:** deploys ACR, AKS, Kubernetes deployment access, Log Analytics/Container Insights alerting, and—when enabled—the metrics workspace and Grafana. It enables Container Insights and Managed Prometheus.
2. **Docker CI:** builds and pushes ten images to ACR with the pipeline Build ID as the shared tag.
3. **Helm CD:** validates AKS access and namespace RBAC, deploys Robot Shop, and checks Deployment and StatefulSet rollouts.

The local bootstrap then discovers the web and Grafana endpoints and imports/verifies the dashboard. Import runs under the locally signed-in identity, not as an Azure DevOps pipeline task.

### Observability data flow

~~~mermaid
flowchart LR
    subgraph AKS["AKS"]
        Workloads["Robot Shop workloads"]
        AMA["Azure Monitor Agent<br/>Container Insights"]
        Workloads --> AMA
    end
    Workloads --> Prom["AKS Managed Prometheus"]
    Prom --> AMW["Azure Monitor Workspace"]
    AMW --> Grafana["Azure Managed Grafana<br/>four-panel dashboard"]
    AMA --> LAW["Log Analytics Workspace"]
    LAW --> KQL["KQL investigations<br/>restart alert"]
~~~

The v1.4.0 logging path and v1.4.1 metrics path are separate: Container Insights sends logs and pod inventory to Log Analytics; Managed Prometheus sends metrics to the Azure Monitor Workspace queried by Grafana.

## Identity and access

~~~mermaid
flowchart TD
    Human["Human operator<br/>Microsoft Entra sign-in"]
    Local["Local PowerShell bootstrap<br/>queues pipeline · imports dashboard"]
    Pipeline["Azure DevOps master pipeline"]
    WIF["WIF service connections<br/>OIDC to Microsoft Entra ID"]
    Azure["Azure RBAC<br/>ARM · ACR · AKS access"]
    K8s["Kubernetes RBAC<br/>namespace-scoped Helm permissions"]
    Runtime["AKS runtime identities<br/>control plane · kubelet · Grafana"]

    Human --> Local
    Local --> Pipeline
    Pipeline --> WIF
    WIF --> Azure
    WIF --> K8s
    Azure --> Runtime
~~~

| Identity/control | Responsibility |
|---|---|
| Human operator | Authenticates locally to Azure and Azure DevOps; the signed-in Entra user imports the dashboard and must have Grafana access. |
| Azure DevOps WIF connections | Authenticate pipeline jobs without client secrets in YAML. One handles infrastructure/image publishing; the AKS bootstrap connection prepares namespace-scoped Kubernetes RBAC. |
| Temporary Linux VM system-assigned identity | Reads only the agent-registration PAT secret from Key Vault during bootstrap. Its access assignment and VM are temporary. |
| AKS control-plane identity | Manages supporting Azure resources for AKS. |
| AKS kubelet identity | Pulls application images from ACR using AcrPull. |
| Grafana system-assigned identity | Reads metrics from the dedicated workspace using Monitoring Data Reader. |
| Grafana Admin Entra group | Persistent group sg-ecommerce-grafana-admins receives Grafana Admin on the project Grafana resource. |
| Kubernetes RoleBinding | Limits Helm deployment to the robot-shop namespace. ReplicaSet permissions are read-only: get, list, and watch. |

Azure RBAC controls Azure resource operations; Kubernetes RBAC controls Kubernetes API operations. Service-connection grants and conditional role-assignment delegation are configured outside this repository and must use the intended scopes. Bicep creates project role assignments but does not create the persistent Entra group or prerequisite delegation.

The existing identity-flow image is [docs/images/azure-identity-flow-v1.3.0.png](docs/images/azure-identity-flow-v1.3.0.png). Pod-level Azure Workload Identity is not configured.

## Prerequisites and manual setup

1. **Azure:** select the intended subscription and create resource groups e-commerce-app, ecommerce-bootstrap-rg, and ecommerce-security-rg. Routine cleanup preserves these groups.
2. **Key Vault:** configure Azure RBAC in ecommerce-security-rg and store the Azure DevOps agent-registration PAT as azdo-agent-registration-pat. The temporary VM identity retrieves it; it is not stored in the repository. Deployment selects the first vault in the group while cleanup expects a specific name; use one intended vault there or align the scripts before adding another.
3. **Persistent identity/RBAC:** create the AKS administrator group and sg-ecommerce-grafana-admins. Configure the WIF service connections and scoped role grants, including the conditional delegation required for Bicep role assignments. Add the local operator to the Grafana Admin group and allow role propagation.
4. **Azure DevOps:** configure the organization/project, ecommerce-linux-pool, ecommerce-master-deployment, and service connections sc-az-ecommerce-wif and sc-az-ecommerce-aks-bootstrap-wif. The Helm RoleBinding subject must match the service principal used by the Helm connection.
5. **Pipeline variables:** define the following master pipeline variables before running the bootstrap:

   | Variable | Type | Purpose |
   |---|---|---|
   | aksAdminGroupObjectId | Regular | Entra group object ID for AKS administration. |
   | monitoringAlertEmail | Secret | Recipient for the Container Insights restart alert. |
   | deployMetricsWorkspace | Regular | Set to true to provision v1.4.1 workspace and Grafana. |
   | grafanaAdminGroupObjectId | Regular | Object ID of sg-ecommerce-grafana-admins. |

6. **Local workstation:** install Git, PowerShell, Azure CLI with Bicep, Azure DevOps CLI extension, kubectl, and kubelogin. The bootstrap requires the SSH public key at $HOME/.ssh/ecommerce-agent.pub. Authenticate to Azure and Azure DevOps; if using Azure DevOps CLI PAT login, enter the PAT interactively. Never put it in a command or repository.

Resource names and locations are configured in the scripts and pipelines. Keep those values aligned if changing them.

## Deploy

After the release changes are merged into main, use a clean and up-to-date main checkout. The script verifies the checkout and queues the master pipeline for its commit.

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

The script waits for the Linux agent and master pipeline. On successful completion it prints the Robot Shop URL, Grafana endpoint, dashboard import verification, and elapsed deployment time. The standalone Helm CD pipeline requires an explicit image tag; the master pipeline supplies the common Build ID.

## Application and Grafana access

Robot Shop is exposed by a public LoadBalancer over HTTP on port 8080. Open the URL printed by the bootstrap script. To look up the endpoint manually:

~~~powershell
az aks get-credentials --resource-group e-commerce-app --name ecommerce-aks
kubelogin convert-kubeconfig -l azurecli
kubectl get service web --namespace robot-shop
~~~

The bootstrap also prints the Azure Managed Grafana endpoint. It requires authorized Entra sign-in and a Grafana role; the URL is an endpoint, not a credential. Dashboard import uses the local Azure CLI identity. The checked-in dashboard is [docs/grafana/ecommerce-aks-workload-dashboard.json](docs/grafana/ecommerce-aks-workload-dashboard.json). If you need to look it up later, run:

~~~powershell
$grafanaUrl = az grafana show --resource-group e-commerce-app --name grafana-ecommerce-aks --query properties.endpoint -o tsv
$grafanaUrl
Start-Process $grafanaUrl
~~~

## Cleanup

Run cleanup locally, not on the temporary agent VM. Start with the preview and inspect the targets:

~~~powershell
$subscriptionId = az account show --query id -o tsv
.\infra\bootstrap\infra-cleanup.ps1 -SubscriptionId $subscriptionId
~~~

To execute cleanup, pass -Execute and type the confirmation phrase:

~~~powershell
.\infra\bootstrap\infra-cleanup.ps1 -SubscriptionId $subscriptionId -Execute
~~~

The script checks the subscription and resource inventory, blocks unexpected resources and active agent jobs, removes targeted project resources, and prints a per-resource verification report. It preserves the resource groups, shared Key Vault and secret, Azure DevOps pool/pipelines/service connections, persistent role grants, and default/shared Azure Monitor workspace. On successful completion it also prints cleanup elapsed time; an exception can skip that final timing line. It is scoped cleanup, not a subscription-wide purge. If AKS deletion fails or enters a failed state, inspect Azure operation status and remaining resources before retrying; do not routinely delete AKS-managed disks or load balancers manually.

## Verification and engineering learnings

### v1.4.1 evidence

The supplied screenshots show a successful Azure DevOps master pipeline run, the application and Grafana endpoints, and a Grafana dashboard with four populated panels, including 12 Ready Pods and live CPU/memory series.

![Azure DevOps master pipeline jobs succeeded](docs/images/azure-devops-master-pipeline-v1.4.1.webp)

![Application and Azure Managed Grafana endpoints](docs/images/deployment-endpoints-v1.4.1.png)

![Grafana dashboard with live AKS workload metrics](docs/images/grafana-workload-dashboard-v1.4.1.webp)

Earlier v1.3.0 evidence remains available for the agent and application foundation:

![Azure DevOps Linux self-hosted agent Online](docs/images/linux-agent-online-v1.3.0.png)

![Robot Shop application running](docs/images/robot-shop-running-v1.3.0.png)

![Helm release and AKS workloads](docs/images/helm-release-status-v1.3.0.png)

![Redis persistent volume claim Bound](docs/images/redis-pvc-bound-v1.3.0.png)

The pipeline screenshot is from commit 1eebaaa7. The later branch-tip change simplified the local dashboard importer and updated ignore rules; the pipeline YAML was unchanged. The operator confirmed a fresh end-to-end run with the final import implementation. The dashboard imported into the newly provisioned Grafana instance, all four panels displayed live metrics, and the deployment completion and elapsed-time output were checked. The later branch-tip changes did not modify pipeline YAML.

The operator also confirmed the latest cleanup retest, including the Azure Monitor Workspace deletion with --yes. A cleanup run removed 26 discovered targets while preserving shared resources.

### Engineering learnings

- Azure RBAC and Kubernetes RBAC authorize different operations and scopes.
- Grant AcrPull to the AKS kubelet identity, which pulls images, rather than the control-plane identity.
- Keep Container Insights logs and Managed Prometheus metrics as separate paths with their own workspaces.
- The initial dashboard import transformed JSON, substituted a data-source UID, and created a temporary file. CLI argument handling and encoding issues followed, and panels could exist while showing data-source errors. The validated approach imports the original UTF-8 JSON by its resolved absolute path with --overwrite true, then checks the imported UID and panel count. The source file remains unchanged.
- Test a deployment component independently against the real service, then verify it in the complete deployment path.

## Security and limitations

- Robot Shop is an upstream demonstration application, not production-ready.
- The web LoadBalancer is public HTTP on port 8080; TLS, ingress, and custom domain are not configured.
- Application pods do not use Azure Workload Identity; application secrets are not integrated with Key Vault.
- Restrict access to the Helm pipeline connection, which can manage workloads in its namespace.
- Do not commit PATs, secrets, kubeconfigs, or local infrastructure backup JSON files.
- The dashboard uses a fixed Prometheus data-source UID. The fresh-deployment import and panel checks passed; verify this UID again if the Grafana or Prometheus data-source configuration changes.
- Review Azure costs while resources are running and clean up when finished.

## Next iterations

1. Move orchestration off the local Windows workstation to Microsoft-hosted agents or an Azure Linux host. Consider an on-demand agent VM lifecycle, potentially orchestrated with Azure Functions.
2. Extend AKS observability and alert coverage based on verified operational needs.
3. Evaluate Key Vault integration for application secrets where the sample supports it.
4. Explore AI-assisted Kubernetes troubleshooting using verified logs and metrics, with controlled, auditable actions.

## Repository map

- infra/main.bicep and infra/modules/ — ACR, AKS, Log Analytics, alerts, Azure Monitor Workspace, and Managed Grafana.
- infra/bootstrap/ — temporary agent VM Bicep, cloud-init, deployment orchestration, and cleanup.
- ansible/playbook.yml — Linux agent and toolchain setup.
- azure-pipelines-master.yml and pipelines/ — Infrastructure → Docker CI → Helm CD workflow and templates.
- AKS/rbac/ and AKS/helm/ — namespace permissions and the Robot Shop Helm chart.
- docs/grafana/ecommerce-aks-workload-dashboard.json — source dashboard definition.
- docs/observability-v1.4.1-notes.md — v1.4.1 metrics/Grafana implementation and verification.
- docs/observability-v1.4.0-notes.md — prior logging, KQL, and alerting milestone.
- docs/images/ — deployment and observability evidence.

The upstream application is distributed under the included [LICENSE](LICENSE). Optional Fluentd and load-generation materials are separate from the verified AKS deployment path.

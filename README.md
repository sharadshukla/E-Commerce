# Azure E-Commerce Platform on AKS

**Current implementation: v1.4.0 — Azure Monitor, Container Insights, operational alerting, and verified infrastructure lifecycle for the Robot Shop sample.**

This project extends [Instana Robot Shop](https://github.com/instana/robot-shop), an upstream microservices demonstration, with Azure infrastructure and delivery automation. The sample application is the workload; this portfolio project focuses on how it is provisioned, built, deployed, secured, and cleaned up on Azure. It is for learning and demonstration, not production commerce.

v1.4.0 builds on the v1.3.0 orchestrated delivery workflow with managed-identity-based AKS monitoring, centralized logs and pod inventory, a Bicep-provisioned restart alert with an email action group, and verified monitoring-resource cleanup.

## Contents

- [Application foundation](#application-foundation)
- [Project evolution](#project-evolution)
- [What v1.4.0 implements](#what-v140-implements)
- [Deployment architecture](#deployment-architecture)
- [Observability and operational alerting](#observability-and-operational-alerting)
- [Platform foundations and decisions](#platform-foundations-and-decisions)
- [Identity and access](#identity-and-access)
- [Prerequisites and manual setup](#prerequisites-and-manual-setup)
- [Deploy](#deploy)
- [Access the application](#access-the-application)
- [Clean up temporary infrastructure](#clean-up-temporary-infrastructure)
- [Verified evidence](#verified-evidence)
- [Security and limitations](#security-and-limitations)
- [Next iterations](#next-iterations)
- [Repository map](#repository-map)

## Application foundation

Robot Shop is an open-source sample e-commerce application composed of ten application images plus supporting Redis and RabbitMQ workloads. This repository builds on that application rather than presenting it as newly developed here. The engineering work progressed from getting the sample onto AKS to automating image delivery, adding secure Helm deployment, and orchestrating the infrastructure lifecycle.

## Project evolution

The sequence below shows the incremental delivery of platform capabilities. **v1.4.0 is documented here for release preparation**; publication of its GitHub tag/release is a separate step.

```mermaid
flowchart LR
    v100["v1.0.0<br/>Azure platform baseline"] --> v110["v1.1.0<br/>Automated Docker CI"] --> v120["v1.2.0<br/>Secure Helm CD"] --> v130["v1.3.0<br/>Orchestrated lifecycle"] --> v140["v1.4.0<br/>Azure observability"]
```

| Version | Milestone |
|---|---|
| [v1.0.0](https://github.com/sharadshukla/E-Commerce/releases/tag/v1.0.0) | Established the Azure baseline: modular Bicep for ACR and AKS, an Azure DevOps infrastructure pipeline using WIF, AKS deployment with Helm, and public web access through a LoadBalancer. Image publishing, kubelet `AcrPull` assignment, and Helm installation were still manual. |
| [v1.1.0](https://github.com/sharadshukla/E-Commerce/releases/tag/v1.1.0) | Automated builds and publishing of all ten application images to ACR using Azure DevOps Build IDs, WIF, and registry-scoped `AcrPush`; Bicep parameters controlled conditional ACR/AKS provisioning. AKS deployment, kubelet `AcrPull`, and Helm installation remained manual. |
| [v1.2.0](https://github.com/sharadshukla/E-Commerce/releases/tag/v1.2.0) | Added secure Helm CD with WIF and namespace-scoped Kubernetes RBAC, explicit image-tag selection, and AKS image pulls through the kubelet managed identity. Infrastructure, image publishing, and Helm deployment remained separate pipeline runs. Validated with image tag `77`, Helm revision `2`, 12 Running pods, and 11 ready Deployments. |
| **v1.3.0** | Bootstraps a temporary Linux agent, orchestrates Infrastructure → Docker CI → Helm CD at the verified repository commit, discovers the application endpoint, and provides guarded cleanup. |
| **v1.4.0 — release candidate** | Adds Log Analytics, managed-identity-based Container Insights, KQL, Bicep-managed restart alert and email action group, and verified project-resource cleanup. |

## What v1.4.0 implements

- Bicep provisions ACR and AKS in an existing application resource group. It also grants the AKS **kubelet managed identity** `AcrPull` on ACR.
- Bootstrap Bicep provisions an Ubuntu 24.04 VM and its network resources in a separate, existing resource group. Cloud-init checks out the exact repository commit; Ansible installs Docker, Azure CLI, PowerShell Core, `kubectl`, `kubelogin`, Helm, and the Azure DevOps agent.
- The VM's system-assigned managed identity retrieves the Azure DevOps agent-registration PAT from a pre-existing Key Vault secret. The PAT is not placed in the repository or cloud-init configuration.
- A local PowerShell script verifies the checked-out `main` commit and clean working tree, deploys the agent VM, waits for its agent to come online, queues the master pipeline at that exact Git revision, and monitors the run.
- The master pipeline runs Infrastructure, Docker CI, and Helm CD stages in sequence. Docker CI builds and pushes ten Robot Shop images with one shared `Build.BuildId` tag; Helm CD uses that tag and checks workload rollouts.
- Bicep provisions a dedicated Log Analytics workspace plus a scheduled-query restart alert and email action group. The infrastructure pipeline enables Container Insights with managed identity and version-controlled collection settings, allowing Azure to generate the Container Insights DCR and association.
- KQL queries support container-log freshness checks, pod inventory inspection, application-error investigation, and restart-increase detection.
- A separate, preview-first cleanup script removes temporary AKS, ACR, application monitoring resources, agent VM, and related resources while preserving resource groups and persistent Azure DevOps/Key Vault configuration. The 27 November 2026 run verified all 15 discovered cleanup targets removed without manual deletion.

This is an automated deployment lifecycle with explicit manual prerequisites. It is not a zero-touch or one-click deployment: resource groups, Key Vault content, Azure DevOps connections and permissions, and local authentication must be prepared first.

## Deployment architecture

```mermaid
flowchart TD
    Operator["Operator<br/>PowerShell + Azure CLI / DevOps CLI"]
    Prereqs["Pre-existing setup<br/>resource groups · Key Vault/PAT<br/>Azure DevOps pool · WIF connections"]
    Bootstrap["Bootstrap Bicep<br/>Ubuntu agent VM + network + managed identity"]
    Configure["cloud-init + Ansible<br/>toolchain and Azure DevOps agent"]
    Master["Master pipeline<br/>Infrastructure → Docker CI → Helm CD"]
    Azure["Application resource group<br/>ACR + AKS + AcrPull + monitoring"]
    App["Robot Shop on AKS<br/>web LoadBalancer :8080"]
    Access["Local endpoint discovery<br/>or kubectl service lookup"]

    Operator --> Bootstrap
    Prereqs --> Bootstrap
    Bootstrap --> Configure --> Master
    Master --> Azure --> App
    Master --> Access
    App --> Access
```

The master pipeline is defined in [`azure-pipelines-master.yml`](azure-pipelines-master.yml) and is queued by [`infra/bootstrap/infra-deploy.ps1`](infra/bootstrap/infra-deploy.ps1). Its YAML has CI and PR triggers disabled. The local script pins the run to the checked-out commit; the three stages execute on the temporary Linux self-hosted agent pool. For the documented user workflow, run it from an up-to-date `main` checkout. Standalone infrastructure, Docker CI, and Helm CD pipeline entry points remain available for isolated runs.

| Resource | Current configuration |
|---|---|
| ACR | Basic SKU; admin account disabled. |
| AKS | Managed Microsoft Entra integration with native Kubernetes RBAC and local accounts disabled; one `Standard_D2as_v6` system pool autoscaling from one to three nodes. |
| Agent VM | Ubuntu 24.04, `Standard_D2s_v4`, system-assigned managed identity; deployed in East US with a public IP and an NSG that denies inbound Internet traffic. |
| Observability | Dedicated `law-ecommerce-aks` workspace; managed-identity Container Insights; Azure-generated DCR; Bicep-managed restart alert and email action group. |

### End-to-end sequence

1. The local script validates Git state and deploys the Ubuntu agent VM from `infra/bootstrap/main.bicep`.
2. Cloud-init clones the public repository and checks out the exact verified commit. Ansible configures the agent and its build tools.
3. The script verifies the agent is online, queues `ecommerce-master-deployment` for the checked-out `main` commit, and waits for completion.
4. The master pipeline deploys ACR, AKS, the dedicated Log Analytics workspace, and monitoring alert resources; enables Container Insights; bootstraps the `robot-shop` namespace and Kubernetes RBAC; builds/pushes images; then installs or upgrades the Helm release and verifies Deployments and StatefulSets.
5. After pipeline success, the local script attempts to discover the web Service endpoint. This final display is informational: if local AKS access or tools are unavailable, deployment can still have succeeded and the endpoint can be queried manually.

## Observability and operational alerting

v1.4.0 adds centralized AKS logging and a basic restart alert on top of the automated v1.3.0 deployment lifecycle.

```mermaid
flowchart TB
    subgraph AKS[AKS · robot-shop namespace]
        Pods[Robot Shop containers] --> AMA[Azure Monitor Agent]
    end
    DCR[Azure-generated Container Insights DCR] -. collection settings .-> AMA
    AMA -->|Managed identity| LAW[(Log Analytics workspace)]
    LAW --> KQL[KQL investigations]
    LAW --> Alert[Restart scheduled-query alert · Sev 2]
    Alert --> Group[Email action group] --> Inbox[Notification recipient]
```

Bicep provisions the workspace, scheduled-query alert, and action group in `e-commerce-app`. The infrastructure pipeline enables Container Insights using `infra/monitoring/data-collection-settings.json`; the add-on creates its **single authoritative** DCR and AKS association. The collected streams are `Microsoft-ContainerLogV2`, `Microsoft-KubeEvents`, and `Microsoft-KubePodInventory`, with a five-minute collection interval and `kube-system` excluded.

The restart rule compares observed `ContainerRestartCount` values within its query window; it uses a 15-minute evaluation frequency, Severity 2, and an email action group. Sampling may miss short-lived increases, so this is a demonstration alert, not a comprehensive availability guarantee.

**Verified:** the 27 November 2026 fresh deployment enabled managed-identity Container Insights; `ContainerLogV2` returned **1,399** `robot-shop` records with fresh ingestion; the Bicep-created alert and action group existed and were enabled, with an email receiver. An earlier portal-created alert was triggered using a controlled `CrashLoopBackOff` test and delivered a Sev 2 email; that trigger test was **not repeated for the Bicep-created rule**. The latest cleanup then verified removal of all 15 project targets, including the alert and action group, without manual deletion.

For the compact dependency diagram, KQL queries, verification evidence and cleanup boundaries, see [Observability implementation notes](docs/observability-v1.4.0-notes.md).

## Platform foundations and decisions

| Choice | Why it is used | Current scope |
|---|---|---|
| Bicep in existing resource groups | Keeps Azure resource configuration declarative and repeatable. | The operator creates the resource groups and persistent Key Vault configuration before deployment. |
| Workload identity federation | Lets Azure DevOps authenticate without storing an Azure client secret in pipeline YAML. | Service connections, their role assignments, and Kubernetes RBAC still require setup and review. |
| Separate registry identities | Keeps the ACR admin account disabled; the build identity publishes images and the AKS kubelet identity pulls them. | The master pipeline assigns `AcrPull` to the current kubelet identity during infrastructure provisioning. |
| Helm for application workloads | Packages the microservices, Services, image values, and release lifecycle in one chart. | The master pipeline installs/upgrades it with the Docker CI `Build.BuildId` and verifies rollout status. |
| Autoscaling AKS system pool | Provides a simple, cost-conscious learning cluster that can scale between one and three nodes. | This is node autoscaling; the project does not configure application HPA. |
| Public LoadBalancer for the web Service | Provides a direct browser path to demonstrate the sample application. | It exposes HTTP on port `8080`; ingress, TLS, and a custom domain are not configured. |
| Single Container Insights onboarding path | Avoids conflicting DCRs: Azure CLI enables the add-on and Azure creates the DCR/association. | Bicep manages the Log Analytics workspace and alert resources, but not a competing custom DCR. |

## Identity and access

The Mermaid diagram summarizes the delivery and identity foundation established in v1.3.0 and retained in v1.4.0. The companion diagram below expands it by phase: solid paths show implemented access, while the dashed pod-level Azure Workload Identity path is future scope and is not configured. The temporary agent VM uses a system-assigned managed identity; no user-assigned identity is configured for the VM.

```mermaid
flowchart TD
    Human["Human operator<br/>Microsoft Entra sign-in"]
    Local["Local Azure CLI + Azure DevOps CLI<br/>deploy / queue / cleanup"]
    Pipeline["Azure DevOps master pipeline"]
    WIF["Azure DevOps service connections<br/>OIDC workload identity federation"]
    ARM["Azure Resource Manager<br/>Bicep + role assignments"]
    K8sBootstrap["AKS bootstrap connection<br/>namespace + Role + RoleBinding"]
    Helm["Docker / Helm pipeline connection<br/>AcrPush + AKS access"]
    VM["Linux agent VM<br/>system-assigned managed identity"]
    KV["Key Vault secret<br/>agent registration PAT"]
    AKS["AKS control-plane<br/>system-assigned identity"]
    Kubelet["AKS kubelet managed identity"]
    ACR["ACR"]
    API["Kubernetes API<br/>native Kubernetes RBAC"]
    App["Robot Shop pods"]

    Human --> Local
    Local -->|"queues at checked-out SHA"| Pipeline
    Pipeline --> WIF
    WIF --> ARM
    WIF --> K8sBootstrap --> API
    WIF --> Helm --> API
    VM -->|"Key Vault Secrets User at secret scope"| KV
    AKS -->|"manages Azure resources"| ARM
    Kubelet -->|"AcrPull"| ACR
    API --> App
```

![Azure DevOps and AKS identity phases, access boundaries, and future pod identity scope](docs/images/azure-identity-flow-v1.3.0.png)

| Identity or control | Purpose in this deployment |
|---|---|
| Human operator | Signs in locally to Azure and Azure DevOps CLI to deploy, queue, and clean up. This is separate from the pipeline WIF identities and the VM's Key Vault retrieval path. |
| Azure DevOps WIF service connections | `sc-az-ecommerce-wif` is used by infrastructure, Docker CI, and Helm CD tasks. `sc-az-ecommerce-aks-bootstrap-wif` obtains AKS credentials and applies the namespace and RBAC manifests. No client secret is stored in pipeline YAML. |
| Linux VM system-assigned managed identity | Receives `Key Vault Secrets User` at the agent-registration secret scope and reads the PAT during Ansible configuration. Sensitive Ansible tasks use `no_log`. Cleanup removes this temporary role assignment. |
| AKS control-plane and kubelet identities | The control-plane identity manages Azure resources. Bicep grants `AcrPull` to the kubelet identity, which performs node-level image pulls. This avoids assigning image-pull access to the wrong identity. |
| Kubernetes RBAC | The bootstrap connection creates the namespace-scoped Role and RoleBinding. Helm CD runs as the service principal named by the RoleBinding subject; that object ID must match the identity behind the pipeline connection. ReplicaSet access is read-only (`get`, `list`, `watch`). |

Azure RBAC governs Azure resource operations and access to AKS credentials; Kubernetes RBAC governs actions against the Kubernetes API. The exact role assignments for the Azure DevOps service connections are configured outside this repository and must be reviewed at the appropriate scope. Infrastructure deployment also needs permission to create the ACR role assignment.

## Prerequisites and manual setup

Complete these prerequisites before running the bootstrap script:

1. **Azure resource groups:** Create `e-commerce-app`, `ecommerce-bootstrap-rg`, and `ecommerce-security-rg` in the target subscription. The scripts deploy into these existing groups and cleanup preserves them.
2. **Key Vault:** Create the intended vault in `ecommerce-security-rg`, use the Azure RBAC permission model, and store the agent-registration PAT as `azdo-agent-registration-pat`. The PAT must be valid for agent registration and is read only by the VM identity at the secret scope. The current deploy script selects the first vault in that resource group, while cleanup expects `kv-ecommerce-agent-26641`; keep the intended vault as the only vault there or align both scripts before using multiple vaults.
3. **Azure DevOps:** Configure organization `sharadshukla19`, project `e-commerce-app`, the `ecommerce-linux-pool`, the `ecommerce-master-deployment` pipeline, and the two WIF service connections named above. Grant those identities the Azure and Kubernetes permissions their pipeline tasks require. Define both master pipeline variables **before** running `infra-deploy.ps1`: `aksAdminGroupObjectId` (regular variable: Microsoft Entra administrator group object ID) and `monitoringAlertEmail` (secret variable: destination email address for Azure Monitor alerts). These must be available to the infrastructure pipeline. Do not store the email value in YAML or source control. Ensure the Helm RoleBinding subject matches the Helm pipeline service principal object ID.
4. **Local workstation:** Install Git, PowerShell, Azure CLI with Bicep, and the Azure DevOps CLI extension (`az extension add --name azure-devops`). Authenticate to the intended Azure subscription and Azure DevOps organization. If using PAT authentication for the local Azure DevOps CLI, sign in interactively with [`az devops login`](https://learn.microsoft.com/en-us/azure/devops/cli/log-in-via-pat?view=azure-devops) and enter the token at its prompt; do not put the PAT in a command, script, or repository. This operator sign-in path is separate from the VM retrieving the agent-registration PAT from Key Vault. The script also requires the SSH public key at `$HOME/.ssh/ecommerce-agent.pub`; password-based SSH is disabled.
5. **Endpoint lookup:** To have the local script display the application link, install `kubectl` and `kubelogin` locally and ensure your signed-in Entra user has AKS access. These tools and permissions are not required to open an already discovered public URL.

The bootstrap script currently assumes the resource names, region, VM size, agent pool, and organization values set in the script. If you change these values, keep the bootstrap, master pipeline, infrastructure, and cleanup configuration aligned.

## Deploy

After the intended commit is pushed to the branch you will deploy, run from the repository root in PowerShell. The script validates that local `HEAD` matches the corresponding remote branch head and that the working tree is clean. The example below assumes the v1.4.0 release has been merged into `main`.

```powershell
git switch main
git fetch origin
git pull --ff-only origin main
git status --short
git rev-parse HEAD
git rev-parse origin/main

az login
az account set --subscription '<subscription-id>'
# Ensure the Azure DevOps CLI is authenticated for the configured organization.

.\infra\bootstrap\infra-deploy.ps1
```

For the checked-out branch, the script checks that `HEAD` matches its remote head and queues the master pipeline with that exact commit SHA. It verifies cloud-init completion, PowerShell Core, the agent service, and the Azure DevOps agent's Online status before queueing. It waits up to 90 minutes for the pipeline. The deployment can take several minutes while Azure resources and the application workloads start.

The `Build.BuildId` is the image tag shared by the Docker CI and Helm CD stages. The standalone Helm CD pipeline requires an explicit `imageTag`; the master pipeline supplies its shared build ID automatically.

## Access the application

After the master pipeline succeeds, the local bootstrap script attempts endpoint discovery using a temporary kubeconfig, which it removes afterward. It needs local `kubectl`, `kubelogin`, Azure CLI authentication, and AKS access. A discovery failure is reported as a warning and does not reverse a successful deployment.

To retrieve the endpoint manually:

```powershell
az aks get-credentials --resource-group e-commerce-app --name ecommerce-aks
kubelogin convert-kubeconfig -l azurecli
kubectl get service web --namespace robot-shop
```

Open `http://<EXTERNAL-IP>:8080` after the LoadBalancer address appears. The endpoint is public HTTP; this project does not configure ingress, a custom domain, or TLS.

## Clean up temporary infrastructure

Run cleanup locally, **not on `ecommerce-agent-vm`**. Start with the preview, inspect every target, then pass `-Execute` only when the listed resources are the intended temporary deployment:

```powershell
$subscriptionId = az account show --query id -o tsv
.\infra\bootstrap\infra-cleanup.ps1 -SubscriptionId $subscriptionId
```

For deletion, run the same command with `-Execute` and type the requested confirmation phrase when prompted:

```powershell
.\infra\bootstrap\infra-cleanup.ps1 -SubscriptionId $subscriptionId -Execute
```

Cleanup verifies the selected subscription and expected resource inventory. It blocks deletion if it finds unexpected resources or an agent with an active job. After explicit confirmation (`DELETE ECOMMERCE INFRA`), it removes the restart alert and action group, AKS, ACR, dedicated Log Analytics workspace and Container Insights DCR, temporary Azure DevOps agent registration and role assignment, agent VM/disk/networking, and checks the AKS-managed resource group. The script prints discovered targets and a verified resource-by-resource outcome report. On 27 November 2026 it reported all 15 discovered targets removed without manual deletion.

**Preserved:** all three resource groups; the Key Vault and PAT secret; Azure DevOps agent pool, pipelines, and service connections; persistent role assignments; and the default/shared Azure Monitor workspace. Cleanup is targeted at the known deployment resources, **not** a subscription-wide resource purge. Check out-of-scope Prometheus resources separately before deleting them.

## Verified evidence

The underlying v1.3.0 workflow was exercised successfully: the Linux agent came Online; the Infrastructure, Docker CI, and Helm CD stages completed; Robot Shop was deployed and opened in a browser; and controlled cleanup verified removal of temporary resources while preserving the persistent configuration listed above.

The 20 November 2026 v1.3.0 deployment captures show Helm release `robot-shop` as `deployed` at revision `1`, all **10 Deployments** ready, the Redis StatefulSet ready, and all **12 pods** Running with zero restarts. The Redis PVC was Bound, the Linux agent was Online, and the web application loaded successfully.

![Azure DevOps master pipeline with Infrastructure, Docker CI, and Helm CD stages successful](docs/images/master-pipeline-stages-v1.3.0.png)

![Azure DevOps Linux self-hosted agent Online](docs/images/linux-agent-online-v1.3.0.png)

![Robot Shop web application running](docs/images/robot-shop-running-v1.3.0.png)

![Helm release deployed with AKS Services, ready Deployments, and Running pods](docs/images/helm-release-status-v1.3.0.png)

*The public LoadBalancer IP is partially redacted in this capture.*

![Redis persistent volume claim Bound](docs/images/redis-pvc-bound-v1.3.0.png)

**v1.4.0 verification (27 November 2026):** The refreshed `infra-deploy.ps1` run completed the master pipeline, and Robot Shop was reachable. Container Insights reported `addonProfiles.omsagent.enabled=true` and `useAADAuth="true"`; `ContainerLogV2` returned 1,399 records from `robot-shop` with latest event at 16:10:54 UTC and latest ingestion at 16:11:28 UTC. The newly Bicep-provisioned scheduled-query rule and action group were enabled; the action group had the configured email receiver. The subsequent cleanup reported 15 targets `REMOVED` and no remaining discovered targets, including AKS, ACR, LAW, DCR, alert/action group, agent VM and AKS-managed resource group. This verifies targeted cleanup, not absence of unrelated subscription resources.

## Security and limitations

- Robot Shop is an upstream sample and is not production-ready. MySQL data is not persistent in this chart; Redis uses a PVC and expects a StorageClass named `default`.
- The web Service is a public LoadBalancer over HTTP on port 8080. No TLS, ingress, or custom domain is configured.
- The agent VM receives a public IP, but its NSG denies inbound Internet traffic. Bootstrap status checks use Azure VM Run Command; the configured SSH key does not imply direct Internet SSH access. The VM requires outbound connectivity to retrieve packages and reach GitHub, Azure, and Azure DevOps.
- The Key Vault integration stores the Azure DevOps agent-registration PAT only. Application secrets are not moved into Key Vault, and AKS Workload Identity for application pods is not configured.
- The Helm Role is namespace-scoped but has create/update/patch/delete access to several workload resources and secrets so Helm can manage its release. Restrict who can use the corresponding Azure DevOps connection.
- Some bootstrap dependencies are not version-pinned: the Ubuntu image uses `latest`, and Ansible installs current package/tool versions for several components. Rebuilds can therefore differ over time even when the source commit is fixed.
- The bootstrap Key Vault lookup and cleanup vault name differ as described above. This assumes a single intended vault in the security resource group.
- The ReplicaSet read-only RBAC refinement (`get`, `list`, `watch`) was documented earlier; independent rule-by-rule live-cluster verification was not repeated in the v1.4.0 observability test.
- `KubePodInventory` restart detection depends on sampled observations; the Bicep-created rule was not independently triggered in the latest run.
- The default Azure Monitor workspace and any Prometheus DCRs, associations, or rule groups are not owned by the v1.4.0 cleanup workflow; their lifecycle requires separate review.

## Next iterations

1. Remove the remaining local Windows orchestration dependency by moving bootstrap and deployment control to a hosted controller or Azure Linux host.
2. **v1.4.1 (planned):** add Azure Monitor managed service for Prometheus and Azure Managed Grafana; verify metrics, dashboards, costs, and cleanup separately.
3. Extend Key Vault use to application-secret management where the sample application supports it.
4. Explore AI-assisted Kubernetes troubleshooting with observable signals and controlled remediation.

## Repository map

- `infra/main.bicep`, `infra/modules/` — application infrastructure, ACR pull role assignment, dedicated Log Analytics workspace, and monitoring alert resources.
- `infra/bootstrap/` — agent VM Bicep, cloud-init, deploy orchestration, and controlled cleanup.
- `ansible/playbook.yml` — Linux agent and toolchain provisioning.
- `azure-pipelines-master.yml` — Infrastructure → Docker CI → Helm CD orchestration.
- `azure-pipelines.yml`, `pipelines/` — standalone pipelines and reusable stage templates.
- `AKS/rbac/` — namespace Role and RoleBinding for Helm deployment.
- `AKS/helm/` — Robot Shop Helm chart and chart-specific guidance.
- `infra/monitoring/data-collection-settings.json` — version-controlled Container Insights streams, collection interval and namespace filter.
- `docs/observability-v1.4.0-notes.md` — observability architecture, operational KQL queries and verification evidence.
- `docs/images/` — historical deployment evidence and captures.

The upstream application is licensed under the terms in [LICENSE](LICENSE). Optional upstream Fluentd and load-generation examples are not part of the verified Azure deployment workflow.
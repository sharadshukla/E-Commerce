# Azure Cloud-Native E-Commerce Platform

This repository extends the open-source [Instana Robot Shop](https://github.com/instana/robot-shop) microservices demo with Azure infrastructure, CI/CD, identity controls, observability, and cleanup automation. Robot Shop provides the sample workload; the implementation focuses on the platform that provisions, builds, deploys, observes, and removes it. The project is intended for learning and demonstration, not production commerce.

Robot Shop includes ten application images and supporting Redis and RabbitMQ services. The platform work covers the Azure resources and delivery workflow needed to run this distributed sample on AKS.

**Current implementation: v1.4.3 — service reliability engineering on AKS.**

The platform now correlates infrastructure health, controlled performance testing and gateway-observed API reliability. A dedicated eight-panel Azure Managed Grafana dashboard calculates HTTP success and latency SLIs, evaluates demonstration SLOs, and tracks HTTP error budgets using existing Log Analytics telemetry.

**Key result:** a controlled Catalogue disruption exposed a 40% HTTP success rate and an exhausted error budget, even though successful requests remained fast and Kubernetes later reported all 12 pods ready. This distinction is central to production reliability engineering.

See [business value and platform evolution](docs/business-value.md) for the organizational needs, operational benefits and evidence across all eight milestones.

## Contents

- [Project evolution](#project-evolution)
- [v1.4.3 capabilities](#v143-capabilities)
- [Service reliability at a glance](#service-reliability-at-a-glance)
- [Performance testing](#performance-testing)
  - [Architecture](#architecture)
  - [Choose a testing mode](#choose-a-testing-mode)
  - [Profiles and results](#profiles-and-results)
- [Architecture and workflow](#architecture-and-workflow)
  - [Overall platform architecture](#overall-platform-architecture)
  - [Deployment workflow](#deployment-workflow)
  - [Metrics and logging paths](#metrics-and-logging-paths)
- [Identity and access decisions](#identity-and-access-decisions)
- [Deployment prerequisites](#deployment-prerequisites)
  - [Adapting the deployment to another environment](#adapting-the-deployment-to-another-environment)
- [Run the platform](#run-the-platform)
  - [Application and Grafana access](#application-and-grafana-access)
  - [Clean up temporary resources](#clean-up-temporary-resources)
- [Validation and evidence](#validation-and-evidence)
  - [v1.4.3 validation](#v143-validation)
  - [Healthy operation](#healthy-operation)
  - [Controlled failure and recovery](#controlled-failure-and-recovery)
  - [v1.4.2 performance baseline (historical)](#v142-performance-baseline-historical)
  - [Workload metrics during testing](#workload-metrics-during-testing)
- [Engineering decisions and lessons](#engineering-decisions-and-lessons)
- [Security and limitations](#security-and-limitations)
- [Next steps](#next-steps)
- [Repository guide](#repository-guide)
- [Related documentation](#related-documentation)

## Project evolution

Each release builds on the previous platform milestone. The release history gives the context; this README focuses on the v1.4.3 implementation.

| Release | Main platform milestone |
|---|---|
| [v1.0.0](https://github.com/sharadshukla/E-Commerce/releases/tag/v1.0.0) | Established the Azure baseline with Bicep-provisioned ACR and AKS, Azure DevOps infrastructure deployment, Helm, and a public LoadBalancer. Image publishing, image-pull permissions, and application deployment were manual. |
| [v1.1.0](https://github.com/sharadshukla/E-Commerce/releases/tag/v1.1.0) | Automated building and publishing of the ten Robot Shop application images to ACR using Azure DevOps and workload identity federation. |
| [v1.2.0](https://github.com/sharadshukla/E-Commerce/releases/tag/v1.2.0) | Added Helm CD with workload identity federation and namespace-scoped Kubernetes RBAC. AKS nodes pull images through the kubelet managed identity. |
| [v1.3.0](https://github.com/sharadshukla/E-Commerce/releases/tag/v1.3.0) | Added PowerShell lifecycle orchestration, a temporary Linux self-hosted agent, the Infrastructure → Docker CI → Helm CD master pipeline, and guarded cleanup. |
| [v1.4.0](https://github.com/sharadshukla/E-Commerce/releases/tag/v1.4.0) | Added managed-identity Container Insights, Log Analytics, KQL investigations, restart alerting, and monitoring-resource cleanup. |
| [v1.4.1](https://github.com/sharadshukla/E-Commerce/releases/tag/v1.4.1) | Added Azure Monitor Workspace, AKS Managed Prometheus, Azure Managed Grafana, and a four-panel workload dashboard. |
| [v1.4.2](https://github.com/sharadshukla/E-Commerce/releases/tag/v1.4.2) | Added containerized k6 smoke, load, stress and spike testing with optional deployment integration and a standalone Azure DevOps pipeline. |
| **v1.4.3** | Adds structured NGINX gateway telemetry, KQL-based API SLIs/SLOs and error budgets, secure automated reliability dashboard import, and a controlled failure/recovery experiment. |

## v1.4.3 capabilities

| Capability | Architectural purpose |
|---|---|
| Structured NGINX HTTP events | Observe requests at a consistent gateway boundary without instrumenting every microservice. |
| Container Insights and Log Analytics reuse | Collect gateway events through the existing monitoring path, without an additional log shipper or workspace. |
| API reliability dashboard | Evaluate availability and successful-request latency across six classified API routes. |
| HTTP error budget | Quantify how observed failures compare with the allowed failure rate in the selected window. |
| Secure, repeatable import | Scope Grafana's managed identity to the project workspaces; import and verify both dashboards during bootstrap. |
| Controlled failure and recovery | Validate the observability of real HTTP failures and distinguish pod readiness from API recovery. |

The existing four-panel workload dashboard and k6 test pipeline remain in place. No new persistent infrastructure or separate monitoring product is required by the reliability feature.

## Service reliability at a glance

~~~mermaid
flowchart TD
    U["Client / k6"] --> W["NGINX web gateway"]
    W --> API["Robot Shop API routes"]
    W -->|"gateway_http JSON on stdout"| CI["Container Insights"]
    CI --> LAW["Log Analytics: ContainerLogV2"]
    LAW -->|"KQL"| R["Grafana: service reliability"]
    API --> P["AKS workload metrics"]
    P --> AMW["Managed Prometheus / AMW"]
    AMW --> H["Grafana: workload health"]
    U --> K["k6 result artifacts"]
    classDef rel fill:#dbeafe,stroke:#2563eb,color:#1e3a8a
    classDef work fill:#dcfce7,stroke:#15803d,color:#14532d
    class W,CI,LAW,R rel
    class P,AMW,H work
~~~

| Reliability dimension | Demonstration target / scope |
|---|---|
| HTTP success SLO | At least 99.9% of eligible API requests |
| Latency SLO | At least 95% of successful API requests within 500 ms |
| HTTP error budget | Allowed failure rate: 0.1% of eligible requests |
| Gateway routes | Catalogue, user, cart, shipping, payment and ratings |
| Evaluation period | Grafana-selected time range; not a fixed production reporting window |

Eligible requests include HTTP 2xx/3xx successes and HTTP 5xx, 429 and 499 failures. Other responses are excluded under the demonstration policy. Unexercised routes show no data, not a perfect success rate. The objectives are illustrative, not customer SLAs or k6 acceptance thresholds.

The [service reliability guide](docs/service-reliability.md) explains the calculation rules, security model, experimental results and production implications.

## Performance testing

### Architecture

~~~mermaid
flowchart TD
    P["Azure DevOps performance pipeline"] --> A["Azure-hosted self-hosted Linux agent"]
    A --> K["Docker: Grafana k6"]
    K -->|HTTP requests| W["Robot Shop on AKS"]
    K --> R["Text and JSON summaries"]
    R --> F["Pipeline artifacts"]
    W --> M["Managed Prometheus / Azure Monitor"]
    M --> G["Azure Managed Grafana"]
    W --> L["NGINX logs / Container Insights / Log Analytics"]
    L --> G
~~~

k6 results are pipeline artifacts. Grafana shows Kubernetes workload metrics and gateway-observed API reliability through separate Azure Monitor data paths; k6 metrics are not streamed into Grafana.

### Choose a testing mode

**Mode A — deployment-integrated.** From the repository root in PowerShell, after configuring the prerequisites below:

~~~powershell
# Default: deploy without performance tests
.\infra\bootstrap\infra-deploy.ps1

# Choose all tests or specific profiles
.\infra\bootstrap\infra-deploy.ps1 -PerformanceTests all
.\infra\bootstrap\infra-deploy.ps1 -PerformanceTests smoke,load
.\infra\bootstrap\infra-deploy.ps1 -PerformanceTests load,stress,spike
~~~

A single profile can also be passed as `-PerformanceTests smoke`, `load`, `stress` or `spike`. The bootstrap first deploys the platform and imports both Grafana dashboards, then queues one performance pipeline run for the selected profiles and waits for its result. With no selection, no performance pipeline is queued. If testing fails, the deployed infrastructure remains available for investigation and guarded cleanup. The default, smoke/load and all-four deployment-integrated runs completed successfully during v1.4.2 validation; v1.4.3 revalidated the fresh deployment with integrated smoke; see [validation and evidence](#validation-and-evidence).

**Mode B — standalone.** Run the `ecommerce-performance-testing` pipeline in Azure DevOps against an already deployed application. Select one or more of `runSmoke`, `runLoad`, `runStress` and `runSpike`. All default to false; select at least one. An empty selection produces no valid job graph. This mode does not provision infrastructure. The AKS deployment and the self-hosted agent must still be running; cleanup removes the temporary agent.

~~~mermaid
flowchart TD
    A["Mode A: deployment bootstrap"] --> S{"Tests selected?"}
    S -->|No| N["Finish without performance pipeline"]
    S -->|Yes| Q["One performance pipeline run"]
    B["Mode B: manual pipeline run"] --> Q
    Q --> J["Selected jobs in order"]
    J --> T["Smoke → Load → Stress → Spike"]
    T --> F["Test artifacts and pipeline status"]
~~~

Only selected jobs are included. Each selected job depends on the preceding selected job; normal Azure Pipelines success conditions prevent downstream jobs from running after a failed dependency. The job template centralizes endpoint discovery, Docker execution, timeouts and artifact publishing.

### Profiles and results

| Profile | Workload | Thresholds |
|---|---|---|
| Smoke | 1 VU for 30s; basic availability | HTTP failure rate = 0; p95 < 2,000 ms; checks = 100% |
| Load | Ramp 0→10→20 VUs and back to 0 over 3m30s | HTTP failure rate < 1%; p95 < 2,000 ms; checks > 99% |
| Stress | Step from 0 through 20, 40, 60 and 80 VUs, then ramp down over 6m30s | Same thresholds as load |
| Spike | Baseline 10 VUs, rise to 80 in 5s, return to 10 and ramp down over 3m10s | Same thresholds as load |

These are test thresholds, not production SLOs. Profiles share [common.js](tests/performance/common.js), which checks the homepage, catalogue categories, catalogue products and user ID endpoint, with a one-second pause per iteration. It does not cover cart, payment or checkout. See [performance testing notes](docs/performance-testing.md) for stage timings, result interpretation and prerequisites.

Each successful selected job publishes `k6-<type>-results` with `<type>-test-results.txt` and `<type>-test-results.json`. If all four complete and publish, expect four artifacts and eight files. Failed tests may still publish available reports; artifact presence alone does not mean thresholds passed.

Test thresholds provide a repeatable baseline; they do not establish production capacity. See [validation and evidence](#validation-and-evidence) for verification status.

## Architecture and workflow

### Overall platform architecture

~~~mermaid
flowchart TD
    Repo["GitHub repository: application, Bicep, Helm, Ansible, k6, dashboards"]
    subgraph Local["Local orchestration"]
        Bootstrap["PowerShell bootstrap / guarded cleanup"]
    end
    subgraph DevOps["Azure DevOps"]
        Master["Master pipeline: Infrastructure → Docker CI → Helm CD"]
        Perf["Performance pipeline: selected k6 jobs"]
        Artifacts["Test-specific text / JSON artifacts"]
    end
    subgraph Azure["Azure subscription"]
        Vault["Key Vault: agent-registration PAT"]
        subgraph Agent["Temporary Azure Linux VM"]
            Runner["Self-hosted pipeline agent"]
            Toolchain["Ansible bootstrap / pipeline toolchain"]
            K6["Docker container: Grafana k6"]
            Runner --> Toolchain
            Runner --> K6
        end
        ACR["Azure Container Registry"]
        AKS["AKS: Helm-deployed Robot Shop"]
        Prom["AKS Managed Prometheus"]
        AMA["Azure Monitor Agent: Container Insights"]
        AMW["Azure Monitor Workspace"]
        LAW["Log Analytics workspace"]
        Alert["Restart alert and action group"]
        Grafana["Azure Managed Grafana"]
        AKS --> Prom --> AMW --> Grafana
        AKS --> AMA --> LAW --> Alert
        LAW -->|KQL / gateway reliability| Grafana
        Grafana --> Reliability["8-panel reliability dashboard"]
        Grafana --> Workloads["4-panel workload dashboard"]
        AKS -->|Kubelet identity: image pull| ACR
        K6 -->|HTTP via public LoadBalancer| AKS
        Runner -->|Managed identity: reads PAT| Vault
        Toolchain -->|Docker CI: pushes images| ACR
        Toolchain -->|Helm CD: deploys application| AKS
        Toolchain -->|Bicep / Azure CLI: provisions resources| AKS
    end
    Repo -->|Version-controlled source| Master
    Repo -->|Test and pipeline definitions| Perf
    Bootstrap -->|Bicep: provisions agent VM| Runner
    Bootstrap -->|Queues| Master
    Bootstrap -->|Optional after deployment| Perf
    Bootstrap -->|Dashboard import: local Entra identity| Grafana
    Master -->|Schedules jobs| Runner
    Perf -->|Schedules jobs| Runner
    K6 -->|Result summaries| Artifacts
~~~

Bicep provisions the application resource group’s ACR, AKS and monitoring resources through the master pipeline. Pipeline tasks authenticate to Azure using the configured workload identity federation connections. The temporary VM uses its own managed identity for Key Vault; AKS uses its kubelet managed identity for image pulls, and Grafana uses its managed identity for metrics and Log Analytics read access. The performance pipeline can also be queued independently in Azure DevOps (Mode B). These identities and the separate monitoring paths are described below.

### Deployment workflow

The PowerShell bootstrap validates the checkout, provisions the temporary Linux agent and queues the master pipeline. Infrastructure provisions AKS, ACR and monitoring; Docker CI publishes ten images with the shared Build ID; Helm CD deploys Robot Shop and checks the rollout. Afterward, the local bootstrap discovers endpoints and imports both Grafana dashboards using the signed-in Azure CLI identity.

~~~mermaid
flowchart TD
    B["PowerShell bootstrap"] --> M["Master pipeline"]
    M --> I["Infrastructure"]
    I --> C["Docker CI"]
    C --> H["Helm CD"]
    H --> D["Import and verify both Grafana dashboards"]
    D --> S{"Tests selected?"}
    S -->|Yes| P["Performance pipeline"]
    S -->|No| F["Finish"]
~~~

### Metrics and logging paths

| Signal | Collection and destination | Consumer |
|---|---|---|
| Kubernetes workload metrics | Managed Prometheus → Azure Monitor Workspace | Grafana workload dashboard (PromQL) |
| Container logs and Kubernetes inventory | Container Insights → Log Analytics | KQL investigations and existing restart alert |
| Structured NGINX HTTP events | Container Insights → Log Analytics `ContainerLogV2` | Grafana reliability dashboard (KQL) |
| Client performance checks | k6 on Linux agent → Azure DevOps artifacts | Test acceptance and regression investigation |

See [observability notes](docs/observability-notes.md) for the two Grafana data sources and [service reliability](docs/service-reliability.md) for SLI semantics. k6 results remain separate pipeline artifacts.

## Identity and access decisions

| Identity | Purpose and access |
|---|---|
| Human Entra identity | Signs in locally to Azure and Azure DevOps. Dashboard import uses the signed-in identity, which needs membership in `sg-ecommerce-grafana-admins`. |
| Infrastructure, Docker CI, and Helm CD WIF connection | `sc-az-ecommerce-wif` authenticates pipeline jobs without a client secret in YAML. Its scoped grants support Bicep deployment, ACR publishing, and AKS access. |
| AKS RBAC bootstrap WIF connection | `sc-az-ecommerce-aks-bootstrap-wif` authenticates the step that creates the namespace-scoped Kubernetes Role and RoleBinding. |
| Temporary Linux VM system-assigned identity | Uses `Key Vault Secrets User` scoped to the `azdo-agent-registration-pat` secret. The VM and its role assignment are temporary. |
| AKS control-plane identity | Performs Azure-side cluster operations such as managing supporting resources. |
| AKS kubelet managed identity | Pulls the application images from ACR using `AcrPull`. |
| Grafana system-assigned identity | Reads project AMW metrics through `Monitoring Data Reader` and project Log Analytics through `Log Analytics Reader`. |
| Persistent Grafana administrator Entra group | `sg-ecommerce-grafana-admins` receives Grafana Admin at the Grafana resource scope. |
| Helm CD service principal | Uses a namespace-scoped Kubernetes RoleBinding to manage Robot Shop resources. ReplicaSet permissions are read-only (`get`, `list`, `watch`). |

Azure RBAC governs Azure resources; Kubernetes RBAC governs Kubernetes API operations. Service-connection grants, persistent Entra groups, and prerequisite role-assignment delegation are configured outside the Bicep deployment. Bicep creates project role assignments but does not create the persistent groups or prerequisite delegation. Robot Shop pods do not use Azure Workload Identity in this release.

**Delegated authorization:** the existing conditional Role Based Access Control Administrator grant for the deployment identity must permit `Log Analytics Reader` role assignments for service principals, in both write and delete conditions. Preserve the existing role allowlist and principal restrictions rather than granting unrestricted role administration. This administrative prerequisite is persistent and configured outside the deployment. See [secure dashboard integration](docs/service-reliability.md#2-secure-and-repeatable-dashboard-integration).

## Deployment prerequisites

The bootstrap automates deployment after Azure and Azure DevOps prerequisites are configured. Performance testing additionally requires the registered performance pipeline, its authorized WIF connection, and an online agent with Docker and access to the application.

- An Azure subscription with permissions to provision the project resources and create the required scoped role assignments.
- The resource groups `e-commerce-app`, `ecommerce-bootstrap-rg`, and `ecommerce-security-rg`.
- Azure RBAC-enabled Key Vault in `ecommerce-security-rg` with the agent-registration PAT stored as `azdo-agent-registration-pat`. The PAT is not committed to the repository.
- Azure DevOps organization/project, agent pool `ecommerce-linux-pool`, master pipeline `ecommerce-master-deployment`, and WIF service connections `sc-az-ecommerce-wif` and `sc-az-ecommerce-aks-bootstrap-wif`.
- Persistent AKS administrator and Grafana administrator Entra groups. The Grafana group is `sg-ecommerce-grafana-admins`; the signed-in user needs membership before dashboard import.
- Scoped role grants for the service connections, including conditional role-assignment delegation required by Bicep (including the Log Analytics Reader role for Grafana, as described above). The Helm RoleBinding subject must match the service principal used by the Helm connection.
- Register the `ecommerce-performance-testing` pipeline against [pipelines/performance-k6.yml](pipelines/performance-k6.yml) in the same Azure DevOps project. The Linux agent needs Docker, Azure CLI, PowerShell, `kubectl` and `kubelogin`, plus outbound access to pull `grafana/k6:2.4.0`. The `sc-az-ecommerce-wif` connection must be authorized for the pipeline and able to discover the AKS service.
- These master-pipeline variables:

| Variable | Type | Purpose |
|---|---|---|
| `aksAdminGroupObjectId` | Regular | Object ID of the AKS administrator group. |
| `monitoringAlertEmail` | Secret | Recipient for the Container Insights restart alert. |
| `deployMetricsWorkspace` | Regular | Set to `true` for the documented deployment; the local bootstrap expects Grafana after the master pipeline. |
| `grafanaAdminGroupObjectId` | Regular | Object ID of `sg-ecommerce-grafana-admins`. |

- A local workstation with Git, PowerShell, Azure CLI and Bicep, the Azure DevOps CLI extension, `kubectl`, and `kubelogin`. The bootstrap expects the SSH public key at `$HOME/.ssh/ecommerce-agent.pub`.
- Authenticated Azure CLI and Azure DevOps CLI sessions for the configured organization. If PAT login is used for Azure DevOps CLI, enter the PAT interactively rather than placing it in a command.

The temporary VM retrieves the agent-registration PAT from Key Vault at runtime. Never put the PAT in a command, YAML file, or repository. The deployment script selects the first Key Vault in `ecommerce-security-rg`, while cleanup expects the configured project vault name; the current setup assumes one intended vault there.

### Adapting the deployment to another environment

The repository currently uses project-specific configuration rather than a single portable configuration file. Before deploying into a different subscription or Azure DevOps organization, review the following together:

| Configuration | Where to review and adapt |
|---|---|
| Azure DevOps organization, project, repository URL, pipeline and agent-pool names | [Bootstrap](infra/bootstrap/infra-deploy.ps1), [cleanup](infra/bootstrap/infra-cleanup.ps1), master and performance pipeline definitions, and agent bootstrap configuration. |
| Subscription, region, resource groups and Azure resource names | Bootstrap, cleanup, Bicep parameters and pipeline variables. Choose a globally unique ACR name and keep its login server and image references aligned. |
| Key Vault name, secret name, SSH key and agent registration | Bootstrap and agent configuration; align the guarded cleanup inventory with the new environment. |
| Service connections, Entra group object IDs, and role grants | Azure DevOps pipeline variables and authorization, Azure RBAC, and [Kubernetes RBAC](AKS/rbac/). Set the principal object ID in [helm-deployer-rolebinding.yaml](AKS/rbac/helm-deployer-rolebinding.yaml) to the target environment's Helm service principal, matching the identity used by the Helm connection. Configure the other grants for the target tenant and project. |
| Workspace names and dashboard data-source UIDs | Bicep monitoring modules, pipeline settings, [workload JSON](docs/grafana/ecommerce-aks-workload-dashboard.json) and [reliability JSON](docs/grafana/ecommerce-aks-reliability-dashboard.json). Keep data-source references consistent; the bootstrap resolves the reliability dashboard’s Log Analytics resource ID at runtime. |

Review the cleanup preview against the target subscription before execution. Eligible prerequisite provisioning is a future automation enhancement; privileged role grants, group membership and secret entry remain under explicit administrative control.

## Run the platform

Use a clean `main` checkout after the release has been merged. Sign in to Azure and configure Azure DevOps CLI authentication for the project before starting the bootstrap.

Full infrastructure deployment expects a fresh environment. The pipeline deliberately stops if AKS Managed Prometheus is already enabled, so an existing monitoring configuration is not silently reused. For repeat tests against a running deployment, use the standalone [performance testing pipeline](pipelines/performance-k6.yml) (Mode B); the application and self-hosted agent must remain available.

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

The script provisions the temporary agent, waits for it to come online, queues the master pipeline for the checked-out commit, and monitors its completion. Afterward, it prints the application and Grafana endpoints, imports and verifies both dashboards, and reports elapsed time on success. A standalone Helm CD run requires an explicit image tag; the master pipeline supplies the common Build ID.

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

| Dashboard | Definition | Panels |
|---|---|---:|
| Kubernetes workload monitoring | [Workload JSON](docs/grafana/ecommerce-aks-workload-dashboard.json) | 4 |
| Service reliability | [Reliability JSON](docs/grafana/ecommerce-aks-reliability-dashboard.json) | 8 |

The two dashboards use Managed Prometheus and Azure Monitor respectively. Both are imported and verified by stable UID and panel count; live queries must be checked separately.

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

## Validation and evidence

### v1.4.3 validation

| Scenario | Observed outcome |
|---|---|
| Fresh deployment + integrated smoke (Mode A) | Infrastructure and application deployed; both dashboards populated; smoke passed |
| Standalone smoke and load (Mode B) | Selected profiles passed; API reliability measured independently |
| Controlled Catalogue failure | Five HTTP 502 responses after endpoint removal |
| Restoration | Rollout completed; four initial failed HTTP probes followed by a successful probe; five later consecutive HTTP 200 responses |
| Failure-window SLO calculation | 15 eligible requests, 9 failures, 40% success, 60,000% HTTP error budget consumed |

The controlled failure was a manual experiment on the disposable environment, not an automated pipeline stage.

### Healthy operation

![Integrated smoke reliability dashboard: 93 eligible requests, 100 percent success, 8 ms P95](docs/images/v143-reliability-integrated-smoke.png)

*Figure 1 — Fresh deployment with integrated smoke: both demonstration SLOs met in the selected window.*

![Four-panel AKS workload dashboard after fresh deployment: readiness, CPU, memory and restarts](docs/images/v143-workloads-fresh-deployment.png)

*Figure 2 — Infrastructure perspective: 12 ready pods, CPU and memory settling after startup, and no observed container restart increases. This complements Figure 1, which measures observed gateway API responses.*

In a separate standalone load run, k6 recorded 10,548 requests and a 9.07 ms client P95; one gateway dashboard snapshot recorded 7,914 eligible API requests, zero failures and 7 ms successful-request P95. See [load evidence and interpretation](docs/service-reliability.md#4-experiment-evidence-healthy-operation), including the additional snapshot showing 7,911 eligible requests.

### Controlled failure and recovery

![Catalogue failure window: 40 percent API success, 9 failures and 60000 percent budget consumed](docs/images/v143-reliability-controlled-failure.png)

*Figure 3 — Availability breached while successful-request latency still met its objective.*

| Measurement | Healthy smoke window | Controlled failure window | Subsequent recovery |
|---|---|---|---|
| HTTP success | 🟢 100% (93/93) | 🔴 40% (6/15) | 🟢 5/5 HTTP 200 probes |
| Successful-request latency compliance | 🟢 100% | 🟢 100% | ⚪ Not measured separately |
| HTTP error budget consumed | 🟢 0% | 🔴 60,000% | ⚪ Not recalculated |
| Kubernetes readiness | 🟢 12 ready pods | ⚪ Short outage not isolated in workload chart | 🟢 12 ready pods |

**Worked example — read the failure dashboard from the request counts:**

| Calculation | Result |
|---|---:|
| Successful requests: 6 / 15 × 100 | 🔴 40% HTTP success (target: 99.9%) |
| Failed requests: 9 / 15 × 100 | 🔴 60% failure rate (allowed: 0.1%) |
| Error budget consumed: 60% / 0.1% × 100 | 🔴 60,000% |
| Error budget remaining: 100% − 60,000% | 🔴 −59,900% |
| Successful requests within 500 ms | 🟢 100%; successful-request P95: 17 ms |

In plain language, only six of the 15 recorded API requests succeeded, but the successful responses were fast. The failure rate was 600 times the allowed fraction in this small, intentionally degraded window. The negative remaining budget represents overspend, not negative availability or a production SLA measurement.

![Four-panel AKS workload dashboard after Catalogue restoration: 12 ready pods, distinct Catalogue pod names and no observed restart increases](docs/images/v143-workloads-after-catalogue-recovery.png)

*Figure 4 — Infrastructure perspective after recovery: 12 ready pods and no observed container restart increases. Distinct Catalogue pod names indicate replacement; the brief outage is not isolated by the workload chart. Later HTTP probes confirmed recovery, while Figure 3 retained the historical failures.*

See the [full experiment, request-count diagram and recovery procedure](docs/service-reliability.md#5-controlled-failure-and-recovery-experiment).

### v1.4.2 performance baseline (historical)

The previous release verified Mode A with no tests, smoke/load, and all four profiles, and Mode B with all four jobs and their result artifacts. These are historical results, not a claim that every profile was re-run on v1.4.3.

| Profile | Peak VUs | Client P95 | HTTP failures |
|---|---:|---:|---:|
| Smoke | 1 | 3.35 ms | 0% |
| Load | 20 | 4.26 ms | 0% |
| Stress | 80 | 5.05 ms | 0% |
| Spike | 80 | 20.05 ms | 0% |

Retained v1.4.2 evidence: [deployment without tests](docs/images/v142-deploy-no-tests.png) · [deployment with smoke/load](docs/images/v142-deploy-smoke-load.png) · [four completed jobs](docs/images/v142-k6-pipeline-jobs.png) · [four result artifacts](docs/images/v142-k6-artifacts.png). No screenshot was retained for the successful Mode A all-four run.

### Workload metrics during testing

[Historical v1.4.2 workload chart](docs/images/v142-grafana-workloads.png) and [v1.4.3 load workload view](docs/images/v143-workloads-standalone-load.png) complement client-side test results. For detailed measured results and interpretation, see [performance testing](docs/performance-testing.md#observed-results). These tests are limited HTTP journeys, not production capacity measurements.

## Engineering decisions and lessons

| Engineering lesson | Observed example and operational significance |
|---|---|
| **Deployment replica state ≠ service endpoint availability** | Zero intended replicas initially still returned HTTP 200; waiting for endpoint removal yielded 502. Verify routing convergence, not just deployment state. |
| **Kubernetes readiness ≠ end-to-end application availability** | Rollout succeeded, but the next probes returned 502, 502, 502, 500, then 200. Verify the application through its external API before declaring recovery. |
| **Workload health ≠ historical service reliability** | All 12 pods were later ready, but the selected failure window still showed 40% HTTP success. Correlate both dashboards. |
| **Performance ≠ availability** | Successful requests remained 100% latency-compliant even as availability breached. Fast successes cannot compensate for failures. |
| **Recovery ≠ reset of error budget** | Five later successful probes did not erase nine historical failures. Evaluate reliability over an explicit time window. |
| **Test acceptance ≠ operational SLO compliance** | k6 thresholds and service SLOs use different criteria and measurement points. A passing performance test is not proof of sustained reliability. |
| **No data ≠ success** | Unexercised routes showed no data. Monitor coverage instead of reporting them as healthy. |
| **Least-privilege automation requires aligned delegation** | The new Log Analytics role was initially rejected by ABAC. Align IaC with scoped authorization instead of retrying authorization errors. |

See [engineering lessons and production relevance](docs/service-reliability.md#6-engineering-lessons-and-production-relevance) for the detailed evidence-to-production mapping.

Separating performance testing from provisioning allows repeat runs against an existing deployment. The optional deployment integration queues one parameterized run, while sequential jobs retain distinct results and stop subsequent jobs after a failed dependency. The shared job template keeps endpoint discovery, container execution and artifact publication consistent.

**Reuse and consolidation.** The existing Azure Linux agent runs the versioned k6 container without a local k6 installation or a permanent testing service. Azure Container Insights supplies centralized Kubernetes logging, so the redundant Fluentd examples were retired. k6 replaces Locust as the supported performance-testing path for this Azure platform; upstream Locust files in `load-gen/` and `docker-compose-load.yaml` remain as legacy examples outside the verified workflow.

**Operational correlation.** Compare k6 latency, failures and checks with the Grafana workload window to investigate behavior; stable pod metrics alone do not establish application capacity.

**Resilient infrastructure provisioning.** Successful ARM provisioning and operational readiness of a dependent service are distinct. During release validation, a scheduled query alert failed to discover the newly provisioned Log Analytics workspace, although the Bicep dependency was correct. Repeating the deployment operation after the workspace became accessible succeeded without changing the Bicep configuration. This motivated a narrowly scoped, bounded retry policy in [the infrastructure pipeline](pipelines/templates/infrastructure-steps.yml): retry the incremental Bicep deployment only when the identified monitoring-workspace error occurs, with waits of 30, 60 and 90 seconds and a maximum of four attempts. Unrelated or persistent failures remain fatal; alert verification and subsequent configuration are not bypassed. Successful manual retries support the transient-availability hypothesis; the exact Azure-side cause remains unconfirmed. The automatic recovery branch has not been separately demonstrated in the retained evidence.

## Security and limitations

- Robot Shop is an upstream demonstration application, not a production-ready commerce system.
- The storefront uses a public HTTP LoadBalancer on port 8080. TLS, ingress, and a custom domain are not configured.
- The pipeline avoids a client secret for Azure authentication through WIF, but Azure DevOps setup, PAT storage, Entra group membership, and scoped role grants remain manual prerequisites.
- Application pods do not use Azure Workload Identity, and application secrets are not integrated with Key Vault.
- Dashboard import is a local post-pipeline step and requires the signed-in Azure CLI user to have Grafana Admin access.
- Reliability is based on recorded NGINX gateway responses, not comprehensive distributed tracing, full checkout, internal service health or client requests that never reach the gateway.
- The selected-window SLOs are demonstration targets. No production SLA, fixed reporting window, automated burn-rate alert, latency-only failure experiment or automated remediation has been validated.
- Review Azure costs while resources are running and use the preview-first cleanup before deleting them.

## Next steps

Potential next steps include:

1. Extend API journey coverage, performance regression analysis, fixed SLO evaluation windows and burn-rate alerting; evaluate direct k6 metric integration separately.
2. Moving orchestration from the local Windows workstation to Microsoft-hosted agents or an Azure Linux host; an on-demand agent VM lifecycle, potentially orchestrated with Azure Functions, is a longer-term direction.
3. Extending AKS observability and alerting based on operational needs.
4. Evaluating Key Vault integration for application secrets where the sample application supports it.
5. Exploring AI-assisted Kubernetes troubleshooting using verified logs and metrics, with controlled and auditable actions.
6. Evaluate GitOps reconciliation, ephemeral agents and Zero Trust access (including Teleport) as separate future milestones.
7. Make prerequisite provisioning idempotent where practical: reconcile resource groups, configuration and pipeline setup with existing state. Keep approval of privileged role grants, Entra group membership and secret/PAT entry under explicit administrative control.

## Repository guide

- `infra/main.bicep` and `infra/modules/` — AKS, ACR, Log Analytics, alerts, Azure Monitor Workspace, and Azure Managed Grafana.
- `infra/bootstrap/` — temporary agent infrastructure, deployment orchestration, and guarded cleanup.
- `ansible/` — Linux agent setup and toolchain configuration.
- [Performance pipeline](pipelines/performance-k6.yml), [job template](pipelines/templates/k6-test-job.yml) and [profiles](tests/performance/) — optional k6 testing.
- `azure-pipelines-master.yml` and `pipelines/` — Infrastructure → Docker CI → Helm CD orchestration.
- `AKS/rbac/` and `AKS/helm/` — Kubernetes permissions and the Robot Shop Helm chart.
- `docs/grafana/` — source-controlled workload and service reliability dashboard definitions.

The upstream [Robot Shop](https://github.com/instana/robot-shop) application is distributed under the included [LICENSE](LICENSE).

## Related documentation

- [Performance testing notes](docs/performance-testing.md) — profiles, thresholds and measured results.
- [Observability notes](docs/observability-notes.md) — monitoring architecture, data sources, implementation decisions, validation and operating notes.
- [Service reliability guide](docs/service-reliability.md) — SLI/SLO definitions, failure and recovery experiment, security and engineering lessons.
- [Business value](docs/business-value.md) — release-by-release capability-to-value traceability, business relevance and prospective outcome measures.

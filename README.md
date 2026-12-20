# Azure Cloud-Native E-Commerce Platform

This repository extends the open-source [Instana Robot Shop](https://github.com/instana/robot-shop) microservices demo with Azure infrastructure, CI/CD, identity controls, observability, and cleanup automation. Robot Shop provides the sample workload; the implementation focuses on the platform that provisions, builds, deploys, observes, and removes it. The project is intended for learning and demonstration, not production commerce.

Robot Shop includes ten application images and supporting Redis and RabbitMQ services. The platform work covers the Azure resources and delivery workflow needed to run this distributed sample on AKS.

**Current implementation: v1.4.2 — containerized k6 performance testing integrated with Azure DevOps.**

## Contents

- [Project evolution](#project-evolution)
- [v1.4.2 capabilities](#v142-capabilities)
- [Performance testing](#performance-testing)
- [Architecture and workflow](#architecture-and-workflow)
- [Identity and access decisions](#identity-and-access-decisions)
- [Deployment prerequisites](#deployment-prerequisites)
- [Run the platform](#run-the-platform)
- [Application and Grafana access](#application-and-grafana-access)
- [Clean up temporary resources](#clean-up-temporary-resources)
- [Validation and evidence](#validation-and-evidence)
- [Engineering decisions and lessons](#engineering-decisions-and-lessons)
- [Security and limitations](#security-and-limitations)
- [Next steps](#next-steps)
- [Repository guide](#repository-guide)

## Project evolution

Each release builds on the previous platform milestone. The release history gives the context; this README focuses on the v1.4.2 implementation.

| Release | Main platform milestone |
|---|---|
| [v1.0.0](https://github.com/sharadshukla/E-Commerce/releases/tag/v1.0.0) | Established the Azure baseline with Bicep-provisioned ACR and AKS, Azure DevOps infrastructure deployment, Helm, and a public LoadBalancer. Image publishing, image-pull permissions, and application deployment were manual. |
| [v1.1.0](https://github.com/sharadshukla/E-Commerce/releases/tag/v1.1.0) | Automated building and publishing of the ten Robot Shop application images to ACR using Azure DevOps and workload identity federation. |
| [v1.2.0](https://github.com/sharadshukla/E-Commerce/releases/tag/v1.2.0) | Added Helm CD with workload identity federation and namespace-scoped Kubernetes RBAC. AKS nodes pull images through the kubelet managed identity. |
| [v1.3.0](https://github.com/sharadshukla/E-Commerce/releases/tag/v1.3.0) | Added PowerShell lifecycle orchestration, a temporary Linux self-hosted agent, the Infrastructure → Docker CI → Helm CD master pipeline, and guarded cleanup. |
| [v1.4.0](https://github.com/sharadshukla/E-Commerce/releases/tag/v1.4.0) | Added managed-identity Container Insights, Log Analytics, KQL investigations, restart alerting, and monitoring-resource cleanup. |
| [v1.4.1](https://github.com/sharadshukla/E-Commerce/releases/tag/v1.4.1) | Added Azure Monitor Workspace, AKS Managed Prometheus, Azure Managed Grafana, and a four-panel workload dashboard. |
| **v1.4.2** | Adds containerized k6 smoke, load, stress and spike testing with optional deployment integration and a standalone Azure DevOps pipeline. |

## v1.4.2 capabilities

The performance pipeline extends the existing delivery and observability platform. k6 runs in Docker on the Azure-hosted Linux pipeline agent against the deployed Robot Shop endpoint. No local k6 installation, Azure Load Testing service or Grafana Cloud k6 subscription is required.

Version-controlled JavaScript profiles define virtual users, checks and thresholds. A reusable job template discovers the application endpoint, runs the selected profile and publishes test-specific text and JSON summaries. The tests exercise a limited HTTP journey, not a complete checkout or browser session.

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
~~~

k6 results are pipeline artifacts. Grafana shows Kubernetes workload metrics through the separate Azure Monitor path; k6 metrics are not streamed into Grafana.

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

A single profile can also be passed as `-PerformanceTests smoke`, `load`, `stress` or `spike`. The bootstrap first deploys the platform and imports the Grafana dashboard, then queues one performance pipeline run for the selected profiles and waits for its result. With no selection, no performance pipeline is queued. If testing fails, the deployed infrastructure remains available for investigation and guarded cleanup. The default, smoke/load and all-four deployment-integrated runs completed successfully during release validation; see [validation and evidence](#validation-and-evidence).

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
    Repo["GitHub repository: application, Bicep, Helm, Ansible, k6"]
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

Bicep provisions the application resource group’s ACR, AKS and monitoring resources through the master pipeline. Pipeline tasks authenticate to Azure using the configured workload identity federation connections. The temporary VM uses its own managed identity for Key Vault; AKS uses its kubelet managed identity for image pulls, and Grafana uses its managed identity for metrics access. The performance pipeline can also be queued independently in Azure DevOps (Mode B). These identities and the separate monitoring paths are described below.

### Deployment workflow

The PowerShell bootstrap validates the checkout, provisions the temporary Linux agent and queues the master pipeline. Infrastructure provisions AKS, ACR and monitoring; Docker CI publishes ten images with the shared Build ID; Helm CD deploys Robot Shop and checks the rollout. Afterward, the local bootstrap discovers endpoints and imports the Grafana dashboard using the signed-in Azure CLI identity.

~~~mermaid
flowchart TD
    B["PowerShell bootstrap"] --> M["Master pipeline"]
    M --> I["Infrastructure"]
    I --> C["Docker CI"]
    C --> H["Helm CD"]
    H --> D["Local dashboard import"]
    D --> S{"Tests selected?"}
    S -->|Yes| P["Performance pipeline"]
    S -->|No| F["Finish"]
~~~

### Metrics and logging paths

~~~mermaid
flowchart TD
    W["Robot Shop on AKS"] --> M["Managed Prometheus"]
    M --> A["Azure Monitor Workspace"]
    A --> G["Azure Managed Grafana"]
    W --> D["Azure Monitor Agent"]
    D --> L["Log Analytics"]
    L --> K["KQL and restart alert"]
~~~

Managed Prometheus supplies the metrics queried by Grafana; Container Insights sends logs and Kubernetes inventory to Log Analytics. See [observability notes](docs/observability-notes.md) for the implementation and dashboard-import decisions. k6 results remain separate pipeline artifacts.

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

Azure RBAC governs Azure resources; Kubernetes RBAC governs Kubernetes API operations. Service-connection grants, persistent Entra groups, and prerequisite role-assignment delegation are configured outside the Bicep deployment. Bicep creates project role assignments but does not create the persistent groups or prerequisite delegation. Robot Shop pods do not use Azure Workload Identity in this release.

## Deployment prerequisites

The bootstrap automates deployment after Azure and Azure DevOps prerequisites are configured. Performance testing additionally requires the registered performance pipeline, its authorized WIF connection, and an online agent with Docker and access to the application.

- An Azure subscription with permissions to provision the project resources and create the required scoped role assignments.
- The resource groups `e-commerce-app`, `ecommerce-bootstrap-rg`, and `ecommerce-security-rg`.
- Azure RBAC-enabled Key Vault in `ecommerce-security-rg` with the agent-registration PAT stored as `azdo-agent-registration-pat`. The PAT is not committed to the repository.
- Azure DevOps organization/project, agent pool `ecommerce-linux-pool`, master pipeline `ecommerce-master-deployment`, and WIF service connections `sc-az-ecommerce-wif` and `sc-az-ecommerce-aks-bootstrap-wif`.
- Persistent AKS administrator and Grafana administrator Entra groups. The Grafana group is `sg-ecommerce-grafana-admins`; the signed-in user needs membership before dashboard import.
- Scoped role grants for the service connections, including conditional role-assignment delegation required by Bicep. The Helm RoleBinding subject must match the service principal used by the Helm connection.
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
| Service connections, Entra group object IDs, and role grants | Azure DevOps pipeline variables and authorization, Azure RBAC, and [Kubernetes RBAC](AKS/rbac/). Configure these for the target tenant and project; do not reuse personal credentials or IDs. |
| Workspace names and dashboard data-source UID | Bicep monitoring modules, pipeline settings and the [dashboard definition](docs/grafana/ecommerce-aks-workload-dashboard.json). Keep the configured data source and dashboard references consistent. |

Review the cleanup preview against the target subscription before execution. Eligible prerequisite provisioning is a future automation enhancement; privileged role grants, group membership and secret entry remain under explicit administrative control.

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

## Validation and evidence

The deployment-integrated workflow completed successfully without performance tests, with smoke and load selected, and with all four tests selected. The standalone performance pipeline also completed all four jobs and published four result artifacts. Representative screenshots are included below; a separate screenshot was not retained for the deployment-integrated all-four run.

| Validation scenario | Outcome | Evidence |
|---|---|---|
| Mode A — default, no tests | Passed; no performance pipeline queued | Figure 1 |
| Mode A — smoke and load | Passed; two selected tests | Figure 2 |
| Mode A — all four tests | Passed; all selected profiles completed | Confirmed during release validation; no screenshot retained |
| Mode B — all four tests | Passed; four jobs and four text/JSON artifact pairs | Figures 3 and 4 |

### Measured performance baseline

The four saved k6 reports show that all configured thresholds passed, with zero HTTP request failures and 100% successful checks.

| Profile | Peak VUs | p95 latency | HTTP failure rate | Result |
|---|---:|---:|---:|---|
| Smoke | 1 | 3.35 ms | 0% | Passed |
| Load | 20 | 4.26 ms | 0% | Passed |
| Stress | 80 | 5.05 ms | 0% | Passed |
| Spike | 80 | 20.05 ms | 0% | Passed |

These measurements describe the tested HTTP journey in this environment, not production capacity or a formal SLO. See [performance testing notes](docs/performance-testing.md#observed-results) for throughput, check counts and interpretation.

### Deployment without performance tests

The bootstrap completed infrastructure and application deployment and verified the four-panel Grafana import. With the default selection, no performance pipeline was queued and all profiles were marked not requested.

**Figure 1 — Deployment with no performance tests.** Endpoint addresses are redacted; the workflow summary shows the default behavior.

![Deployment summary without performance tests](docs/images/v142-deploy-no-tests.png)

### Deployment with selected tests

Selecting smoke and load queued a performance pipeline and returned two passed profiles. Stress and spike were not requested in this deployment. The elapsed time includes deployment and the selected tests.

**Figure 2 — Smoke and load selected during deployment.** The run URL is redacted; the summary shows 2/2 selected tests passed.

![Deployment summary with smoke and load passed](docs/images/v142-deploy-smoke-load.png)

### Four-profile pipeline and reports

The performance pipeline can also run against an existing deployment. The four-job view shows smoke, load, stress and spike completed; the artifacts view shows the corresponding text and JSON reports. Each report summarizes the test, while the job status reflects the configured thresholds.

**Figure 3 — Four completed k6 jobs in Azure DevOps.**

![Four completed performance jobs](docs/images/v142-k6-pipeline-jobs.png)

**Figure 4 — Published results for all four profiles.** Each artifact contains a text and JSON summary.

![Four k6 artifacts with text and JSON reports](docs/images/v142-k6-artifacts.png)

### Workload metrics during testing

Grafana provides a complementary view of Kubernetes workload behavior. Compare pod readiness, CPU, memory and restarts with the k6 test window; these metrics do not replace HTTP checks or directly ingest k6 results.

**Figure 5 — AKS workload dashboard.** The view shows 12 ready pods, CPU and memory series by pod, and the 15-minute restart panel. CPU activity varies over the displayed window; the graph alone does not establish the cause.

![Grafana workload panels during the performance testing period](docs/images/v142-grafana-workloads.png)

See [performance testing notes](docs/performance-testing.md#observed-results) for measured request counts, latency, checks and threshold interpretation. The screenshots are representative of the standalone and deployment-integrated workflows; the recorded successful all-four Mode A validation is not depicted separately.

## Engineering decisions and lessons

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
- Review Azure costs while resources are running and use the preview-first cleanup before deleting them.

## Next steps

Potential next steps include:

1. Add performance regression analysis, broader API coverage and explicit SLIs, SLOs and error budgets; evaluate direct k6 metric integration separately.
2. Moving orchestration from the local Windows workstation to Microsoft-hosted agents or an Azure Linux host; an on-demand agent VM lifecycle, potentially orchestrated with Azure Functions, is a longer-term direction.
3. Extending AKS observability and alerting based on operational needs.
4. Evaluating Key Vault integration for application secrets where the sample application supports it.
5. Exploring AI-assisted Kubernetes troubleshooting using verified logs and metrics, with controlled and auditable actions.
6. Make prerequisite provisioning idempotent where practical: reconcile resource groups, configuration and pipeline setup with existing state. Keep approval of privileged role grants, Entra group membership and secret/PAT entry under explicit administrative control.

## Repository guide

- `infra/main.bicep` and `infra/modules/` — AKS, ACR, Log Analytics, alerts, Azure Monitor Workspace, and Azure Managed Grafana.
- `infra/bootstrap/` — temporary agent infrastructure, deployment orchestration, and guarded cleanup.
- `ansible/` — Linux agent setup and toolchain configuration.
- [Performance testing notes](docs/performance-testing.md) — profiles, thresholds and measured results.
- [Performance pipeline](pipelines/performance-k6.yml), [job template](pipelines/templates/k6-test-job.yml) and [profiles](tests/performance/) — optional k6 testing.
- `azure-pipelines-master.yml` and `pipelines/` — Infrastructure → Docker CI → Helm CD orchestration.
- `AKS/rbac/` and `AKS/helm/` — Kubernetes permissions and the Robot Shop Helm chart.
- `docs/grafana/ecommerce-aks-workload-dashboard.json` — source-controlled dashboard definition.
- [`docs/observability-notes.md`](docs/observability-notes.md) — v1.4.1 metrics architecture, implementation decisions, validation, and operating notes.

The upstream [Robot Shop](https://github.com/instana/robot-shop) application is distributed under the included [LICENSE](LICENSE).

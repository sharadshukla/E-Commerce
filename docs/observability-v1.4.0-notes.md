# E-Commerce v1.4.0 — Observability implementation notes

> **Milestone 1 / v1.4.0:** AKS Container Insights, Log Analytics, KQL, restart alerting, and resource lifecycle. Fresh automated deployment and targeted cleanup were verified on **27 November 2026**. The Bicep-created alert was validated for provisioning/configuration, while the controlled restart/email trigger test was performed with the earlier portal-created rule. Managed Prometheus and Grafana are reserved for v1.4.1.

## Contents

- [Scope](#scope)
- [Deployment prerequisites](#deployment-prerequisites)
- [Runtime observability architecture](#runtime-observability-architecture)
- [Provisioning and dependencies](#provisioning-and-dependencies)
- [Alerting flow and behavior](#alerting-flow-and-behavior)
- [Engineering decisions](#engineering-decisions)
- [Operational KQL queries](#operational-kql-queries)
- [Verification evidence](#verification-evidence)
- [Milestone 1 acceptance and outcome](#milestone-1-acceptance-and-outcome)
- [Milestone boundaries](#milestone-boundaries)

## Scope

Milestone 1 establishes centralized AKS application logs, pod inventory, managed-identity authentication, operational KQL queries, a basic container-restart alert, and safe provisioning/cleanup of project-owned monitoring resources. The Robot Shop application runs in the `robot-shop` namespace.

## Deployment prerequisites

The `ecommerce-master-deployment` Azure DevOps pipeline requires two variables configured before running local `infra/bootstrap/infra-deploy.ps1`:

| Variable | Azure DevOps setting | Purpose |
|---|---|---|
| `aksAdminGroupObjectId` | Regular pipeline variable | Microsoft Entra group object ID used for AKS administration |
| `monitoringAlertEmail` | **Secret** pipeline variable | Email receiver for the Bicep-provisioned Azure Monitor action group |

Both variables must be available to the Infrastructure stage. The pipeline maps them into the Bicep deployment; **do not place their actual values in the repository**. The existing resource groups, Azure DevOps WIF service connections/agent pool, shared Key Vault and agent-registration secret, and local CLI authentication remain required; see the [README prerequisites](../README.md#prerequisites-and-manual-setup).

## Runtime observability architecture

```mermaid
flowchart LR
  subgraph AKS[AKS cluster]
    Pods[Robot Shop containers<br/>stdout / stderr]
    AMA[Azure Monitor Agent<br/>ama-logs]
    Pods --> AMA
  end
  DCR[Container Insights DCR<br/>streams, interval, namespace filter] -. collection rules .-> AMA
  AMA -->|Managed identity| Ingest[Azure Monitor ingestion]
  Ingest --> LAW[(Log Analytics<br/>law-ecommerce-aks)]
  LAW --> KQL[KQL investigations]
  LAW --> Alert[Scheduled query alert]
```

The Azure Monitor Agent collects configured container telemetry. The Container Insights data collection rule (DCR) defines streams and collection settings; its association links the rule to AKS. A configured DCR alone does **not** prove that logs are arriving in the workspace.

## Provisioning and dependencies

```mermaid
flowchart TB
  Main[infra/main.bicep]
  Main --> AKS[AKS module]
  Main --> LAW[Log Analytics module]
  Main --> Alerts[Monitoring alerts module]
  LAW --> WS[(Dedicated Log Analytics workspace)]
  WS -->|Workspace resource ID| Alerts
  Alerts --> AG[Email action group]
  Alerts --> SQ[Restart scheduled-query alert]
  AG --> SQ
  Pipeline[Azure DevOps infrastructure pipeline] -->|Deploys| Main
  Pipeline -->|Azure CLI: enable monitoring<br/>with MSI and collection settings| Addon[AKS Container Insights add-on]
  AKS --> Addon
  Addon --> Generated[Azure-generated DCR<br/>and AKS association]
  Generated --> WS
```

**Provisioning ownership:** Bicep provisions the dedicated Log Analytics workspace and the operational alert/action group, alongside AKS and ACR. After the Bicep deployment, `pipelines/templates/infrastructure-steps.yml` enables Container Insights with `az aks enable-addons`, managed-identity authentication, and `infra/monitoring/data-collection-settings.json`. Azure creates the Container Insights DCR and association. **Do not also deploy** the old custom `infra/modules/container-insights-dcr.bicep` during this flow.

The alert module receives the Log Analytics workspace ID and a deployment-provided `alertEmail`; the pipeline maps the Azure DevOps `monitoringAlertEmail` variable into that parameter. Both alert resources were created by Bicep in **`e-commerce-app`** and verified in the 27 November fresh deployment. The earlier manually created alert had been located in `NetworkWatcherRG`; the new resource-group placement also aligns the cleanup allowlist.

## Alerting flow and behavior

```mermaid
flowchart TB
  Inventory[KubePodInventory] --> Compare[KQL: compare restart counters<br/>within observation window]
  Compare --> Rule[Scheduled-query rule<br/>Sev 2, threshold > 0]
  Rule --> Group[Email action group]
  Group --> Inbox[Email recipient]
```

The rule looks for an **increase** in `ContainerRestartCount` for the same pod/container, not merely a nonzero cumulative count. The manually tested rule used a 15-minute evaluation frequency, 15-minute aggregation window, table-row count greater than zero, and Severity 2. This sampling-based approach can miss an increase outside the query window or when insufficient inventory samples are collected. The Bicep-created rule was verified as enabled with 15-minute evaluation frequency; its presence, action group and recipient were confirmed in the fresh deployment. A controlled restart was not repeated against this new rule.

## Engineering decisions

| Concern | Decision |
|---|---|
| Container Insights ownership | One Azure CLI add-on onboarding path; no competing custom DCR deployment |
| Collection | `Microsoft-ContainerLogV2`, `Microsoft-KubeEvents`, `Microsoft-KubePodInventory`; 5-minute interval; exclude `kube-system` |
| Identity | Require AKS add-on `useAADAuth=true`; validate runtime ingestion, not merely identity assignment |
| CI/CD authentication | Azure DevOps workload identity federation and a separate AKS bootstrap service connection; temporary kubeconfig |
| Alert email | Supply through an Azure DevOps variable / secure Bicep parameter; do not commit recipient details |
| Lifecycle | Remove project-owned AKS, ACR, LAW, DCR, alert, action group and agent VM; preserve shared Key Vault, DevOps configuration, resource groups, and default Azure Monitor workspace |
| Cleanup safety | Preview by default, explicit confirmation, allowlist of expected resources, post-deletion verification; report remaining resources rather than claiming success |

The application workspace is `law-ecommerce-aks`. The default/shared workspace (for example, `defaultazuremonitorworkspace-eus`) is **not** an automatic cleanup target; ownership and dependencies must be assessed separately. Alert rules and action groups are Azure resources in their own right and need explicit lifecycle handling.

## Operational KQL queries

### Application logs and ingestion freshness

```kusto
ContainerLogV2
| where TimeGenerated > ago(1h) and PodNamespace == 'robot-shop'
| summarize Records=count(), LatestEvent=max(TimeGenerated), LatestIngestion=max(ingestion_time()) by ContainerName
| order by Records desc
```

### Error investigation (keyword-based, not authoritative severity)

```kusto
ContainerLogV2
| where TimeGenerated > ago(1h) and PodNamespace == 'robot-shop'
| extend Message=tostring(LogMessage)
| extend Category=case(
    Message contains 'User Deprecated', 'Deprecation',
    Message contains 'instana:' and Message contains 'ERROR', 'Instrumentation',
    Message matches regex @'(?i)\b(error|exception|failed)\b', 'Potential Error',
    'Other')
| where Category != 'Other'
| summarize Records=count() by ContainerName, Category
| order by Records desc
```

### Latest pod state and cumulative restart count

```kusto
KubePodInventory
| where TimeGenerated > ago(30m) and Namespace == 'robot-shop'
| summarize arg_max(TimeGenerated, *) by PodUid, ContainerName
| project TimeGenerated, PodName=Name, ContainerName, PodStatus, ContainerRestartCount
| order by PodName asc
```

### Restart increase used by the alert

```kusto
KubePodInventory
| where TimeGenerated > ago(15m)
| where Namespace == 'robot-shop' and isnotempty(ContainerName)
| summarize MinRestarts=min(ContainerRestartCount), MaxRestarts=max(ContainerRestartCount), Samples=count()
    by PodUid, Name, ContainerName
| extend RestartIncrease = MaxRestarts - MinRestarts
| where Samples >= 2 and RestartIncrease > 0
| project PodName=Name, ContainerName, RestartIncrease, Samples
| order by RestartIncrease desc
```

## Verification evidence

| Date | Verified observation | Limits |
|---|---|---|
| 22 Nov 2026 | After correcting Container Insights managed-identity onboarding, `useAADAuth` and agent `USING_AAD_MSI_AUTH` reported true; fresh `robot-shop` logs appeared in `ContainerLogV2` | Earlier implementation included manual reconciliation |
| 22 Nov 2026 | KQL exposed logs from seven application components and 12/12 pods in Running phase in the sampled window | Pod phase and cumulative restart counts are not readiness/SLO checks |
| 26 Nov 2026 | Automated infrastructure deployment produced `useAADAuth=true`, one DCR in the application RG, expected data collection settings, and an AKS DCR association | The then-current automated deployment did not include the new Bicep-created alert |
| 26 Nov 2026 | `ContainerLogV2` returned 3,181 `robot-shop` records in a one-hour query window with recent ingestion | Count and ingestion timestamps describe that sample window only |
| 26 Nov 2026 | Temporary test pod entered `CrashLoopBackOff`; `KubePodInventory` showed a restart increase; scheduled-query alert fired and a **Sev 2** email arrived | Alert and action group were created through the portal, not Bicep |
| 26 Nov 2026 | Project infrastructure was removed after cleanup-script execution and a separate action-group deletion; follow-up resource lists were empty | Earlier script iteration still required manual action-group deletion |
| 27 Nov 2026 | Fresh `infra-deploy.ps1` run completed the master pipeline; Robot Shop was running; Container Insights was enabled with `useAADAuth="true"` | Deployment result was reported from that run |
| 27 Nov 2026 | `ContainerLogV2` returned **1,399** `robot-shop` records, latest event at 16:10:54 UTC and latest ingestion at 16:11:28 UTC | These are sample timestamps, not a measured average latency |
| 27 Nov 2026 | Bicep-created `alert-ecommerce-container-restarts` and `ag-ecommerce-monitoring` existed in `e-commerce-app` and were enabled; the action group had `email-platform-alerts` receiver | New Bicep-created rule was not intentionally fired during this run; earlier portal-rule trigger test stands separately |
| 27 Nov 2026 | Updated cleanup reported **15 targets removed** including alert, action group, LAW, DCR, AKS, ACR, Linux agent VM, managed RG, and temporary access; final check showed no discovered targets remaining | A scoped cleanup result, **not** subscription-wide deletion proof; default Azure Monitor workspace and out-of-scope Prometheus resources preserved |

The original debugging also showed legacy `ContainerLog` ingestion while `USING_AAD_MSI_AUTH=false`, despite V2 DCR settings. This is why both identity settings **and actual `ContainerLogV2` ingestion** are required acceptance checks. Observed application log noise included PHP deprecations, Instana connectivity errors, and a web 404; these were not evidence of Azure Monitor failure.

## Milestone 1 acceptance and outcome

- [x] PowerShell cleanup script parsed, Bicep template built, and Git whitespace checks passed locally (reported 27 Nov 2026).
- [x] Fresh `infra-deploy.ps1` run provisioned the Linux agent and completed the master Infrastructure → Docker CI → Helm CD pipeline; Robot Shop ran successfully.
- [x] Bicep created the scheduled-query restart alert and email action group in `e-commerce-app`; both were enabled and the expected email receiver was configured.
- [x] AKS Container Insights was enabled with managed identity (`useAADAuth="true"`); DCR configuration and association were checked during the earlier automated validation.
- [x] Fresh `robot-shop` logs were ingested into `ContainerLogV2` (1,399 records in the sampled query window).
- [x] Updated cleanup passed its preview allowlist and execution, reporting 15 targets removed without manual deletion; project resource groups and shared resources were preserved by design.
- [ ] A controlled restart and alert email was **not retested against the new Bicep-created alert**; the behavior was previously validated against a manually created rule.
- [ ] Out-of-scope subscription resources and any default Azure Monitor/Prometheus resources require independent ownership/cost review. Do not interpret the scoped cleanup result as a subscription-wide audit.

## Milestone boundaries

Milestone 1's core automated deployment, logging and targeted cleanup lifecycle were verified on 27 November 2026. The separate Bicep-created alert trigger test and subscription-wide monitoring-resource audit are explicitly not claimed. **v1.4.1 / Milestone 2 (planned):** evaluate managed Prometheus and Grafana independently, including provisioning, metrics, dashboards, costs, and cleanup. Future ephemeral/on-demand CI/CD agents remain out of scope.
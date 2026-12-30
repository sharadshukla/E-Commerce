# Service reliability engineering — v1.4.3

> **Engineering question:** When Kubernetes reports healthy workloads and a performance test passes, how do we know that the application is meeting its reliability objectives?

v1.4.3 adds gateway-observed service-level indicators (SLIs), service-level objectives (SLOs) and HTTP error budgets to the existing Azure E-Commerce platform. It reuses Container Insights, Log Analytics and Azure Managed Grafana. The implementation is a learning and demonstration environment, not a production SLA.

See [business value: service reliability](business-value.md#v143-focus--service-reliability) for the organizational implications, proposed operational decisions and measurement boundaries.

## Contents

- [At a glance](#at-a-glance)
- [1. Architecture and telemetry](#1-architecture-and-telemetry)
- [2. Secure and repeatable dashboard integration](#2-secure-and-repeatable-dashboard-integration)
- [3. Reading the reliability dashboard](#3-reading-the-reliability-dashboard)
- [4. Experiment evidence: healthy operation](#4-experiment-evidence-healthy-operation)
- [5. Controlled failure and recovery experiment](#5-controlled-failure-and-recovery-experiment)
  - [Reproduce safely](#reproduce-safely)
  - [Observed failure-window metrics](#observed-failure-window-metrics)
  - [Compare the observations](#compare-the-observations)
- [6. Engineering lessons and production relevance](#6-engineering-lessons-and-production-relevance)
- [7. Validation boundaries and next steps](#7-validation-boundaries-and-next-steps)
- [Related documentation](#related-documentation)

## At a glance

| Capability | Verified evidence |
|---|---|
| Healthy deployment | 12 ready pods, both dashboards populated, integrated smoke test passed |
| Performance under load | 10,548 k6 requests, zero client HTTP failures, 9.07 ms client P95 |
| Failure detection | 9 recorded eligible HTTP failures during a controlled Catalogue disruption and initial recovery |
| SLO and error budget | 40% observed API success, 60,000% budget consumed in the selected failure window |
| Recovery | Catalogue restored to its original replica count; five subsequent HTTP 200 responses; 12 ready pods |

## 1. Architecture and telemetry

The platform intentionally retains three separate observation points. k6 measures a client-side test journey, Prometheus observes Kubernetes workloads, and KQL evaluates recorded NGINX API responses.

~~~mermaid
flowchart TD
    K["k6 on Azure Linux agent"] -->|HTTP| W["NGINX gateway on AKS"]
    W --> S["Robot Shop API services"]
    K --> A["Azure DevOps test artifacts"]
    W -->|Structured gateway_http events on stdout| C["Container Insights / Azure Monitor Agent"]
    C --> L["Log Analytics: ContainerLogV2"]
    S --> P["AKS Managed Prometheus"]
    P --> M["Azure Monitor workspace"]
    L -->|KQL / Azure Monitor data source| G["Azure Managed Grafana"]
    M -->|PromQL / Prometheus data source| G
    G --> R["8-panel service reliability dashboard"]
    G --> H["4-panel Kubernetes workload dashboard"]
    classDef logs fill:#e0f2fe,stroke:#0369a1,color:#0c4a6e
    classDef metrics fill:#dcfce7,stroke:#15803d,color:#14532d
    class C,L,R logs
    class P,M,H metrics
~~~

The NGINX configuration emits structured JSON with `event`, `timestamp`, `service`, `method`, `status`, `request_time` and `upstream_response_time`. It classifies API requests by gateway route. Request durations are reported in seconds and converted to milliseconds in KQL.

The reliability query filters the `robot-shop` namespace and web pod names, parses the JSON event, and includes six API routes: catalogue, user, cart, shipping, payment and ratings. Frontend static content, backend calls that bypass the gateway and other services are outside this SLI scope. Request bodies, headers, credentials and customer identifiers are not part of the new gateway log format.

| Design decision | Why it matters |
|---|---|
| Reuse Container Insights | No new log shipper or workspace required for this feature |
| Instrument the gateway | Consistent HTTP observations across exposed API routes without changing all microservices |
| Keep workload and reliability dashboards separate | Resource health and observed API success are different measurements |
| Manage dashboard definitions in Git | Repeatable import and reviewable query semantics |

The source of truth is the [NGINX configuration](../web/default.conf.template) and the [reliability dashboard definition](grafana/ecommerce-aks-reliability-dashboard.json).

## 2. Secure and repeatable dashboard integration

| Identity | Role / access | Scope |
|---|---|---|
| Grafana system-assigned managed identity | Monitoring Data Reader | Project Azure Monitor workspace |
| Grafana system-assigned managed identity | Log Analytics Reader | Project Log Analytics workspace |
| Designated Entra security group | Grafana Admin | Grafana instance |
| Azure DevOps WIF deployment identity | Contributor and conditionally delegated RBAC administration | Project application resource group |

The [Grafana Bicep module](../infra/modules/managed-grafana.bicep) grants Grafana read access to the existing Log Analytics workspace. The main Bicep module also establishes a dependency on workspace deployment. The persistent ABAC condition on the Azure DevOps identity must permit the Log Analytics Reader role ID `73c42c96-874c-492b-b04d-ab87d138a893` in both its role assignment creation and deletion rules, for service principals. Preserve the existing role allowlist, principal-type restrictions and Grafana administrator group constraint; this delegation applies at resource-group scope, not exclusively to Grafana.

The [deployment bootstrap](../infra/bootstrap/infra-deploy.ps1) imports the original four-panel workload JSON directly. For the reliability dashboard it resolves the current Log Analytics workspace resource ID, replaces the explicit `__LOG_ANALYTICS_RESOURCE_ID__` placeholder in a temporary UTF-8 JSON copy, imports and verifies the stable dashboard UID and panel count, then removes the temporary copy. Source-controlled JSON and data-source UIDs remain unchanged.

| Dashboard | UID | Data source UID | Panels |
|---|---|---|---:|
| Kubernetes workload monitoring | `sh5fs2d` | `amw-ecommerce-aks` | 4 |
| Service reliability | `ecommerce-aks-reliability` | `azure-monitor-oob` | 8 |

Dashboard creation and successful data queries are separate checks. Both were verified in a fresh deployment with integrated smoke testing.

![Both Grafana dashboards listed; service reliability tags visible](images/v143-grafana-dashboards-and-tags.png)

*Figure 1 — The workload and service reliability dashboards coexist in the same Grafana instance. The service reliability dashboard is tagged for discovery.*

## 3. Reading the reliability dashboard

An SLI is a measurement. An SLO is the target for that measurement. An error budget is the amount of non-success allowed by the objective.

| Indicator | Definition in this release | Objective |
|---|---|---|
| HTTP success rate | Successful eligible API requests / all eligible API requests | At least 99.9% |
| Latency compliance | Successful API requests within 500 ms / all successful API requests | At least 95% |
| P95 duration | Approximate 95th percentile of successful requests with valid duration | Informational |
| Eligible requests | Successful plus failed classified API requests | Denominator |
| Failed requests | HTTP 5xx, 429 and 499 | Numerator for HTTP budget |
| HTTP error budget consumed | Failed requests / (eligible requests × 0.001), expressed as a percentage | At most 100% |
| HTTP error budget remaining | 100% minus consumed budget | Nonnegative when objective met |
| Per-route reliability | Metrics, SLO status and latency budget per API route | Same objectives per route |

HTTP 2xx/3xx responses are successful; 5xx, 429 and 499 are failures. Other 4xx and invalid statuses are excluded under this demonstration policy. These definitions are explicit engineering choices, not universal production rules. No eligible records produces no success-rate or HTTP budget value. Missing successful-request timing data suppresses latency compliance and its budget. P95 uses valid successful timings only. A zero failed-request count alone is not proof of availability.

The evaluation period is the Grafana-selected time range. The objectives are illustrative; there is no agreed customer SLA, fixed production SLO reporting period or automated burn-rate alerting in this release.

## 4. Experiment evidence: healthy operation

| Scenario | Gateway API requests | Failed | Gateway P95 | Availability | Latency compliance |
|---|---:|---:|---:|---:|---:|
| Manual baseline (23 Dec 2026) | 19 | 0 | 126 ms | 100% | 100% |
| Standalone smoke (23 Dec) | 90 | 0 | 7 ms | 100% | 100% |
| Standalone load (23 Dec) | 7,914 | 0 | 7 ms | 100% | 100% |
| Fresh deployment + smoke (25 Dec) | 93 | 0 | 8 ms | 100% | 100% |

**Healthy operation — representative dashboard evidence**

![Service reliability dashboard after a fresh deployment and integrated smoke test: 93 eligible requests, zero failures, 8 ms P95](images/v143-reliability-integrated-smoke.png)

*Figure 2 — Mode A integrated smoke: success and latency objectives met for observed gateway traffic.*

![Kubernetes workload dashboard after fresh deployment: 12 ready pods, observed restart counts zero](images/v143-workloads-fresh-deployment.png)

*Figure 3 — Workload state after the fresh deployment. The initial resource activity includes startup and is not a standalone load benchmark.*

Additional evidence: [manual baseline (19 requests)](images/v143-reliability-manual-baseline.png) · [standalone smoke (90 requests)](images/v143-reliability-standalone-smoke.png) · [standalone smoke workload view](images/v143-workloads-standalone-smoke.png). The [earlier smoke snapshot before manual refresh](images/v143-reliability-smoke-before-refresh.png) temporarily showed no data for the eligible-request panel; the later snapshot showed 90. The exact cause of the transient panel state was not established.

These are observed dashboard-window values, not throughput or production capacity. The different operations and observation windows make a direct latency comparison illustrative rather than a benchmark.

~~~mermaid
flowchart LR
    A["Standalone smoke<br/>90 eligible API requests<br/>7 ms gateway P95"] --> B["Standalone load<br/>7,914 eligible API requests<br/>7 ms gateway P95"]
    A --> C["Fresh deployment + smoke<br/>93 eligible API requests<br/>8 ms gateway P95"]
    B --> D["Zero eligible failures<br/>Both SLOs met"]
    C --> D
    classDef ok fill:#dcfce7,stroke:#15803d,color:#14532d
    class A,B,C,D ok
~~~

Client-side k6 artifacts independently confirm that all configured test thresholds passed:

| Metric | Standalone load | Fresh integrated smoke |
|---|---:|---:|
| Virtual users (maximum) | 20 | 1 |
| Duration | 210.19 s | 30.50 s |
| Iterations | 2,637 | 30 |
| Total HTTP requests | 10,548 | 120 |
| Functional checks passed | 18,459/18,459 | 210/210 |
| Client P95 | 9.07 ms | 6.93 ms |
| Client HTTP failures | 0 | 0 |

Each test iteration issues four HTTP requests; the homepage is outside the API SLI. Expected API counts are therefore 7,911 for load and 90 for integrated smoke. The original Grafana load and integrated smoke snapshots each show three more API requests than expected, consistent with additional traffic but not independently attributed to a specific source. An [additional load snapshot](images/v143-reliability-standalone-load-exact-count.png) shows 5,274 catalogue + 2,637 user = **7,911** eligible requests, numerically matching the expected test count (2,637 × 3). It also shows zero failures and 7 ms P95. The exact dashboard time range and request-level attribution are not established; treat 7,911 and 7,914 as distinct observations, not contradictory counts for an identical window. The client and gateway latency statistics also cover different populations and measurement points.

The load run primarily exercised catalogue and user; the other API routes correctly displayed no data. The workload charts show higher CPU use during load without visible uncontrolled memory growth. Peak capacity and checkout correctness were not established. See [performance testing](performance-testing.md).

![Standalone load reliability results: 100% observed success, 7 ms P95 and 7914 eligible requests in the route breakdown](images/v143-reliability-standalone-load.png)

*Figure 4 — Mode B load: the headline stat rounds to 8k; catalogue (5,276) and user (2,638) total 7,914 eligible API requests.*

![Workload monitoring during standalone load: CPU increase with 12 ready pods](images/v143-workloads-standalone-load.png)

*Figure 5 — Workload monitoring during load. See also the [CPU and memory detail](images/v143-workloads-load-cpu-memory-detail.png). The chart does not establish production capacity.*

## 5. Controlled failure and recovery experiment

**Question:** Can the platform detect genuine disruption, report an availability SLO breach, and accurately retain the impact after the service recovers?

A manual, reversible experiment was conducted in the disposable AKS environment on 25 December 2026. Catalogue was selected because it has a read-only products endpoint and a single deployment replica in the test environment. No permanent failure-injection application code or new infrastructure was introduced.

~~~mermaid
flowchart TD
    A["Baseline: 5 HTTP 200 responses"] --> B["Scale Catalogue to zero<br/>Wait until EndpointSlices have no endpoints"]
    B --> C["Disruption: 5 HTTP 502 responses"]
    C --> D["Restore original replica count<br/>Kubernetes rollout succeeds"]
    D --> E["Initial recovery probes<br/>502, 502, 502, 500, 200"]
    E --> F["Later recovery probes<br/>5 HTTP 200 responses<br/>12 ready pods"]
    classDef good fill:#dcfce7,stroke:#15803d,color:#14532d
    classDef bad fill:#fee2e2,stroke:#b91c1c,color:#7f1d1d
    classDef caution fill:#fef3c7,stroke:#b45309,color:#78350f
    class A,F good
    class C,E bad
    class B,D caution
~~~

### Reproduce safely

Use only a disposable test environment you control. Confirm the active Kubernetes context, original replica count, healthy Catalogue API and absence of HPA or concurrent deployment operations affecting Catalogue. Verify the current public web endpoint before sending requests. Do not use a production cluster.

1. Record the original replica count and start time. Send five GET requests to the current application's `/api/catalogue/products` route.
2. In a guarded PowerShell `try/finally` experiment, scale only `deployment/catalogue` to zero with `kubectl -n robot-shop scale deployment/catalogue --replicas=0`.
3. Poll `kubectl -n robot-shop get endpointslices -l kubernetes.io/service-name=catalogue -o json` until all endpoint arrays are empty; abort after 90 seconds. Allow a short routing convergence interval.
4. Send five bounded requests (for example, `curl.exe -sS -o NUL -w "HTTP %{http_code}\n" --max-time 15 "$appUrl/api/catalogue/products"`). Record the response codes and timestamps. A curl 000 is not a server HTTP status.
5. In the `finally` block restore the original replica count, even if the experiment fails. Verify `kubectl -n robot-shop rollout status deployment/catalogue --timeout=180s`. If interrupted, restore the replica count manually in the verified context. Do not leave the service down while waiting for ingestion.
6. Send recovery requests until a short consecutive-success check passes (five successes were captured in this experiment). Verify ready pods and refresh Grafana after ingestion. Use a fixed dashboard time range covering the intended test window.

The first attempt verified only zero deployment replicas and still returned HTTP 200. The improved experiment waited for EndpointSlice removal and observed HTTP 502; the precise cause of the initial successful traffic was not independently established.

### Observed failure-window metrics

The Grafana window recorded 15 eligible requests, including 9 failures and 6 successes. The failure count matches the five induced 502 responses and four failures immediately following rollout (three 502s and one 500). Exact attribution of each successful record is not established without request-level correlation.

~~~mermaid
flowchart TD
    T["15 eligible requests"] --> S["6 successful<br/>40%"]
    T --> F["9 failed<br/>60%"]
    S --> O["Availability SLO: 99.9%<br/>BREACHED"]
    F --> B["Allowed failure rate: 0.1%<br/>Observed failure rate: 60%"]
    B --> C["Error budget consumed: 60,000%<br/>600 times permitted failure rate"]
    C --> R["Budget remaining: -59,900%"]
    classDef good fill:#dcfce7,stroke:#15803d,color:#14532d
    classDef bad fill:#fee2e2,stroke:#b91c1c,color:#7f1d1d
    class S good
    class F,O,C,R bad
~~~

| Reliability dimension | Observed | Interpretation |
|---|---:|---|
| API HTTP success | 40% | Availability SLO breached |
| Successful-request latency compliance | 100% | Latency SLO met |
| Successful-request P95 | 17 ms | Successful responses remained fast |
| HTTP error budget consumed | 60,000% | 60% observed failure / 0.1% allowed × 100 |
| HTTP error budget remaining | −59,900% | 100% minus consumed budget |

The large percentages are correct for this small, intentionally degraded window. They are not a forecast or a claim of long-term reliability. The latency SLO remained green because it measures successful responses, not availability.

![Controlled failure reliability dashboard: 40% HTTP success, 9 failures, 60000% error budget consumed](images/v143-reliability-controlled-failure.png)

*Figure 6 — The failure-window availability SLO is breached while latency compliance for successful requests remains 100%. The dashboard retains failed requests even after the service recovers.*

![Workload dashboard after Catalogue recovery: 12 ready pods and two Catalogue pod identities in the observed period](images/v143-workloads-after-catalogue-recovery.png)

*Figure 7 — Kubernetes workload view after restoration. The Catalogue pod replacement can be observed through distinct pod names in the historical chart. The short failure interval is not isolated in the Ready Pods panel; recovery is corroborated by terminal probes, not by this screenshot alone.*

### Compare the observations

The following matrix connects the two dashboards and the recovery probes. Green indicates observed success or a met objective, red indicates a measured breach, and grey means the metric was not measured separately for that phase.

| Measurement | Fresh deployment + smoke | Controlled failure window | Later recovery probes |
|---|---|---|---|
| Kubernetes ready pods | 🟢 12 | ⚪ Short outage not isolated in workload chart | 🟢 12 |
| Observed API success | 🟢 100% (93/93) | 🔴 40% (6/15) | 🟢 5/5 HTTP 200 probes |
| Latency compliance | 🟢 100% | 🟢 100% of successful requests | ⚪ Not independently measured |
| HTTP error budget consumed | 🟢 0% | 🔴 60,000% | ⚪ Not recalculated for a new window |
| Catalogue availability | 🟢 Smoke passed | 🔴 502 and 500 responses | 🟢 API response restored |

The recovery probes establish functional recovery for the tested endpoint, not a reset of the historical error budget or a new SLO compliance measurement.

## 6. Engineering lessons and production relevance

| Observation | Engineering interpretation | Relevance to production |
|---|---|---|
| Zero replicas initially still returned 200; waiting for zero endpoints yielded 502 | Desired replica state is not equivalent to actual routing availability | Verify service behaviour and endpoint convergence during disruption tests |
| Successful Kubernetes rollout was followed by 502, 502, 502, 500, then 200 | **Kubernetes readiness is not equivalent to end-to-end application availability.** Readiness may precede successful customer-facing requests; exact delay cause not established | Add application-level verification before declaring deployment successful |
| All 12 pods were ready after recovery, yet historical availability was 40% | Infrastructure health is complementary to service reliability; zero restarts does not rule out a replaced pod or disruption | Combine workload metrics with user-facing indicators |
| Availability was breached while successful-request latency met its objective | Availability and latency measure different populations | Track both; fast successful responses cannot compensate for failed requests |
| Five later 200 responses did not erase nine historical failures | Service recovery does not reset a selected-window error budget | Use a defined reporting period and explicit reliability policy to guide change decisions |
| k6 thresholds differ from SLO thresholds | Test acceptance criteria are not operational reliability commitments | Separate test gates from operational SLO governance |
| Unexercised routes showed no data rather than 100% | Absence of observations is not evidence of healthy service | Track telemetry coverage and avoid false confidence |
| New role needed an ABAC allowlist update | IaC changes must align with delegated authorization | Preserve least-privilege automation rather than bypassing it |

## 7. Validation boundaries and next steps

Verified: fresh automated deployment, both dashboard imports and data population, Mode A smoke, Mode B smoke and load, gateway telemetry ingestion, success and failure calculations, availability breach and error budget exhaustion, and subsequent five successful recovery requests.

Not established: production capacity, all-route test coverage, sustained production SLO compliance, exact request-level matching, a deliberately induced latency-only breach, automatic remediation, or chaos engineering automation. Short disruption may also be missed by coarse workload metric sampling. The failure procedure remains a manual, controlled experiment, not part of the standard deployment.

Future enhancements include richer API journeys, fixed SLO evaluation periods, burn-rate alerting and broader service instrumentation where justified. GitOps, ephemeral agents and Zero Trust access are separate roadmap items.

## Related documentation

- [Root README](../README.md) — platform overview and architecture.
- [Observability notes](observability-notes.md) — telemetry collection and dashboard integration.
- [Performance testing](performance-testing.md) — k6 profiles and test measurements.
- [Business value](business-value.md#v143-focus--service-reliability) — organizational implications of service reliability.

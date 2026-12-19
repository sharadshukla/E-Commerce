# Performance testing

## Contents

- [Design](#design)
- [Profiles and coverage](#profiles-and-coverage)
- [Running tests](#running-tests)
- [Results and interpretation](#results-and-interpretation)
- [Correlating with AKS metrics](#correlating-with-aks-metrics)
- [Engineering decisions](#engineering-decisions)
- [Validation status](#validation-status)

## Design

The [performance pipeline](../pipelines/performance-k6.yml) runs Grafana k6 in Docker on the Azure-hosted self-hosted Linux agent. It targets the Robot Shop LoadBalancer discovered through AKS. This reuses the existing agent and does not require a local k6 installation, Azure Load Testing or Grafana Cloud k6.

The [root architecture](../README.md#performance-testing) shows the execution and orchestration flows.

The pipeline expands only selected jobs, in smoke → load → stress → spike order. Each job depends on the previous selected job. A failed dependency prevents later jobs from running under the default success condition. A reusable [job template](../pipelines/templates/k6-test-job.yml) centralizes endpoint discovery, execution, timeout and artifact publication.

## Profiles and coverage

The shared [journey](../tests/performance/common.js) issues GET requests to `/`, `/api/catalogue/categories`, `/api/catalogue/products` and `/api/user/uniqueid`. Checks require HTTP 200, populated category and product arrays, and a nonempty user UUID. Each iteration pauses for one second. This is an HTTP availability and API baseline; it does not exercise cart, payment, checkout or browser rendering.

| Profile | Configuration | Purpose and interpretation |
|---|---|---|
| [Smoke](../tests/performance/smoke-test.js) | 1 VU, 30s | Check basic availability before heavier tests. All checks and HTTP requests should succeed; p95 must be below 2,000 ms. |
| [Load](../tests/performance/load-test.js) | 0→10 in 30s, hold 1m; 10→20 in 30s, hold 1m; 20→0 in 30s. 3m30s total. | Establish a small concurrent-user baseline. |
| [Stress](../tests/performance/stress-test.js) | Ramp to 20, 40, 60 and 80 VUs in 30s each, holding each for 1m; ramp to 0 in 30s. 6m30s total. | Observe behavior as concurrency increases above the baseline; this profile does not establish a breaking point. |
| [Spike](../tests/performance/spike-test.js) | Ramp to 10 in 30s, hold 30s, rise to 80 in 5s, hold 30s, fall to 10 in 5s, hold 1m, ramp to 0 in 30s. 3m10s total. | Observe response to a sudden rise and recovery toward baseline. |

Ramping profiles use a 15s graceful ramp-down. Smoke thresholds are `http_req_failed: rate==0`, `http_req_duration: p(95)<2000` and `checks: rate==1`. Load, stress and spike use `rate<0.01`, `p(95)<2000` and `rate>0.99` respectively. These are test acceptance thresholds, not production SLOs or capacity guarantees.

## Running tests

Configure the platform prerequisites in the [root README](../README.md#deployment-prerequisites). Register `ecommerce-performance-testing` with [performance-k6.yml](../pipelines/performance-k6.yml) in the same Azure DevOps project. Authorize the pipeline to use `sc-az-ecommerce-wif`; its identity needs permission to obtain AKS user credentials and read the `robot-shop` web Service. The agent needs Azure CLI, PowerShell, `kubectl`, `kubelogin`, Docker and network access to the application and `grafana/k6:2.4.0` image.

**Mode A:** From a clean, pushed checkout, run `./infra/bootstrap/infra-deploy.ps1 -PerformanceTests all` in PowerShell. Use `smoke,load` or another comma-separated selection for a subset. The default `none` skips the performance pipeline. The bootstrap queues one run at the checked-out commit after deployment and dashboard import, waits for it, and reports the outcome. A performance failure leaves infrastructure deployed for investigation and cleanup.

**Mode B:** In Azure DevOps, run the performance pipeline against an existing deployment. Select one or more of `runSmoke`, `runLoad`, `runStress`, `runSpike`; all default to false. Selecting none produces an invalid empty job graph. The self-hosted agent must be online and the application reachable; cleanup removes the temporary agent. A standalone run uses the selected source revision, which must contain the test files and pipeline templates.

## Results and interpretation

Each selected job publishes `k6-<type>-results` containing `<type>-test-results.txt` and `<type>-test-results.json` when both reports are generated. Four successful jobs yield four artifacts and eight files. Reports may also be published for failed tests; inspect the job result and thresholds, not just artifact presence. JSON contains the k6 aggregated summary, not per-request logs. The text report and pipeline logs include the application endpoint; review artifacts before sharing them publicly.

- **HTTP request duration / p95:** p95 is the duration at or below which 95% of measured requests fall. Compare it with the configured 2,000 ms threshold.
- **HTTP request failure rate:** fraction of requests k6 classifies as failed. **Checks** measure the explicit response assertions; checks affect pass/fail here because a threshold is configured.
- **VUs:** concurrent virtual users, not an exact count of real customers. **Throughput** is requests per second; interpret it alongside latency and failures.

## Correlating with AKS metrics

Use the [workload dashboard](grafana/ecommerce-aks-workload-dashboard.json) in Azure Managed Grafana to inspect Ready Pods, CPU by pod, memory by pod and container restarts during the test window. Managed Prometheus supplies these Kubernetes metrics through Azure Monitor Workspace. k6 reports remain pipeline artifacts; there is no direct k6 ingestion into Grafana. Stable pods alone do not establish application capacity. See [observability notes](observability-notes.md) for the metrics and logging paths.

## Engineering decisions

- Separate repeatable tests from provisioning so an existing deployment can be tested again without rebuilding the platform.
- Use one parameterized run with sequential jobs to preserve individual results while keeping orchestration and failure status together.
- Reuse the existing agent and a versioned container image to avoid installing k6 locally or adding a permanent testing service.
- Keep the legacy [Locust generator](../load-gen/README.md) separate from the Azure workflow. Container Insights supplies centralized logging for this platform, so a separate Fluentd workflow is not required here. These choices reflect this platform's integration needs.

## Validation status

Individual profiles, standalone runs, multi-selection runs and Kubernetes workload monitoring were verified during implementation. An earlier deployment-integrated run also succeeded. Fresh validation of the revised single-run Mode A remains pending: verify the default deployment queues no performance run, then deploy with all four tests and confirm one run, four sequential jobs and eight result files. Review thresholds and the Grafana test window before guarded cleanup.

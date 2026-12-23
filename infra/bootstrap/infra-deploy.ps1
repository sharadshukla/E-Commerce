# infra/bootstrap/infra-deploy.ps1

[CmdletBinding()]
param(
    [ValidateSet('none', 'all', 'smoke', 'load', 'stress', 'spike')]
    [string[]]$PerformanceTests = @('none'),

    [string]$PerformancePipelineName = 'ecommerce-performance-testing'
)

$ErrorActionPreference = "Stop"

# Validate and normalize the selection before provisioning any Azure resources.
$testTypes = @('smoke', 'load', 'stress', 'spike')
$selection = @($PerformanceTests | ForEach-Object { $_.ToLowerInvariant() } | Select-Object -Unique)

if ($selection.Count -eq 0 -or
    ($selection.Count -gt 1 -and ($selection -contains 'none' -or $selection -contains 'all'))) {
    throw "Use 'none' or 'all' alone, or select one or more individual performance tests."
}

$requestedTests = @(
    if ($selection -contains 'all') {
        $testTypes
    }
    elseif ($selection -notcontains 'none') {
        $testTypes | Where-Object { $selection -contains $_ }
    }
)

$executionTimer = [System.Diagnostics.Stopwatch]::StartNew()

# Deployment configuration
$resourceGroup = "ecommerce-bootstrap-rg"
$location = "eastus"

$azdoOrgUrl = "https://dev.azure.com/sharadshukla19"
$azdoAgentPool = "ecommerce-linux-pool"
$azdoAgentName = "ecommerce-linux-agent"

$keyVaultResourceGroup = "ecommerce-security-rg"
$keyVaultSecretName = "azdo-agent-registration-pat"

$bootstrapRepoUrl = "https://github.com/sharadshukla/E-Commerce.git"

# Resolve paths relative to this script
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot "../..")).Path
$bicepFile = Join-Path $PSScriptRoot "main.bicep"
$sshKeyFile = Join-Path $HOME ".ssh/ecommerce-agent.pub"

Set-Location $repoRoot

# Azure DevOps CLI - Agent Availability Verification
function Wait-AzureDevOpsAgentOnline {
    param(
        [string]$Organization = 'sharadshukla19',
        [string]$PoolName = 'ecommerce-linux-pool',
        [string]$AgentName = 'ecommerce-linux-agent',
        [int]$MaxAttempts = 12,
        [int]$DelaySeconds = 10
    )

    $orgUrl = "https://dev.azure.com/$Organization"

    # Discover the agent pool through Azure DevOps CLI.
    $poolJson = az pipelines pool list `
        --organization $orgUrl `
        --query "[?name=='$PoolName']" `
        -o json

    if ($LASTEXITCODE -ne 0) {
        throw "Failed to query Azure DevOps agent pools."
    }

    $pools = @($poolJson | ConvertFrom-Json)
    $pool = $pools | Select-Object -First 1

    if (-not $pool) {
        throw "Azure DevOps agent pool '$PoolName' not found."
    }

    # Poll until the agent is online and enabled.
    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {

        $agentJson = az pipelines agent list `
            --organization $orgUrl `
            --pool-id $pool.id `
            --agent-name $AgentName `
            -o json

        if ($LASTEXITCODE -ne 0) {
            throw "Failed to query Azure DevOps agents."
        }

        $agents = @($agentJson | ConvertFrom-Json)
        $agent = $agents |
            Where-Object { $_.name -eq $AgentName } |
            Select-Object -First 1

        if ($agent -and $agent.status -eq 'online' -and $agent.enabled) {
            Write-Host "Azure DevOps agent '$AgentName' is Online."
            return
        }

        Write-Host "Waiting for Azure DevOps agent ($attempt/$MaxAttempts)..."
        Start-Sleep -Seconds $DelaySeconds
    }

    throw "Azure DevOps agent '$AgentName' did not become Online."
}


# Azure DevOps CLI - Pipeline Orchestration
function Invoke-EcommercePipeline {
    param(
        [Parameter(Mandatory)]
        [string]$Branch,

        [Parameter(Mandatory)]
        [string]$CommitSha,

        [Parameter(Mandatory)]
        [string]$PipelineName,

        [string[]]$PipelineParameters,

        [switch]$PreviewOnly
    )

    $organization = 'https://dev.azure.com/sharadshukla19'
    $project = 'e-commerce-app'

    # The standard CLI run command does not provide a YAML preview.
    if ($PreviewOnly) {
        throw "PreviewOnly is not supported by this CLI-based function. No pipeline was queued."
    }

    if ($CommitSha -notmatch '^[0-9a-fA-F]{40}$') {
        throw "Invalid Git commit SHA: expected 40 hexadecimal characters."
    }

    # Locate the registered pipeline.
    $pipelineJson = az pipelines list `
        --organization $organization `
        --project $project `
        --name $pipelineName `
        -o json

    if ($LASTEXITCODE -ne 0) {
        throw "Failed to query Azure DevOps pipelines."
    }

    $pipelines = @(($pipelineJson -join "`n") | ConvertFrom-Json)

    $matches = @(
        $pipelines | Where-Object {
            $_.name -eq $pipelineName
        }
    )

    if ($matches.Count -ne 1) {
        throw "Expected exactly one pipeline named '$pipelineName'; found $($matches.Count)."
    }

    $pipelineId = $matches[0].id

    Write-Host "Pipeline found: $pipelineName (ID: $pipelineId)"
    Write-Host "Target branch: $Branch"
    Write-Host "Target commit: $CommitSha"

    # Queue the pipeline at the explicitly verified Git revision.
    # Pass runtime parameters only when supplied; the master pipeline is unchanged.
    $runArguments = @(
        'pipelines', 'run'
        '--organization', $organization
        '--project', $project
        '--id', $pipelineId
        '--branch', "refs/heads/$Branch"
        '--commit-id', $CommitSha
        '-o', 'json'
    )

    if ($PipelineParameters) {
        $runArguments += '--parameters'
        $runArguments += $PipelineParameters
        Write-Host "Pipeline parameters: $($PipelineParameters -join ', ')"
    }

    $runJson = & az @runArguments

    if ($LASTEXITCODE -ne 0) {
        throw "Failed to queue pipeline '$PipelineName'."
    }

    $result = ($runJson -join "`n") | ConvertFrom-Json

    if (-not $result.id) {
        throw "Azure DevOps did not return a pipeline run ID."
    }

    # Verify the revision reported for the queued run.
    if ($result.sourceVersion -and
        $result.sourceVersion -ne $CommitSha) {
        throw "Queued pipeline revision does not match the requested commit. Run ID: $($result.id). Inspect or cancel this run."
    }

    Write-Host "Pipeline '$PipelineName' queued successfully."
    Write-Host "Run ID: $($result.id)"

    return [int]$result.id
}

# Azure DevOps CLI - Pipeline Run Monitoring

function Wait-EcommercePipeline {
    param(
        [Parameter(Mandatory)]
        [int]$RunId,

        [Parameter(Mandatory)]
        [string]$PipelineName,

        [int]$TimeoutMinutes = 90,
        [int]$PollSeconds = 20
    )

    $organization = 'https://dev.azure.com/sharadshukla19'
    $project = 'e-commerce-app'

    $deadline = (Get-Date).AddMinutes($TimeoutMinutes)

    while ((Get-Date) -lt $deadline) {

        $runJson = az pipelines runs show `
            --organization $organization `
            --project $project `
            --id $RunId `
            -o json

        if ($LASTEXITCODE -ne 0) {
            throw "Failed to retrieve pipeline run $RunId."
        }

        $run = ($runJson -join "`n") | ConvertFrom-Json

        if (-not $run -or -not $run.status) {
            throw "Invalid response for pipeline run $RunId."
        }

        Write-Host "$PipelineName run $RunId - Status: $($run.status), Result: $($run.result)"

        if ($run.status -eq 'completed') {
            return $run
        }

        Start-Sleep -Seconds $PollSeconds
    }

    throw "$PipelineName run $RunId did not complete within $TimeoutMinutes minutes. Check Azure DevOps before retrying."
}

# Verify Git branch and commit
$branch = (git branch --show-current).Trim()

if ($LASTEXITCODE -ne 0 -or
    [string]::IsNullOrWhiteSpace($branch)) {
    throw "Unable to determine the current Git branch."
}

Write-Host "Current Git branch: $branch"

$bootstrapCommitSha = (git rev-parse HEAD).Trim()
if ($LASTEXITCODE -ne 0) {
    throw "Unable to resolve the Git commit SHA."
}

$remoteHead = (git ls-remote origin "refs/heads/$branch")
if ($LASTEXITCODE -ne 0 -or -not $remoteHead) {
    throw "Unable to verify the GitHub branch."
}

if (($remoteHead -split '\s+')[0] -ne $bootstrapCommitSha) {
    throw "Local HEAD differs from GitHub branch HEAD. Push the intended commit first."
}

# Verify Git working directory is clean
$workingTreeChanges = @(git status --porcelain --untracked-files=normal)

if ($LASTEXITCODE -ne 0) {
    throw "Unable to check Git working-tree status."
}

if ($workingTreeChanges.Count -gt 0) {
    throw "Git working directory contains uncommitted or untracked changes. Commit and push the intended changes first."
}

Write-Host "Git working directory is clean."

# Retrieve existing Azure resources
$keyVaultName = (az keyvault list `
    --resource-group $keyVaultResourceGroup `
    --query "[0].name" -o tsv).Trim()

if ($LASTEXITCODE -ne 0 -or -not $keyVaultName) {
    throw "Key Vault not found."
}

if (-not (Test-Path $sshKeyFile)) {
    throw "SSH public key not found: $sshKeyFile"
}

$sshPublicKey = (Get-Content $sshKeyFile -Raw).Trim()

Write-Host "Deploying Azure Linux agent..."
Write-Host "Resource group: $resourceGroup"
Write-Host "Location: $location"
Write-Host "Git commit: $bootstrapCommitSha"

# Deploy VM infrastructure
az deployment group create `
    --resource-group $resourceGroup `
    --name "ecommerce-agent-v130" `
    --template-file $bicepFile `
    --parameters `
        location=$location `
        sshPublicKey="$sshPublicKey" `
        azdoOrgUrl="$azdoOrgUrl" `
        azdoAgentPool="$azdoAgentPool" `
        azdoAgentName="$azdoAgentName" `
        keyVaultName="$keyVaultName" `
        keyVaultResourceGroup="$keyVaultResourceGroup" `
        keyVaultSecretName="$keyVaultSecretName" `
        bootstrapRepoUrl="$bootstrapRepoUrl" `
        bootstrapCommitSha="$bootstrapCommitSha" `
    --output none

if ($LASTEXITCODE -ne 0) {
    throw "Bicep bootstrap deployment failed."
}

Write-Host "Bicep deployment succeeded."

# Verify VM infrastructure
az vm show `
    --resource-group $resourceGroup `
    --name ecommerce-agent-vm `
    --show-details `
    --query "{Name:name,PowerState:powerState,ProvisioningState:provisioningState}" `
    -o table

if ($LASTEXITCODE -ne 0) {
    throw "VM verification failed."
}

$vmState = az vm show `
    --resource-group $resourceGroup `
    --name ecommerce-agent-vm `
    --show-details `
    --query "{Power:powerState,Provisioning:provisioningState}" `
    -o json | ConvertFrom-Json

if ($LASTEXITCODE -ne 0 -or
    $vmState.Power -ne "VM running" -or
    $vmState.Provisioning -ne "Succeeded") {
    throw "VM is not running or provisioning did not succeed."
}

Write-Host "VM provisioning check completed."

# Verify cloud-init, Ansible and agent service

Write-Host "Checking Linux agent bootstrap..."

$maxAttempts = 20
$bootstrapComplete = $false

for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {

    $result = az vm run-command invoke `
        --resource-group $resourceGroup `
        --name ecommerce-agent-vm `
        --command-id RunShellScript `
        --scripts "cloud-init status --long" `
        --query "value[0].message" `
        -o tsv

    if ($LASTEXITCODE -ne 0) {
        throw "Unable to check cloud-init status."
    }

    if ($result -match '(?m)^status:\s*error') {
        throw "Cloud-init failed. Check /var/log/cloud-init-output.log."
    }

    if ($result -match '(?m)^status:\s*done' -and
        $result -match '(?m)^errors:\s*\[\]') {

        $bootstrapComplete = $true
        break
    }

    Write-Host "Bootstrap still running. Checking again..."
    Start-Sleep -Seconds 15
}

if (-not $bootstrapComplete) {
    throw "Bootstrap did not complete within the verification window."
}

Write-Host "Cloud-init completed successfully."

# Verify PowerShell Core installation

$pwshCheck = az vm run-command invoke `
    --resource-group $resourceGroup `
    --name ecommerce-agent-vm `
    --command-id RunShellScript `
    --scripts "command -v pwsh && pwsh --version" `
    --query "value[0].message" `
    -o tsv

$pwshExitCode = $LASTEXITCODE
$pwshOutput = $pwshCheck -join "`n"

if ($pwshExitCode -ne 0 -or
    $pwshOutput -notmatch '(?m)^PowerShell\s+\d+\.\d+') {
    throw "PowerShell Core verification failed. Output: $pwshOutput"
}

Write-Host "PowerShell Core verified successfully."


# Verify agent configuration and systemd service
$agentCheckScript = @'
#!/bin/bash
set -eu

test -f /opt/azdo-agent/.agent
test -f /opt/azdo-agent/.service

service_name=$(cat /opt/azdo-agent/.service)
systemctl is-active --quiet "$service_name"

echo "AGENT_SERVICE_ACTIVE"
'@

# Pass the multiline shell script to Azure CLI through a temporary file.
$agentCheckFile = Join-Path ([System.IO.Path]::GetTempPath()) `
    "ecommerce-agent-check-$([guid]::NewGuid().ToString('N')).sh"

try {
    # Write UTF-8 without BOM for Linux shell compatibility.
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText(
        $agentCheckFile,
        ($agentCheckScript -replace "`r`n", "`n"),
        $utf8NoBom
    )

    $agentCheckJson = az vm run-command invoke `
        --resource-group $resourceGroup `
        --name ecommerce-agent-vm `
        --command-id RunShellScript `
        --scripts "@$agentCheckFile" `
        --output json

    $agentCheckExitCode = $LASTEXITCODE
}
finally {
    Remove-Item -LiteralPath $agentCheckFile `
        -Force -ErrorAction SilentlyContinue
}

if ($agentCheckExitCode -ne 0) {
    throw "Azure VM Run Command failed. Azure CLI exit code: $agentCheckExitCode"
}

$agentCheckResponse = (
    $agentCheckJson -join "`n"
) | ConvertFrom-Json

$agentCheckStatus = $agentCheckResponse.value[0]

if ($agentCheckStatus.code -ne "ProvisioningState/succeeded" -or
    $agentCheckStatus.message -notmatch "AGENT_SERVICE_ACTIVE") {
    throw "Azure DevOps agent configuration or systemd service verification failed. Status: $($agentCheckStatus.code). Output: $($agentCheckStatus.message)"
}

Write-Host "Azure DevOps agent service is active."
Write-Host "Bootstrap verification completed."

Write-Host "Checking Azure DevOps agent availability..."

Wait-AzureDevOpsAgentOnline

Write-Host "Starting E-Commerce master pipeline..."

$masterPipelineName = 'ecommerce-master-deployment'
$masterRunId = Invoke-EcommercePipeline `
    -PipelineName $masterPipelineName `
    -Branch $branch `
    -CommitSha $bootstrapCommitSha

Write-Host "Monitoring E-Commerce master pipeline..."

$masterRun = Wait-EcommercePipeline `
    -PipelineName $masterPipelineName -RunId $masterRunId
if ($masterRun.result -ne 'succeeded') {
    throw "Master pipeline run $masterRunId completed with result: $($masterRun.result)"
}
Write-Host 'Master pipeline completed successfully.' -ForegroundColor Green


# Post-deployment: discover and display the Robot Shop URL.
# URL discovery is informational and must not invalidate
# an otherwise successful master pipeline deployment.

Write-Host "`n===============================================" -ForegroundColor Green
Write-Host " E-Commerce v1.4.3 - Application Deployed" -ForegroundColor Green
Write-Host "===============================================" -ForegroundColor Green

Write-Host "`nApplication endpoint discovery:"
Write-Host "  Prerequisites: kubectl, kubelogin and Azure CLI."
Write-Host "  Your signed-in Azure identity must have AKS access."
Write-Host "  These are not required to open the public URL."

$tempKubeconfig = Join-Path ([System.IO.Path]::GetTempPath()) `
    "ecommerce-kubeconfig-$([guid]::NewGuid().ToString('N'))"

try {
    foreach ($tool in @('kubectl', 'kubelogin')) {
        if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) {
            throw "$tool is not installed or is unavailable in PATH."
        }
    }

    # Use an isolated kubeconfig without modifying the user's default.
    az aks get-credentials `
        --resource-group e-commerce-app `
        --name ecommerce-aks `
        --file $tempKubeconfig `
        --overwrite-existing `
        --only-show-errors | Out-Null

    if ($LASTEXITCODE -ne 0) {
        throw "Unable to retrieve AKS credentials."
    }

    kubelogin convert-kubeconfig `
        -l azurecli `
        --kubeconfig $tempKubeconfig

    if ($LASTEXITCODE -ne 0) {
        throw "Kubeconfig authentication conversion failed."
    }

    $serviceJson = kubectl `
        --kubeconfig $tempKubeconfig `
        --namespace robot-shop `
        get service web `
        --output json

    if ($LASTEXITCODE -ne 0) {
        throw "Unable to query Robot Shop web service."
    }

    $service = ($serviceJson -join "`n") | ConvertFrom-Json

    if ($service.spec.type -ne 'LoadBalancer') {
        throw "Robot Shop web service is not a LoadBalancer."
    }

    $ingress = $service.status.loadBalancer.ingress |
        Select-Object -First 1

    $endpoint = if ($ingress.ip) {
        $ingress.ip
    } else {
        $ingress.hostname
    }

    $port = $service.spec.ports |
        Select-Object -First 1 -ExpandProperty port

    if ([string]::IsNullOrWhiteSpace($endpoint) -or -not $port) {
        throw "LoadBalancer endpoint is not yet available."
    }

    $applicationUrl = "http://${endpoint}:${port}"

    Write-Host "`n-----------------------------------------------" -ForegroundColor Green
    Write-Host " ROBOT SHOP APPLICATION" -ForegroundColor Green
    Write-Host "-----------------------------------------------"
    Write-Host "Please click the link below to launch the application:"
    Write-Host ""
    Write-Host $applicationUrl -ForegroundColor Cyan
    Write-Host "-----------------------------------------------"
}
catch {
    Write-Warning "Deployment succeeded, but automatic URL discovery failed."
    Write-Warning $_.Exception.Message
    Write-Host "After configuring AKS access, use:"
    Write-Host "  kubectl get svc web -n robot-shop"
    Write-Host "Use the EXTERNAL-IP and service PORT to open Robot Shop."
}
finally {
    if (Test-Path -LiteralPath $tempKubeconfig) {
        Remove-Item -LiteralPath $tempKubeconfig `
            -Force -ErrorAction SilentlyContinue
    }
}

# Show the Managed Grafana endpoint even when Robot Shop URL discovery failed.
# Dashboard operations use the local Azure CLI session (Entra group member),
# not the Azure DevOps deployment service principal.
Write-Host "`nAZURE MANAGED GRAFANA" -ForegroundColor Green
$grafanaUrl = & az grafana show `
    --resource-group e-commerce-app `
    --name grafana-ecommerce-aks `
    --query 'properties.endpoint' -o tsv
$grafanaLookupExit = $LASTEXITCODE
if ($grafanaLookupExit -ne 0 -or [string]::IsNullOrWhiteSpace(($grafanaUrl -join '').Trim())) {
    throw 'Infrastructure deployed, but Grafana endpoint lookup failed.'
}
Write-Host (($grafanaUrl -join '').Trim()) -ForegroundColor Cyan

# Import the source-controlled Grafana dashboard directly.
$dashboardPath = Join-Path $repoRoot `
    'docs/grafana/ecommerce-aks-workload-dashboard.json'

if (-not (Test-Path -LiteralPath $dashboardPath)) {
    throw "Dashboard export is missing: $dashboardPath"
}

$dashboard = Get-Content -LiteralPath $dashboardPath `
    -Raw -Encoding UTF8 | ConvertFrom-Json

if (@($dashboard.panels).Count -ne 4 -or
    [string]::IsNullOrWhiteSpace($dashboard.uid)) {
    throw 'Dashboard export must contain exactly four panels and a stable UID.'
}

Write-Host 'Importing the four-panel Grafana dashboard...'

& az grafana dashboard import `
    --resource-group e-commerce-app `
    --name grafana-ecommerce-aks `
    --definition $dashboardPath --overwrite true -o json

if ($LASTEXITCODE -ne 0) {
    throw 'Grafana dashboard import failed.'
}

# Verify the imported dashboard.
$importedJson = & az grafana dashboard show `
    --resource-group e-commerce-app `
    --name grafana-ecommerce-aks `
    --dashboard $dashboard.uid -o json

if ($LASTEXITCODE -ne 0) {
    throw 'Grafana dashboard import could not be verified.'
}

$imported = ($importedJson -join "`n") | ConvertFrom-Json

$verifiedDashboard = if ($imported.dashboard) {
    $imported.dashboard
} else {
    $imported
}

if (@($verifiedDashboard.panels).Count -ne 4 -or
    $verifiedDashboard.uid -ne $dashboard.uid) {
    throw 'Imported Grafana dashboard UID or panel count does not match the source-controlled export.'
}

Write-Host "Grafana dashboard imported successfully: 4 panels verified (UID: $($dashboard.uid))." -ForegroundColor Green

# Import the separate reliability dashboard using the existing Azure Monitor data source.
# Only the workspace resource ID is resolved; no need to reserialize the dashboard JSON.
$reliabilityDashboardPath = Join-Path $repoRoot `
    'docs/grafana/ecommerce-aks-reliability-dashboard.json'

if (-not (Test-Path -LiteralPath $reliabilityDashboardPath)) {
    throw "Reliability dashboard export is missing: $reliabilityDashboardPath"
}

$workspaceIdOutput = & az monitor log-analytics workspace show `
    --resource-group e-commerce-app --workspace-name law-ecommerce-aks `
    --query id -o tsv
$workspaceLookupExit = $LASTEXITCODE
$workspaceResourceId = ($workspaceIdOutput -join '').Trim()
if ($workspaceLookupExit -ne 0 -or
    $workspaceResourceId -notmatch '^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\.OperationalInsights/workspaces/[^/]+$') {
    throw 'Could not resolve the Log Analytics workspace resource ID for the reliability dashboard.'
}

$reliabilityJson = Get-Content -LiteralPath $reliabilityDashboardPath -Raw -Encoding UTF8
$workspaceToken = '__LOG_ANALYTICS_RESOURCE_ID__'
if (-not $reliabilityJson.Contains($workspaceToken)) {
    throw 'Reliability dashboard export is missing the workspace resource ID placeholder.'
}
$resolvedReliabilityJson = $reliabilityJson.Replace($workspaceToken, $workspaceResourceId)
$reliabilityDashboard = $resolvedReliabilityJson | ConvertFrom-Json
if ($reliabilityDashboard.uid -ne 'ecommerce-aks-reliability' -or
    @($reliabilityDashboard.panels).Count -ne 8) {
    throw 'Reliability dashboard export must contain eight panels and the expected stable UID.'
}
foreach ($panel in $reliabilityDashboard.panels) {
    if ($panel.datasource.uid -ne 'azure-monitor-oob' -or
        @($panel.targets).Count -ne 1 -or
        $panel.targets[0].datasource.uid -ne 'azure-monitor-oob' -or
        $panel.targets[0].queryType -ne 'Azure Log Analytics' -or
        @($panel.targets[0].azureLogAnalytics.resources).Count -ne 1 -or
        $panel.targets[0].azureLogAnalytics.resources[0] -ne $workspaceResourceId) {
        throw "Invalid Azure Monitor query configuration for reliability panel: $($panel.title)"
    }
}

$reliabilityTempPath = Join-Path ([System.IO.Path]::GetTempPath()) `
    "ecommerce-reliability-$([guid]::NewGuid().ToString('N')).json"

try {
    [System.IO.File]::WriteAllText($reliabilityTempPath, $resolvedReliabilityJson, [System.Text.UTF8Encoding]::new($false))
    Write-Host 'Importing the eight-panel Grafana reliability dashboard...'
    & az grafana dashboard import `
        --resource-group e-commerce-app --name grafana-ecommerce-aks `
        --definition $reliabilityTempPath --overwrite true -o json
    if ($LASTEXITCODE -ne 0) {
        throw 'Grafana reliability dashboard import failed.'
    }

    $reliabilityImportedJson = & az grafana dashboard show `
        --resource-group e-commerce-app --name grafana-ecommerce-aks `
        --dashboard $reliabilityDashboard.uid -o json
    if ($LASTEXITCODE -ne 0) {
        throw 'Grafana reliability dashboard import could not be verified.'
    }

    $reliabilityImported = ($reliabilityImportedJson -join "`n") | ConvertFrom-Json
    $verifiedReliability = if ($reliabilityImported.dashboard) {
        $reliabilityImported.dashboard
    } else {
        $reliabilityImported
    }
    if ($verifiedReliability.uid -ne $reliabilityDashboard.uid -or
        @($verifiedReliability.panels).Count -ne 8) {
        throw 'Imported reliability dashboard UID or panel count does not match the source-controlled export.'
    }
    Write-Host "Grafana reliability dashboard imported successfully: 8 panels verified (UID: $($reliabilityDashboard.uid))." -ForegroundColor Green
}
finally {
    Remove-Item -LiteralPath $reliabilityTempPath -Force -ErrorAction SilentlyContinue
}

# Mode A - Optional performance validation after deployment and Grafana import.
# Mode B remains available directly in Azure DevOps against existing infrastructure.
$performanceError = $null
$performanceRunId = $null
$performanceRunUrl = $null
$testResults = @(
    foreach ($testType in $testTypes) {
        [pscustomobject]@{
            TestType = $testType
            Status   = if ($requestedTests -contains $testType) { 'NOT RUN' } else { 'NOT REQUESTED' }
        }
    }
)

if ($requestedTests.Count -eq 0) {
    Write-Host "`nPerformance testing not requested. No performance pipeline will be queued."
}
else {
    Write-Host "`nSelected performance tests: $($requestedTests -join ', ')"

    # Explicitly pass all four flags to the single multi-job pipeline run.
    $parameterNames = @{
        smoke  = 'runSmoke'
        load   = 'runLoad'
        stress = 'runStress'
        spike  = 'runSpike'
    }
    $pipelineParameters = @(
        foreach ($testType in $testTypes) {
            $enabled = ($requestedTests -contains $testType).ToString().ToLowerInvariant()
            "$($parameterNames[$testType])=$enabled"
        }
    )

    try {
        foreach ($testResult in $testResults) {
            if ($requestedTests -contains $testResult.TestType) {
                $testResult.Status = 'NOT VERIFIED'
            }
        }

        $performanceRunId = Invoke-EcommercePipeline `
            -PipelineName $PerformancePipelineName `
            -Branch $branch `
            -CommitSha $bootstrapCommitSha `
            -PipelineParameters $pipelineParameters

        $performanceRunUrl = "$azdoOrgUrl/e-commerce-app/_build/results?buildId=$performanceRunId"
        Write-Host "Performance pipeline: $performanceRunUrl" -ForegroundColor Cyan

        # All four jobs can run in one pipeline; allow for sequential job timeouts.
        $performanceRun = Wait-EcommercePipeline `
            -PipelineName $PerformancePipelineName `
            -RunId $performanceRunId `
            -TimeoutMinutes 90

        if ($performanceRun.result -ne 'succeeded') {
            throw "Performance pipeline run $performanceRunId completed with result: $($performanceRun.result)."
        }

        # Each selected job validates both reports and publishes its own artifact.
        # Selected jobs are chained and cannot run after an unsuccessful dependency.
        foreach ($testResult in $testResults) {
            if ($requestedTests -contains $testResult.TestType) {
                $testResult.Status = 'PASSED'
            }
        }
    }
    catch {
        $performanceError = $_
        Write-Warning "Infrastructure remains deployed. Performance testing did not complete successfully: $($_.Exception.Message)"

        # Best-effort per-job diagnostics for unsuccessful/unknown pipeline runs.
        # Do not guess outcomes from published artifacts: failed tests can publish reports.
        if ($performanceRunId) {
            try {
                $timelineJson = & az devops invoke `
                    --organization $azdoOrgUrl `
                    --area build --resource timeline `
                    --route-parameters "project=e-commerce-app" "buildId=$performanceRunId" `
                    --http-method GET --api-version 7.1 -o json

                if ($LASTEXITCODE -ne 0) {
                    throw 'Unable to retrieve the job timeline.'
                }

                $timeline = ($timelineJson -join "`n") | ConvertFrom-Json
                foreach ($testResult in $testResults) {
                    if ($requestedTests -notcontains $testResult.TestType) { continue }

                    $jobName = "$($testResult.TestType.Substring(0,1).ToUpperInvariant())$($testResult.TestType.Substring(1))Test"
                    $displayName = "k6 $($testResult.TestType) test"
                    $job = $timeline.records |
                        Where-Object {
                            $_.type -eq 'Job' -and
                            ($_.name -eq $displayName -or $_.name -eq $jobName -or $_.identifier -eq $jobName)
                        } |
                        Sort-Object attempt -Descending |
                        Select-Object -First 1

                    if ($job -and $job.state -eq 'completed') {
                        $testResult.Status = switch ($job.result) {
                            'succeeded' { 'PASSED' }
                            'skipped'   { 'NOT RUN (dependency skipped or failed)' }
                            'failed'    { 'NOT PASSED (job failed)' }
                            'canceled'  { 'NOT PASSED (job canceled)' }
                            default     { "NOT VERIFIED (job result: $($job.result))" }
                        }
                    }
                }
            }
            catch {
                Write-Warning "Individual job outcomes could not be retrieved. Inspect the pipeline run directly: $performanceRunUrl"
            }
        }
    }
}

$executionTimer.Stop()
$passedCount = @($testResults | Where-Object { $_.Status -eq 'PASSED' }).Count

Write-Host "`n==============================================="
Write-Host " E-Commerce v1.4.3 - Workflow Summary"
Write-Host "==============================================="
Write-Host 'Infrastructure and application : PASSED' -ForegroundColor Green
Write-Host 'Grafana workload dashboard    : VERIFIED (UID and 4 panels)' -ForegroundColor Green
Write-Host 'Grafana reliability dashboard : VERIFIED (UID and 8 panels)' -ForegroundColor Green
Write-Host "Performance test selection     : $($selection -join ', ')"

if ($performanceRunUrl) {
    Write-Host "Performance pipeline run       : $performanceRunUrl" -ForegroundColor Cyan
}

foreach ($testResult in $testResults) {
    $performanceColor = if ($testResult.Status -eq 'PASSED') {
        'Green'
    }
    elseif ($testResult.Status -eq 'NOT REQUESTED' -or $testResult.Status -like 'NOT RUN*') {
        'Yellow'
    }
    else {
        'Red'
    }

    $label = "k6 $($testResult.TestType) test"
    Write-Host ("{0,-31}: {1}" -f $label, $testResult.Status) -ForegroundColor $performanceColor

    if ($performanceRunUrl -and $requestedTests -contains $testResult.TestType) {
        Write-Host "  Results artifact (if published): k6-$($testResult.TestType)-results"
        if ($testResult.Status -eq 'PASSED') {
            Write-Host "  Expected reports: $($testResult.TestType)-test-results.txt, $($testResult.TestType)-test-results.json"
        }
    }
}

Write-Host "Selected tests passed          : $passedCount/$($requestedTests.Count)"
Write-Host "Expected files from passed runs: $($passedCount * 2)"
Write-Host "Total elapsed time             : $($executionTimer.Elapsed.ToString('hh\:mm\:ss'))"
Write-Host "==============================================="

if ($performanceError) {
    throw $performanceError
}

if ($requestedTests.Count -eq 0) {
    Write-Host 'Deployment completed successfully; no performance tests were requested.' -ForegroundColor Green
}
else {
    Write-Host 'End-to-end deployment and all selected performance tests completed successfully.' -ForegroundColor Green
}

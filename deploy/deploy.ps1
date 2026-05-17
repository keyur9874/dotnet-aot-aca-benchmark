<#
.SYNOPSIS
    Deploys both APIs (Standard JIT + Native AOT) to Azure Container Apps
    with scale-to-zero configured, so you can measure cold-start differences.

.PARAMETER ResourceGroup
    Azure resource group name. Created if it does not exist. Default: KEYUR-AOT-TEST

.PARAMETER Location
    Azure region. Default: eastus

.PARAMETER AcrName
    Azure Container Registry name. Must be globally unique (lowercase, 5-50 chars).

.PARAMETER Subscription
    Azure subscription name or ID to use. Run 'az account list' to see all.
    If omitted, uses whichever subscription is currently active.

.PARAMETER AppInsightsConnectionString
    Your Application Insights connection string.
    Format: "InstrumentationKey=xxx;IngestionEndpoint=https://..."

.PARAMETER SkipBuild
    Skip the Docker image build/push step (use existing images in ACR).

.EXAMPLE
    az account list --output table

    .\deploy\deploy.ps1 -AcrName "keyuraotvsjit" -Subscription "MPN - Keyur Asodariya" -AppInsightsConnectionString "InstrumentationKey=..."
#>

param(
    [string] $ResourceGroup                 = "KEYUR-AOT-TEST",
    [Parameter(Mandatory)] [string] $AcrName,
    [string] $Location                      = "centralindia",
    [string] $Subscription                  = "",
    [string] $AppInsightsConnectionString   = "",
    [switch] $SkipBuild
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# -- constants ----------------------------------------------------------------
$AcaEnvName    = "aca-env-aot-comparison"
$LogWorkspace  = "law-aot-comparison"
$StandardApp   = "aca-standard-api"
$AotApp        = "aca-aot-api"
$StandardImage = "standard-api:latest"
$AotImage      = "aot-api:latest"

$RepoRoot     = Split-Path $PSScriptRoot -Parent
$StandardCtx  = Join-Path $RepoRoot "ACA-API\WebApplication1"
$AotCtx       = Join-Path $RepoRoot "ACA-AOT-API\WebApplication1"

# -- helpers ------------------------------------------------------------------
function Step([string]$msg) {
    Write-Host ""
    Write-Host ">> $msg" -ForegroundColor Cyan
}

function Done([string]$msg) { Write-Host "   [OK] $msg" -ForegroundColor Green }

# -- pre-flight ---------------------------------------------------------------
Step "Checking Azure CLI login"
$account = az account show 2>$null | ConvertFrom-Json
if (-not $account) { throw "Not logged in. Run: az login" }
Done "Logged in as $($account.user.name)"

# -- subscription selection ---------------------------------------------------
if ($Subscription) {
    Step "Switching to subscription: $Subscription"
    az account set --subscription $Subscription
    $account = az account show | ConvertFrom-Json
    Done "Active subscription: $($account.name) ($($account.id))"
} else {
    Write-Host "   Using current subscription: $($account.name) ($($account.id))" -ForegroundColor Yellow
    Write-Host "   (Pass -Subscription to switch. Run 'az account list --output table' to see all.)" -ForegroundColor DarkGray
}

# -- resource group -----------------------------------------------------------
Step "Ensuring resource group: $ResourceGroup ($Location)"
az group create --name $ResourceGroup --location $Location --output none
Done "Resource group ready"

# -- container registry -------------------------------------------------------
Step "Ensuring Azure Container Registry: $AcrName"
az acr create `
    --resource-group $ResourceGroup `
    --name $AcrName `
    --sku Basic `
    --admin-enabled true `
    --output none 2>$null
Done "ACR ready"

# -- build and push images (cloud build - no local Docker required) -----------
if (-not $SkipBuild) {
    Step "Building Standard API image in ACR (cloud build)"
    Write-Host "   This uses az acr build - runs on Linux in Azure, no local Docker needed."
    az acr build `
        --registry $AcrName `
        --image $StandardImage `
        --file "$StandardCtx\Dockerfile" `
        $StandardCtx
    Done "Standard API image pushed"

    Step "Building Native AOT image in ACR (cloud build - includes clang install, ~8-12 min)"
    Write-Host "   AOT compile is slow; clang is installed inside the build container."
    az acr build `
        --registry $AcrName `
        --image $AotImage `
        --file "$AotCtx\Dockerfile" `
        $AotCtx
    Done "AOT API image pushed"
} else {
    Write-Host "   SkipBuild flag set - using existing images in $AcrName." -ForegroundColor Yellow
}

# -- log analytics workspace (required by ACA environment) -------------------
Step "Ensuring Log Analytics Workspace: $LogWorkspace"
$lawExists = $null
try { $lawExists = az monitor log-analytics workspace show --resource-group $ResourceGroup --workspace-name $LogWorkspace 2>$null } catch {}
if (-not $lawExists -or $LASTEXITCODE -ne 0) {
    az monitor log-analytics workspace create `
        --resource-group $ResourceGroup `
        --workspace-name $LogWorkspace `
        --location $Location `
        --output none
}
$lawId  = az monitor log-analytics workspace show `
    --resource-group $ResourceGroup --workspace-name $LogWorkspace `
    --query customerId -o tsv
$lawKey = az monitor log-analytics workspace get-shared-keys `
    --resource-group $ResourceGroup --workspace-name $LogWorkspace `
    --query primarySharedKey -o tsv
Done "Log Analytics Workspace ready"

# -- ACA environment ----------------------------------------------------------
Step "Ensuring ACA Environment: $AcaEnvName"
$envExists = $null
try { $envExists = az containerapp env show --resource-group $ResourceGroup --name $AcaEnvName 2>$null } catch {}
if (-not $envExists -or $LASTEXITCODE -ne 0) {
    az containerapp env create `
        --resource-group $ResourceGroup `
        --name $AcaEnvName `
        --location $Location `
        --logs-workspace-id $lawId `
        --logs-workspace-key $lawKey `
        --output none
}
Done "ACA Environment ready"

# -- ACR credentials ----------------------------------------------------------
$acrLoginServer = az acr show --name $AcrName --query loginServer -o tsv
$acrUser        = az acr credential show --name $AcrName --query username -o tsv
$acrPass        = az acr credential show --name $AcrName --query "passwords[0].value" -o tsv

# -- shared env-var list ------------------------------------------------------
$commonEnv = @(
    "ASPNETCORE_HTTP_PORTS=8080"
)
if ($AppInsightsConnectionString) {
    $commonEnv += "ApplicationInsights__ConnectionString=$AppInsightsConnectionString"
}

# -- deploy Standard API ------------------------------------------------------
Step "Deploying Standard API container app: $StandardApp"
$stdExists = $null
try { $stdExists = az containerapp show --resource-group $ResourceGroup --name $StandardApp 2>$null } catch {}
if ($stdExists -and $LASTEXITCODE -eq 0) {
    az containerapp update `
        --resource-group $ResourceGroup `
        --name $StandardApp `
        --image "$acrLoginServer/$StandardImage" `
        --replace-env-vars $commonEnv `
        --output none
} else {
    az containerapp create `
        --resource-group $ResourceGroup `
        --name $StandardApp `
        --environment $AcaEnvName `
        --image "$acrLoginServer/$StandardImage" `
        --registry-server $acrLoginServer `
        --registry-username $acrUser `
        --registry-password $acrPass `
        --target-port 8080 `
        --ingress external `
        --min-replicas 0 `
        --max-replicas 10 `
        --scale-rule-name http-rule `
        --scale-rule-type http `
        --scale-rule-http-concurrency 10 `
        --env-vars $commonEnv `
        --cpu 0.5 --memory 1Gi `
        --output none
}
$standardUrl = az containerapp show `
    --resource-group $ResourceGroup --name $StandardApp `
    --query "properties.configuration.ingress.fqdn" -o tsv
Done "Standard API --> https://$standardUrl"

# -- deploy AOT API -----------------------------------------------------------
Step "Deploying Native AOT API container app: $AotApp"
$aotExists = $null
try { $aotExists = az containerapp show --resource-group $ResourceGroup --name $AotApp 2>$null } catch {}
if ($aotExists -and $LASTEXITCODE -eq 0) {
    az containerapp update `
        --resource-group $ResourceGroup `
        --name $AotApp `
        --image "$acrLoginServer/$AotImage" `
        --replace-env-vars $commonEnv `
        --output none
} else {
    az containerapp create `
        --resource-group $ResourceGroup `
        --name $AotApp `
        --environment $AcaEnvName `
        --image "$acrLoginServer/$AotImage" `
        --registry-server $acrLoginServer `
        --registry-username $acrUser `
        --registry-password $acrPass `
        --target-port 8080 `
        --ingress external `
        --min-replicas 0 `
        --max-replicas 10 `
        --scale-rule-name http-rule `
        --scale-rule-type http `
        --scale-rule-http-concurrency 10 `
        --env-vars $commonEnv `
        --cpu 0.5 --memory 1Gi `
        --output none
}
$aotUrl = az containerapp show `
    --resource-group $ResourceGroup --name $AotApp `
    --query "properties.configuration.ingress.fqdn" -o tsv
Done "AOT API --> https://$aotUrl"

# -- summary ------------------------------------------------------------------
Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host "                  Deployment Complete" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""
Write-Host "  Standard API : https://$standardUrl"
Write-Host "  AOT API      : https://$aotUrl"
Write-Host ""
Write-Host "  Both apps have min-replicas=0 (scale-to-zero enabled)."
Write-Host "  After ~5 min of inactivity, replicas drop to 0."
Write-Host ""
Write-Host "  Run the cold-start test:"
Write-Host "  .\deploy\cold-start-test.ps1 -Iterations 5"
Write-Host ""

# -- save URLs for the test script --------------------------------------------
@{
    ResourceGroup = $ResourceGroup
    StandardApp   = $StandardApp
    AotApp        = $AotApp
    StandardUrl   = "https://$standardUrl"
    AotUrl        = "https://$aotUrl"
} | ConvertTo-Json | Out-File (Join-Path $PSScriptRoot "deployment-output.json") -Encoding utf8
Write-Host "  (URLs saved to deploy\deployment-output.json for the cold-start test script)" -ForegroundColor DarkGray
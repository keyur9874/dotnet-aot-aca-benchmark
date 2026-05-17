<#
.SYNOPSIS
    Forces both Container Apps to scale to zero, then measures cold-start
    (time-to-first-200) for each API over N iterations.

    Cold start = time from HTTP request until the first successful response,
    covering: container image pull (if uncached) + container start + .NET init.

.PARAMETER ResourceGroup
    Azure resource group where the Container Apps are deployed.

.PARAMETER StandardAppName
    Container App name for the Standard JIT API.

.PARAMETER AotAppName
    Container App name for the Native AOT API.

.PARAMETER StandardUrl
    Public HTTPS URL of the Standard API.

.PARAMETER AotUrl
    Public HTTPS URL of the AOT API.

.PARAMETER Iterations
    Number of cold-start measurements to take. Default: 5

.PARAMETER WarmupSeconds
    Seconds to wait after forcing scale-to-zero before firing the cold-start request.
    Default: 90

.EXAMPLE
    # Auto-read URLs from deployment-output.json:
    .\deploy\cold-start-test.ps1 -Iterations 5

    # Or pass everything explicitly:
    .\deploy\cold-start-test.ps1 `
        -ResourceGroup "KEYUR-AOT-TEST" `
        -StandardUrl "https://aca-standard-api.xyz.centralindia.azurecontainerapps.io" `
        -AotUrl      "https://aca-aot-api.xyz.centralindia.azurecontainerapps.io" `
        -Iterations 5
#>

param(
    [string] $ResourceGroup     = "",
    [string] $StandardAppName   = "",
    [string] $AotAppName        = "",
    [string] $StandardUrl       = "",
    [string] $AotUrl            = "",
    [int]    $Iterations        = 5,
    [int]    $WarmupSeconds     = 420
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# -- load deployment-output.json if params are missing -----------------------
$outputFile = Join-Path $PSScriptRoot "deployment-output.json"
if (Test-Path $outputFile) {
    $saved = Get-Content $outputFile | ConvertFrom-Json
    if (-not $ResourceGroup)   { $ResourceGroup   = $saved.ResourceGroup }
    if (-not $StandardAppName) { $StandardAppName = $saved.StandardApp }
    if (-not $AotAppName)      { $AotAppName      = $saved.AotApp }
    if (-not $StandardUrl)     { $StandardUrl     = $saved.StandardUrl }
    if (-not $AotUrl)          { $AotUrl          = $saved.AotUrl }
}

if (-not $ResourceGroup -or -not $StandardUrl -or -not $AotUrl) {
    throw "Missing parameters. Either pass -ResourceGroup/-StandardUrl/-AotUrl or run deploy.ps1 first."
}

$CsvFile = Join-Path $PSScriptRoot "cold-start-$(Get-Date -Format 'yyyyMMdd-HHmmss').csv"
"Iteration,API,ColdStartMs,StartupMs,HttpStatus,Error" | Out-File $CsvFile -Encoding utf8

Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "           Cold-Start Comparison Test" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Standard API : $StandardUrl"  -ForegroundColor Yellow
Write-Host "  AOT API      : $AotUrl"       -ForegroundColor Green
Write-Host "  Iterations   : $Iterations"
Write-Host "  Cooldown     : $WarmupSeconds s between iterations"
Write-Host "  CSV output   : $CsvFile"
Write-Host ""

# -- helpers ------------------------------------------------------------------
function Get-ReplicaCount([string]$AppName) {
    $replicas = $null
    try {
        $replicas = az containerapp replica list `
            --resource-group $ResourceGroup `
            --name $AppName `
            2>$null | ConvertFrom-Json
    } catch {}
    return ($replicas | Measure-Object).Count
}

function Has-ActiveRevision([string]$AppName) {
    $active = $null
    try {
        $active = az containerapp revision list `
            --resource-group $ResourceGroup `
            --name $AppName `
            --query "[?properties.active].name" -o tsv 2>$null
    } catch {}
    return ($null -ne $active -and $active -ne "")
}

function Wait-ForCold([string]$StdApp, [string]$AotApp, [int]$MaxWaitSec = 480) {
    # First verify revisions are active - if not, 0 replicas means inactive (404), not cold
    if (-not (Has-ActiveRevision $StdApp) -or -not (Has-ActiveRevision $AotApp)) {
        Write-Warning "  One or both revisions are INACTIVE (not scaled-to-zero). Run:"
        Write-Warning "    az containerapp revision list -g $ResourceGroup -n $StdApp --output table"
        Write-Warning "    az containerapp revision activate -g $ResourceGroup -n $StdApp --revision <name>"
        return $false
    }

    Write-Host "  Waiting for both apps to scale to 0 replicas (max ${MaxWaitSec}s)..." -ForegroundColor DarkGray
    $waited = 0
    do {
        Start-Sleep -Seconds 15
        $waited += 15
        $s = Get-ReplicaCount $StdApp
        $a = Get-ReplicaCount $AotApp
        Write-Host "      ${waited}s - Standard: $s replica(s) | AOT: $a replica(s)" -ForegroundColor DarkGray
        if ($s -eq 0 -and $a -eq 0) { return $true }
    } while ($waited -lt $MaxWaitSec)
    return $false
}

function Measure-ColdStart([string]$Url) {
    $result = [ordered]@{ ColdStartMs = 0; StartupMs = 0; Status = 0; Error = "" }
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $timeoutSec = 120
        $resp = Invoke-WebRequest -Uri "$Url/metrics" `
            -TimeoutSec $timeoutSec -UseBasicParsing -ErrorAction Stop
        $sw.Stop()
        $result.ColdStartMs = [math]::Round($sw.Elapsed.TotalMilliseconds, 0)
        $result.Status      = $resp.StatusCode
        $body = $resp.Content | ConvertFrom-Json
        $result.StartupMs   = $body.startupMs
    } catch {
        $sw.Stop()
        $result.ColdStartMs = [math]::Round($sw.Elapsed.TotalMilliseconds, 0)
        $result.Error       = $_.Exception.Message
        $result.Status      = 0
    }
    return $result
}

# -- tracking -----------------------------------------------------------------
$coldStarts = @{
    Standard = [System.Collections.Generic.List[double]]::new()
    AOT      = [System.Collections.Generic.List[double]]::new()
}

# -- main iteration loop ------------------------------------------------------
for ($i = 1; $i -le $Iterations; $i++) {
    Write-Host ""
    Write-Host "--- Iteration $i / $Iterations ---" -ForegroundColor DarkCyan

    # Wait for both apps to reach 0 replicas naturally (ACA scales down after ~5 min of no traffic)
    $cold = Wait-ForCold $StandardAppName $AotAppName -MaxWaitSec $WarmupSeconds
    if (-not $cold) {
        Write-Warning "  Apps did not reach 0 replicas within $WarmupSeconds s - skipping iteration."
        continue
    }
    Write-Host "  Both at 0 replicas - firing cold-start requests now." -ForegroundColor Green

    # Fire requests simultaneously and measure cold start
    Write-Host "  Firing cold-start requests simultaneously..."

    $stdJob = Start-Job -ScriptBlock ${function:Measure-ColdStart} -ArgumentList $StandardUrl
    $aotJob = Start-Job -ScriptBlock ${function:Measure-ColdStart} -ArgumentList $AotUrl

    $stdResult = Receive-Job $stdJob -Wait -AutoRemoveJob
    $aotResult = Receive-Job $aotJob -Wait -AutoRemoveJob

    # 5) Record results
    foreach ($entry in @(
        @{ API="Standard"; Url=$StandardUrl; R=$stdResult },
        @{ API="AOT";      Url=$AotUrl;      R=$aotResult }
    )) {
        $r = $entry.R
        "$i,$($entry.API),$($r.ColdStartMs),$($r.StartupMs),$($r.Status),$($r.Error)" |
            Add-Content $CsvFile -Encoding utf8

        if ($r.Error) {
            Write-Warning "  $($entry.API): ERROR after $($r.ColdStartMs) ms - $($r.Error)"
        } else {
            $color = if ($entry.API -eq "AOT") { "Green" } else { "Yellow" }
            Write-Host "  $($entry.API.PadRight(10)) cold start: $($r.ColdStartMs) ms (external)  |  .NET startup: $($r.StartupMs) ms (internal)  (HTTP $($r.Status))" -ForegroundColor $color
            $coldStarts[$entry.API].Add([double]$r.ColdStartMs)
        }
    }

    # Diff for this iteration
    if ($stdResult.Status -gt 0 -and $aotResult.Status -gt 0) {
        $diff = $stdResult.ColdStartMs - $aotResult.ColdStartMs
        $sign = if ($diff -gt 0) { "AOT was $diff ms FASTER" } else { "Standard was $([math]::Abs($diff)) ms faster" }
        Write-Host "  >> $sign" -ForegroundColor Cyan
    }

    if ($i -lt $Iterations) {
        Write-Host "  Apps are now warm. Waiting for natural scale-to-zero before next iteration..."
    }
}

# -- final statistics ---------------------------------------------------------
Write-Host ""
Write-Host "==================== RESULTS ====================" -ForegroundColor Cyan
Write-Host ""

foreach ($api in @("Standard", "AOT")) {
    $vals = $coldStarts[$api]
    if ($vals.Count -gt 0) {
        $avg = [math]::Round(($vals | Measure-Object -Average).Average, 0)
        $min = [math]::Round(($vals | Measure-Object -Minimum).Minimum, 0)
        $max = [math]::Round(($vals | Measure-Object -Maximum).Maximum, 0)
        $col = if ($api -eq "AOT") { "Green" } else { "Yellow" }
        Write-Host "  $($api.PadRight(10))  Avg=$avg ms  Min=$min ms  Max=$max ms  (n=$($vals.Count))" -ForegroundColor $col
    }
}

if ($coldStarts.Standard.Count -gt 0 -and $coldStarts.AOT.Count -gt 0) {
    $avgStd = ($coldStarts.Standard | Measure-Object -Average).Average
    $avgAot = ($coldStarts.AOT      | Measure-Object -Average).Average
    $saving = [math]::Round($avgStd - $avgAot, 0)
    $pct    = [math]::Round(($saving / $avgStd) * 100, 1)
    Write-Host ""
    if ($saving -gt 0) {
        Write-Host "  AOT cold start is on average $saving ms ($pct%) faster than Standard." -ForegroundColor Cyan
    } else {
        Write-Host "  Standard cold start was $([math]::Abs($saving)) ms faster (unusual - check image cache)." -ForegroundColor Yellow
    }
}

Write-Host ""
Write-Host "  CSV saved to: $CsvFile"
Write-Host ""
Write-Host "  TIP: In App Insights > Performance > filter by cloud_RoleName"
Write-Host "       to see both APIs side-by-side, including cold-start traces."
Write-Host ""
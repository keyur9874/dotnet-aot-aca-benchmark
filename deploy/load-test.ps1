<#
.SYNOPSIS
    Hammers one endpoint with N parallel requests repeatedly for 2 minutes
    and reports per-wave latency + a final summary.
    Compatible with Windows PowerShell 5.1 and PowerShell 7+.

.PARAMETER Url
    Full URL to hit (e.g. https://aca-aot-api.../WeatherForecast).
    Defaults to the AOT API from deployment-output.json.

.PARAMETER Parallelism
    Number of concurrent requests per wave.  Default: 100

.PARAMETER DurationSeconds
    How long to keep firing waves.  Default: 120  (2 minutes)

.PARAMETER TimeoutSeconds
    Per-request HTTP timeout in seconds.  Default: 30

.EXAMPLE
    # Use AOT URL from deployment-output.json:
    .\deploy\load-test.ps1

    # Use a custom URL:
    .\deploy\load-test.ps1 -Url "https://aca-standard-api.../WeatherForecast"

    # Local run:
    .\deploy\load-test.ps1 -Url "http://localhost:5000/WeatherForecast"
#>

param(
    [string] $Url             = "",
    [int]    $Parallelism     = 100,
    [int]    $DurationSeconds = 120,
    [int]    $TimeoutSeconds  = 30
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# ── resolve URL from deployment-output.json if not supplied ─────────────────
$outputFile = Join-Path $PSScriptRoot "deployment-output.json"
if (-not $Url -and (Test-Path $outputFile)) {
    $saved = Get-Content $outputFile | ConvertFrom-Json
    $Url   = "$($saved.AotUrl)/WeatherForecast"
    Write-Host "  Auto-detected AOT URL: $Url" -ForegroundColor DarkGray
}
if (-not $Url) {
    throw "Please supply -Url or run deploy.ps1 first so deployment-output.json exists."
}

$CsvFile = Join-Path $PSScriptRoot "load-test-$(Get-Date -Format 'yyyyMMdd-HHmmss').csv"
"Wave,Sent,Success,Failed,MinMs,AvgMs,MaxMs,P95Ms,WaveElapsedMs" | Out-File $CsvFile -Encoding utf8

Write-Host ""
Write-Host "================================================================" -ForegroundColor Cyan
Write-Host "           Load Test  -  $Parallelism parallel requests" -ForegroundColor Cyan
Write-Host "================================================================" -ForegroundColor Cyan
Write-Host "  URL         : $Url" -ForegroundColor Yellow
Write-Host "  Parallelism : $Parallelism requests / wave"
Write-Host "  Duration    : $DurationSeconds s"
Write-Host "  CSV output  : $CsvFile"
Write-Host ""
Write-Host "  Press Ctrl+C to stop early."
Write-Host ""

# ── scriptblock run inside each runspace ─────────────────────────────────────
$workerScript = {
    param([string]$TargetUrl, [int]$TimeoutMs)
    $sw  = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $req              = [System.Net.HttpWebRequest]::Create($TargetUrl)
        $req.Timeout      = $TimeoutMs
        $req.Method       = "GET"
        $req.ServerCertificateValidationCallback = { $true }
        $resp             = $req.GetResponse()
        $status           = [int]$resp.StatusCode
        $resp.Close()
        $sw.Stop()
        [PSCustomObject]@{ Ms = $sw.Elapsed.TotalMilliseconds; Status = $status; Success = ($status -ge 200 -and $status -lt 300) }
    } catch [System.Net.WebException] {
        $sw.Stop()
        $code = if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 }
        [PSCustomObject]@{ Ms = $sw.Elapsed.TotalMilliseconds; Status = $code; Success = $false }
    } catch {
        $sw.Stop()
        [PSCustomObject]@{ Ms = $sw.Elapsed.TotalMilliseconds; Status = 0; Success = $false }
    }
}

$timeoutMs = $TimeoutSeconds * 1000

# ── aggregates ───────────────────────────────────────────────────────────────
$totalSent    = 0
$totalSuccess = 0
$totalFailed  = 0
$allLatencies = [System.Collections.Generic.List[double]]::new()

$wave    = 0
$endTime = (Get-Date).AddSeconds($DurationSeconds)

# ── runspace pool ─────────────────────────────────────────────────────────────
$pool = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspacePool(1, $Parallelism)
$pool.Open()

try {
    while ((Get-Date) -lt $endTime) {
        $wave++
        $waveStart = [System.Diagnostics.Stopwatch]::StartNew()

        # Spin up $Parallelism runspaces in parallel
        $jobs = 1..$Parallelism | ForEach-Object {
            $ps = [System.Management.Automation.PowerShell]::Create()
            $ps.RunspacePool = $pool
            [void]$ps.AddScript($workerScript).AddArgument($Url).AddArgument($timeoutMs)
            [PSCustomObject]@{ PS = $ps; Handle = $ps.BeginInvoke() }
        }

        # Collect results
        $results = $jobs | ForEach-Object {
            $r = $_.PS.EndInvoke($_.Handle)
            $_.PS.Dispose()
            $r
        }

        $waveStart.Stop()

        $latencies = @($results | Where-Object { $_.Success } | ForEach-Object { $_.Ms })
        $waveOk    = $latencies.Count
        $waveFail  = $Parallelism - $waveOk

        $totalSent    += $Parallelism
        $totalSuccess += $waveOk
        $totalFailed  += $waveFail
        if ($latencies.Count -gt 0) { $allLatencies.AddRange([double[]]$latencies) }

        if ($latencies.Count -gt 0) {
            $sorted = $latencies | Sort-Object
            $min    = [Math]::Round($sorted[0], 1)
            $avg    = [Math]::Round(($latencies | Measure-Object -Average).Average, 1)
            $max    = [Math]::Round($sorted[-1], 1)
            $p95idx = [int][Math]::Ceiling(0.95 * $sorted.Count) - 1
            $p95    = [Math]::Round($sorted[$p95idx], 1)
        } else {
            $min = $avg = $max = $p95 = 0
        }

        $waveMs  = [Math]::Round($waveStart.Elapsed.TotalMilliseconds, 0)
        $okColor = if ($waveFail -eq 0) { "Green" } else { "Yellow" }
        Write-Host ("  Wave {0,3}  ok={1,3}  fail={2,3}  avg={3,6:F1}ms  p95={4,6:F1}ms  max={5,6:F1}ms  wave={6,5}ms" -f `
            $wave, $waveOk, $waveFail, $avg, $p95, $max, $waveMs) -ForegroundColor $okColor

        "$wave,$Parallelism,$waveOk,$waveFail,$min,$avg,$max,$p95,$waveMs" |
            Out-File $CsvFile -Append -Encoding utf8
    }
}
finally {
    $pool.Close()
    $pool.Dispose()
}

# ── final summary ────────────────────────────────────────────────────────────
Write-Host ""
Write-Host "================================================================" -ForegroundColor Cyan
Write-Host "                        SUMMARY" -ForegroundColor Cyan
Write-Host "================================================================" -ForegroundColor Cyan
Write-Host ("  Waves fired   : {0}" -f $wave)
Write-Host ("  Total sent    : {0}" -f $totalSent)
Write-Host ("  Total success : {0}" -f $totalSuccess) -ForegroundColor Green
Write-Host ("  Total failed  : {0}" -f $totalFailed) -ForegroundColor $(if ($totalFailed -eq 0) { "Green" } else { "Red" })

if ($allLatencies.Count -gt 0) {
    $sorted  = $allLatencies | Sort-Object
    $overall = [Math]::Round(($allLatencies | Measure-Object -Average).Average, 1)
    $p50idx  = [int][Math]::Ceiling(0.50 * $sorted.Count) - 1
    $p95idx  = [int][Math]::Ceiling(0.95 * $sorted.Count) - 1
    $p99idx  = [int][Math]::Ceiling(0.99 * $sorted.Count) - 1
    Write-Host ("  Min latency   : {0:F1} ms" -f $sorted[0])
    Write-Host ("  Avg latency   : {0:F1} ms" -f $overall)
    Write-Host ("  P50 latency   : {0:F1} ms" -f $sorted[$p50idx])
    Write-Host ("  P95 latency   : {0:F1} ms" -f $sorted[$p95idx])
    Write-Host ("  P99 latency   : {0:F1} ms" -f $sorted[$p99idx])
    Write-Host ("  Max latency   : {0:F1} ms" -f $sorted[-1])
}

Write-Host ""
Write-Host "  CSV saved to  : $CsvFile" -ForegroundColor DarkGray
Write-Host ""

<#
.SYNOPSIS
    Periodically polls both APIs (Standard JIT and Native AOT), records metrics, and
    writes a CSV report. Run this while both APIs are running side-by-side.

.PARAMETER StandardUrl
    Base URL of the Standard JIT API.  Default: http://localhost:5000

.PARAMETER AotUrl
    Base URL of the Native AOT API.  Default: http://localhost:5001

.PARAMETER IntervalSeconds
    How often to poll both APIs (seconds).  Default: 300 (5 min)

.PARAMETER DurationHours
    Total time to run before stopping.  Default: 48 (2 days)

.EXAMPLE
    # Start both APIs first (in separate terminals):
    #   dotnet run --project ACA-API\WebApplication1     --urls http://localhost:5000
    #   dotnet run --project ACA-AOT-API\WebApplication1 --urls http://localhost:5001
    #
    # Then start the comparison:
    .\compare-apis.ps1

    # Or customise intervals / duration:
    .\compare-apis.ps1 -IntervalSeconds 60 -DurationHours 1
#>

param(
    [string] $StandardUrl       = "http://localhost:5000",
    [string] $AotUrl            = "http://localhost:5001",
    [int]    $IntervalSeconds   = 300,
    [int]    $DurationHours     = 48
)

# ── output file ─────────────────────────────────────────────────────────────
$Timestamp  = Get-Date -Format "yyyyMMdd-HHmmss"
$CsvFile    = Join-Path $PSScriptRoot "comparison-$Timestamp.csv"
$SummaryFile = Join-Path $PSScriptRoot "summary-$Timestamp.txt"

# CSV header
"Timestamp,API,Mode,StartupMs,GcMemoryMB,WorkingSetMB,WeatherResponseMs,WeatherStatusCode,Error" |
    Out-File -FilePath $CsvFile -Encoding utf8

Write-Host ""
Write-Host "╔══════════════════════════════════════════════════════════════╗" -ForegroundColor Cyan
Write-Host "║          .NET AOT vs Standard API Comparison Script          ║" -ForegroundColor Cyan
Write-Host "╚══════════════════════════════════════════════════════════════╝" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Standard API : $StandardUrl" -ForegroundColor Yellow
Write-Host "  AOT API      : $AotUrl"      -ForegroundColor Green
Write-Host "  Interval     : $IntervalSeconds s"
Write-Host "  Duration     : $DurationHours h"
Write-Host "  CSV output   : $CsvFile"
Write-Host ""
Write-Host "  Press Ctrl+C to stop early."
Write-Host ""

# ── tracking ────────────────────────────────────────────────────────────────
$stats = @{
    Standard = @{ Count = 0; TotalStartupMs = 0; TotalGcMB = 0; TotalWsMB = 0; TotalWeatherMs = 0; Errors = 0 }
    AOT      = @{ Count = 0; TotalStartupMs = 0; TotalGcMB = 0; TotalWsMB = 0; TotalWeatherMs = 0; Errors = 0 }
}

$endTime    = (Get-Date).AddHours($DurationHours)
$iteration  = 0

# ── helper: poll one API ─────────────────────────────────────────────────────
function Invoke-ApiPoll {
    param([string]$Label, [string]$BaseUrl, [string]$Ts)

    $row = [ordered]@{
        Timestamp        = $Ts
        API              = $Label
        Mode             = ""
        StartupMs        = ""
        GcMemoryMB       = ""
        WorkingSetMB     = ""
        WeatherResponseMs = ""
        WeatherStatusCode = ""
        Error            = ""
    }

    try {
        # /metrics
        $metrics = Invoke-RestMethod -Uri "$BaseUrl/metrics" -TimeoutSec 10 -ErrorAction Stop

        # /weatherforecast — measure latency
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $null = Invoke-WebRequest -Uri "$BaseUrl/weatherforecast" -TimeoutSec 10 -ErrorAction Stop
        $sw.Stop()

        $gcMB = [math]::Round($metrics.gcMemoryBytes / 1MB, 2)
        $wsMB = [math]::Round($metrics.workingSetBytes / 1MB, 2)
        $wMs  = [math]::Round($sw.Elapsed.TotalMilliseconds, 2)

        $row.Mode             = $metrics.mode
        $row.StartupMs        = $metrics.startupMs
        $row.GcMemoryMB       = $gcMB
        $row.WorkingSetMB     = $wsMB
        $row.WeatherResponseMs = $wMs
        $row.WeatherStatusCode = 200

        return $row
    }
    catch {
        $row.Error = $_.Exception.Message -replace "`n", " "
        return $row
    }
}

# ── main loop ────────────────────────────────────────────────────────────────
while ((Get-Date) -lt $endTime) {
    $iteration++
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"

    Write-Host "─── Iteration $iteration  [$ts] ───────────────────────────────" -ForegroundColor DarkGray

    $results = @(
        Invoke-ApiPoll -Label "Standard" -BaseUrl $StandardUrl -Ts $ts
        Invoke-ApiPoll -Label "AOT"      -BaseUrl $AotUrl      -Ts $ts
    )

    foreach ($r in $results) {
        # Append to CSV
        "$($r.Timestamp),$($r.API),$($r.Mode),$($r.StartupMs),$($r.GcMemoryMB),$($r.WorkingSetMB),$($r.WeatherResponseMs),$($r.WeatherStatusCode),$($r.Error)" |
            Add-Content -Path $CsvFile -Encoding utf8

        # Update running totals (only if no error)
        $key = $r.API
        if ($r.Error -eq "") {
            $stats[$key].Count++
            $stats[$key].TotalStartupMs  += [double]$r.StartupMs
            $stats[$key].TotalGcMB       += [double]$r.GcMemoryMB
            $stats[$key].TotalWsMB       += [double]$r.WorkingSetMB
            $stats[$key].TotalWeatherMs  += [double]$r.WeatherResponseMs
        } else {
            $stats[$key].Errors++
            Write-Warning "  [$($r.API)] ERROR: $($r.Error)"
        }
    }

    # Console diff table
    $std = $results | Where-Object { $_.API -eq "Standard" }
    $aot = $results | Where-Object { $_.API -eq "AOT" }

    if ($std.Error -eq "" -and $aot.Error -eq "") {
        $startupDiff = [math]::Round([double]$std.StartupMs - [double]$aot.StartupMs, 2)
        $gcDiff      = [math]::Round([double]$std.GcMemoryMB - [double]$aot.GcMemoryMB, 2)
        $wsDiff      = [math]::Round([double]$std.WorkingSetMB - [double]$aot.WorkingSetMB, 2)
        $wDiff       = [math]::Round([double]$std.WeatherResponseMs - [double]$aot.WeatherResponseMs, 2)

        $tbl = @(
            [pscustomobject]@{ Metric="Startup (ms)";     Standard=$std.StartupMs;         AOT=$aot.StartupMs;         "Diff (Std-AOT)"=$startupDiff }
            [pscustomobject]@{ Metric="GC Memory (MB)";   Standard=$std.GcMemoryMB;        AOT=$aot.GcMemoryMB;        "Diff (Std-AOT)"=$gcDiff }
            [pscustomobject]@{ Metric="Working Set (MB)"; Standard=$std.WorkingSetMB;       AOT=$aot.WorkingSetMB;      "Diff (Std-AOT)"=$wsDiff }
            [pscustomobject]@{ Metric="Weather API (ms)"; Standard=$std.WeatherResponseMs;  AOT=$aot.WeatherResponseMs; "Diff (Std-AOT)"=$wDiff }
        )
        $tbl | Format-Table -AutoSize
    }

    # Wait for the next interval (unless we're past the end time)
    $nextRun = (Get-Date).AddSeconds($IntervalSeconds)
    if ($nextRun -lt $endTime) {
        Write-Host "  Next poll in $IntervalSeconds s  ($('{0:HH:mm:ss}' -f $nextRun))  —  Ctrl+C to stop`n" -ForegroundColor DarkGray
        Start-Sleep -Seconds $IntervalSeconds
    } else {
        break
    }
}

# ── final summary ────────────────────────────────────────────────────────────
Write-Host ""
Write-Host "══════════════════════ FINAL SUMMARY ══════════════════════════" -ForegroundColor Cyan

$summaryLines = @()
$summaryLines += "AOT vs Standard API — $iteration iterations over $DurationHours h"
$summaryLines += "Generated: $(Get-Date)"
$summaryLines += ""

foreach ($key in @("Standard", "AOT")) {
    $s = $stats[$key]
    if ($s.Count -gt 0) {
        $avgStartup = [math]::Round($s.TotalStartupMs  / $s.Count, 2)
        $avgGc      = [math]::Round($s.TotalGcMB       / $s.Count, 2)
        $avgWs      = [math]::Round($s.TotalWsMB       / $s.Count, 2)
        $avgWeather = [math]::Round($s.TotalWeatherMs  / $s.Count, 2)

        $line = "[$key]  Avg Startup=$avgStartup ms  Avg GC=$avgGc MB  Avg WS=$avgWs MB  Avg Weather=$avgWeather ms  Errors=$($s.Errors)"
        Write-Host $line -ForegroundColor $(if ($key -eq "AOT") { "Green" } else { "Yellow" })
        $summaryLines += $line
    }
}

if ($stats.Standard.Count -gt 0 -and $stats.AOT.Count -gt 0) {
    $summaryLines += ""
    $diffStartup = [math]::Round(($stats.Standard.TotalStartupMs / $stats.Standard.Count) - ($stats.AOT.TotalStartupMs / $stats.AOT.Count), 2)
    $diffWs      = [math]::Round(($stats.Standard.TotalWsMB      / $stats.Standard.Count) - ($stats.AOT.TotalWsMB      / $stats.AOT.Count), 2)
    $diffWeather = [math]::Round(($stats.Standard.TotalWeatherMs / $stats.Standard.Count) - ($stats.AOT.TotalWeatherMs / $stats.AOT.Count), 2)

    $diff = "Average advantage of AOT:  Startup $diffStartup ms faster  |  Working Set $diffWs MB lower  |  Weather $diffWeather ms faster"
    Write-Host $diff -ForegroundColor Cyan
    $summaryLines += $diff
}

$summaryLines | Out-File -FilePath $SummaryFile -Encoding utf8
Write-Host ""
Write-Host "  CSV    : $CsvFile"
Write-Host "  Summary: $SummaryFile"
Write-Host ""

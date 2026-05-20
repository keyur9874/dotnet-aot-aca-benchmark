<#
.SYNOPSIS
    Compares Standard JIT vs AOT load-test CSV results.
    Accepts one Standard CSV and one or more AOT CSVs (they are merged).
    Wave 1 (cold-start spike) is reported separately; all other waves
    are used for steady-state stats.

.EXAMPLE
    .\deploy\compare-load-tests.ps1 `
        -StandardCsv "deploy\load-test-20260520-093254.csv" `
        -AotCsvs     "deploy\load-test-20260520-093906.csv","deploy\load-test-20260520-095037.csv"
#>

param(
    [string]   $StandardCsv = "deploy\load-test-20260520-093254.csv",
    [string[]] $AotCsvs     = @(
        "deploy\load-test-20260520-093906.csv",
        "deploy\load-test-20260520-095037.csv"
    )
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Get-Stats {
    param([object[]]$Rows)

    $latencies = $Rows | ForEach-Object { [double]$_.AvgMs }
    $sorted    = $latencies | Sort-Object

    $p50idx = [int][Math]::Ceiling(0.50 * $sorted.Count) - 1
    $p95idx = [int][Math]::Ceiling(0.95 * $sorted.Count) - 1
    $p99idx = [int][Math]::Ceiling(0.99 * $sorted.Count) - 1

    # PS 5.1-compatible: expand to array before Measure-Object
    $sentArr    = $Rows | ForEach-Object { [int]$_.Sent }
    $successArr = $Rows | ForEach-Object { [int]$_.Success }
    $failedArr  = $Rows | ForEach-Object { [int]$_.Failed }
    $minArr     = $Rows | ForEach-Object { [double]$_.MinMs }
    $maxArr     = $Rows | ForEach-Object { [double]$_.MaxMs }

    [PSCustomObject]@{
        Waves   = $Rows.Count
        Sent    = ($sentArr    | Measure-Object -Sum).Sum
        Success = ($successArr | Measure-Object -Sum).Sum
        Failed  = ($failedArr  | Measure-Object -Sum).Sum
        MinMs   = [Math]::Round(($minArr | Measure-Object -Minimum).Minimum, 1)
        AvgMs   = [Math]::Round(($latencies | Measure-Object -Average).Average, 1)
        P50Ms   = [Math]::Round($sorted[$p50idx], 1)
        P95Ms   = [Math]::Round($sorted[$p95idx], 1)
        P99Ms   = [Math]::Round($sorted[$p99idx], 1)
        MaxMs   = [Math]::Round(($maxArr | Measure-Object -Maximum).Maximum, 1)
    }
}

# ── load CSVs ────────────────────────────────────────────────────────────────
$stdRows = Import-Csv $StandardCsv
$aotRows = $AotCsvs | ForEach-Object { Import-Csv $_ }

# ── split cold-start (wave 1) from steady-state ──────────────────────────────
$stdCold   = @($stdRows | Where-Object { [int]$_.Wave -eq 1 })
$stdSteady = @($stdRows | Where-Object { [int]$_.Wave -gt 1 })

$aotCold   = @($aotRows | Where-Object { [int]$_.Wave -eq 1 })
$aotSteady = @($aotRows | Where-Object { [int]$_.Wave -gt 1 })

$stdStats = Get-Stats $stdSteady
$aotStats = Get-Stats $aotSteady

$stdColdMs = [Math]::Round((($stdCold | ForEach-Object { [double]$_.AvgMs }) | Measure-Object -Average).Average, 0)
$aotColdMs = [Math]::Round((($aotCold | ForEach-Object { [double]$_.AvgMs }) | Measure-Object -Average).Average, 0)

function Diff-Pct { param($a, $b)
    if ($b -eq 0) { return "N/A" }
    $pct = (($a - $b) / $b) * 100
    $sign = if ($pct -gt 0) { "+" } else { "" }
    "$sign$([Math]::Round($pct,1))%"
}

function Winner { param($stdVal, $aotVal, [switch]$LowerIsBetter)
    if ($LowerIsBetter) {
        if ($aotVal -lt $stdVal) { return "AOT" } elseif ($stdVal -lt $aotVal) { return "JIT" } else { return "TIE" }
    } else {
        if ($aotVal -gt $stdVal) { return "AOT" } elseif ($stdVal -gt $aotVal) { return "JIT" } else { return "TIE" }
    }
}

# ── print report ─────────────────────────────────────────────────────────────
Write-Host ""
Write-Host "========================================================================" -ForegroundColor Cyan
Write-Host "           Standard JIT  vs  Native AOT  --  Load Test Report" -ForegroundColor Cyan
Write-Host "========================================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Standard CSV : $StandardCsv"
Write-Host "  AOT CSVs     : $($AotCsvs -join ', ')"
Write-Host "  AOT waves    : $($aotRows.Count) total  ($($aotCold.Count) cold + $($aotSteady.Count) steady)"
Write-Host "  JIT waves    : $($stdRows.Count) total  ($($stdCold.Count) cold + $($stdSteady.Count) steady)"
Write-Host ""

# Cold start
Write-Host "----------------------------------------------------------------" -ForegroundColor Yellow
Write-Host "  COLD START (Wave 1 only)" -ForegroundColor Yellow
Write-Host "----------------------------------------------------------------" -ForegroundColor Yellow
Write-Host ("  {0,-18} {1,12}  {2,12}  {3,10}" -f "Metric", "Standard JIT", "Native AOT", "Winner")
Write-Host ("  {0,-18} {1,12}  {2,12}  {3,10}" -f "------", "------------", "----------", "------")
Write-Host ("  {0,-18} {1,11}s  {2,11}s  {3,10}" -f "Cold start time",
    [Math]::Round($stdColdMs / 1000, 1),
    [Math]::Round($aotColdMs / 1000, 1),
    (Winner $stdColdMs $aotColdMs -LowerIsBetter)) -ForegroundColor White

Write-Host ""

# Steady-state
Write-Host "----------------------------------------------------------------" -ForegroundColor Green
Write-Host "  STEADY-STATE  (100 parallel req/wave, wave 2 onwards)" -ForegroundColor Green
Write-Host "----------------------------------------------------------------" -ForegroundColor Green
Write-Host ("  {0,-18} {1,12}  {2,12}  {3,10}  {4}" -f "Metric", "Standard JIT", "Native AOT", "Winner", "AOT vs JIT")
Write-Host ("  {0,-18} {1,12}  {2,12}  {3,10}  {4}" -f "------", "------------", "----------", "------", "----------")

$rows = @(
    @{ Label="Waves fired";   Std=$stdStats.Waves;   Aot=$aotStats.Waves;   Unit=""   ; Low=$false }
    @{ Label="Total requests"; Std=$stdStats.Sent;   Aot=$aotStats.Sent;    Unit=""   ; Low=$false }
    @{ Label="Success";       Std=$stdStats.Success; Aot=$aotStats.Success; Unit=""   ; Low=$false }
    @{ Label="Failed";        Std=$stdStats.Failed;  Aot=$aotStats.Failed;  Unit=""   ; Low=$true  }
    @{ Label="Min latency";   Std=$stdStats.MinMs;   Aot=$aotStats.MinMs;   Unit=" ms"; Low=$true  }
    @{ Label="Avg latency";   Std=$stdStats.AvgMs;   Aot=$aotStats.AvgMs;   Unit=" ms"; Low=$true  }
    @{ Label="P50 latency";   Std=$stdStats.P50Ms;   Aot=$aotStats.P50Ms;   Unit=" ms"; Low=$true  }
    @{ Label="P95 latency";   Std=$stdStats.P95Ms;   Aot=$aotStats.P95Ms;   Unit=" ms"; Low=$true  }
    @{ Label="P99 latency";   Std=$stdStats.P99Ms;   Aot=$aotStats.P99Ms;   Unit=" ms"; Low=$true  }
    @{ Label="Max latency";   Std=$stdStats.MaxMs;   Aot=$aotStats.MaxMs;   Unit=" ms"; Low=$true  }
)

foreach ($r in $rows) {
    $w    = Winner $r.Std $r.Aot -LowerIsBetter:$r.Low
    $diff = if ($r.Unit -eq " ms") { Diff-Pct $r.Aot $r.Std } else { "" }
    $color = switch ($w) { "AOT" { "Green" } "JIT" { "Yellow" } default { "White" } }
    Write-Host ("  {0,-18} {1,11}{2}  {3,11}{4}  {5,10}  {6}" -f `
        $r.Label,
        $r.Std, $r.Unit,
        $r.Aot, $r.Unit,
        $w, $diff) -ForegroundColor $color
}

Write-Host ""
Write-Host "  NOTE: AOT figures combine $($AotCsvs.Count) run(s) => $($aotSteady.Count) steady-state waves total." -ForegroundColor DarkGray

# Throughput estimate (waves * 100 req / total wall time)
$stdWallSec = (($stdSteady | ForEach-Object { [int]$_.WaveElapsedMs }) | Measure-Object -Sum).Sum / 1000
$aotWallSec = (($aotSteady | ForEach-Object { [int]$_.WaveElapsedMs }) | Measure-Object -Sum).Sum / 1000
$stdRps = [Math]::Round($stdStats.Sent / $stdWallSec, 1)
$aotRps = [Math]::Round($aotStats.Sent / $aotWallSec, 1)

Write-Host ""
Write-Host "----------------------------------------------------------------" -ForegroundColor Cyan
Write-Host "  THROUGHPUT  (requests / second based on cumulative wave time)" -ForegroundColor Cyan
Write-Host "----------------------------------------------------------------" -ForegroundColor Cyan
$w = Winner $stdRps $aotRps
$color = switch ($w) { "AOT" { "Green" } "JIT" { "Yellow" } default { "White" } }
Write-Host ("  {0,-18} {1,11} rps  {2,11} rps  {3,10}  {4}" -f `
    "Est. RPS", $stdRps, $aotRps, $w, (Diff-Pct $aotRps $stdRps)) -ForegroundColor $color

Write-Host ""
Write-Host "========================================================================"  -ForegroundColor Cyan
Write-Host ""

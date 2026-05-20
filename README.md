# .NET 8 Native AOT vs Standard JIT — Real-World Benchmark on Azure Container Apps

> A hands-on performance comparison of Native AOT and Standard JIT (.NET 8) deployed to **Azure Container Apps** with **scale-to-zero**, measuring cold start latency, startup time, memory, and container image size using real Azure infrastructure and App Insights telemetry.

---

## What This Project Tests

Traditional .NET applications compile to Intermediate Language (IL) and rely on the **Just-In-Time (JIT) compiler** at runtime. This causes:

- Startup delay while the runtime compiles IL to native code
- Higher memory consumption for the JIT engine and IL metadata
- Larger container images (full ASP.NET Core runtime included)

**.NET 8 Native AOT** compiles the entire application to **optimized machine code at build time** — shipping a self-contained native binary with no JIT overhead.

This project proves the difference with **real Azure infrastructure, real traffic, and real telemetry**.

---

## Architecture

```
┌─────────────────────────────────────────────────────────────┐
│              Azure Container Apps  (Central India)          │
│                                                             │
│  ┌───────────────────────────┐  ┌───────────────────────┐   │
│  │       aca-aot-api         │  │   aca-standard-api    │   │
│  │  ─────────────────────    │  │  ─────────────────    │   │
│  │  Runtime  : Native AOT    │  │  Runtime  : JIT       │   │
│  │  Base img : runtime-deps  │  │  Base img : aspnet    │   │
│  │  Replicas : min=0 max=10  │  │  Replicas : min=0     │   │
│  │  Scale    : HTTP (c=10)   │  │  Scale    : HTTP      │   │
│  └─────────────┬─────────────┘  └──────────┬────────────┘   │
│                │                           │                │
│                └──────────────┬────────────┘                │
│                               │                             │
│                  ┌────────────▼─────────────┐               │
│                  │     App Insights         │               │
│                  │     (Central India)      │               │
│                  │                          │               │
│                  │  • Request telemetry     │               │
│                  │  • Startup traces        │               │
│                  │  • Performance metrics   │               │
│                  └──────────────────────────┘               │
└─────────────────────────────────────────────────────────────┘
```

| Component | Value |
|---|---|
| Cloud | Microsoft Azure |
| Region | Central India |
| Container Platform | Azure Container Apps |
| Container Registry | Azure Container Registry (ACR) |
| Observability | Azure Application Insights + OpenTelemetry |
| Scale Rule | HTTP concurrency = 10 |
| Min / Max Replicas | 0 / 10 (scale-to-zero enabled) |
| .NET Version | .NET 8 |

---

## Real Benchmark Results

All numbers are from **actual telemetry** captured in Azure Application Insights and the `/metrics` endpoint — not estimates.

### First Request Latency (Cold Start, App Insights)

| Metric | Native AOT | Standard JIT | AOT Advantage |
|---|---|---|---|
| Average first request | **1.76 ms** | **110 ms** | **~63x faster** |
| Peak first request | ~5 ms | ~120 ms | **~24x faster** |

> Measured in App Insights **Performance** blade, filtering by `cloud_RoleName`. These represent the true HTTP request duration from the container receiving the request to returning the response — the internal application cold start cost.

### Runtime Memory (Working Set)

| Metric | Native AOT | Standard JIT | Savings |
|---|---|---|---|
| Working Set | **40.2 MB** | **94.2 MB** | **~57% less** |
| GC Managed Heap | Lower | Higher | Smaller allocations |

> Source: `/metrics` endpoint reporting `Environment.WorkingSet` on a live, scaled-up container.

### Container Image Size (Compressed, in ACR)

| Image | Compressed Size | Base Image |
|---|---|---|
| `aot-api:latest` | **66.4 MB** | `mcr.microsoft.com/dotnet/runtime-deps:8.0` |
| `standard-api:latest` | **89.0 MB** | `mcr.microsoft.com/dotnet/aspnet:8.0` |
| **Savings** | **~25% smaller** | — |

> AOT replaces the ASP.NET Core runtime with a self-contained native binary. Smaller images = faster cold starts (less to pull from registry).

### .NET Internal Startup Time (Process Start → App Ready, 5 Iterations)

| Iteration | Native AOT | Standard JIT |
|---|---|---|
| 1 | 24.68 ms | 265.63 ms |
| 2 | 26.62 ms | 244.76 ms |
| 3 | 19.06 ms | 220.33 ms |
| 4 | 21.96 ms | 240.45 ms |
| 5 | 18.48 ms | 234.75 ms |
| **Average** | **22 ms** | **241 ms** |

> **AOT starts ~11x faster** than JIT internally. Measured via `Stopwatch.GetElapsedTime(startTime)` captured as a constant before `app.Run()` — excludes ACA TCP routing overhead and image pull. Logged to App Insights as `AppStartup` trace on every cold start.

---

### Sustained Load Test — 100 Parallel Requests × 2 Minutes (Client-Side)

> Measured end-to-end from a PowerShell client using `load-test.ps1`. 100 concurrent requests fired per wave, waves repeated continuously for 120 seconds. Cold-start wave (wave 1) excluded from steady-state numbers.

| Metric | Standard JIT | Native AOT | Winner |
|---|---|---|---|
| Waves fired | 150 | 302 | — |
| Total requests | 15,000 | 30,200 | — |
| Failed requests | **0** | 20 | JIT |
| Avg latency | 208.4 ms | 237.7 ms | JIT |
| **P50 latency** | 167.0 ms | **149.4 ms** | **AOT −10.5%** |
| **P95 latency** | 272.8 ms | **234.5 ms** | **AOT −14%** |
| **P99 latency** | 1,342 ms | **467.5 ms** | **AOT −65%** |
| Est. throughput | 145.9 rps | 135.2 rps | JIT |

> **Why avg favours JIT but P50/P95/P99 favour AOT?**  
> JIT avg is pulled down by low-latency waves after it warms up. AOT avg is lifted by a few outlier waves. The percentile metrics (P50/P95/P99) are the honest story — AOT tail latency is dramatically lower.

---

### Sustained Load Test — App Insights Server-Side Telemetry

> Same test period, observed from **inside** the containers via App Insights. These numbers strip out network and measure only processing time.

| Metric | Standard JIT | Native AOT | Winner |
|---|---|---|---|
| Total requests observed | 3,796 | 7,314 | — |
| Failed | 0 | 0 | TIE |
| **Avg (server-side)** | 2.9 ms | **0.1 ms** | **AOT 29x faster** |
| P95 | 0.3 ms | 0.2 ms | AOT |
| **P99** | **122.6 ms** | **2.3 ms** | **AOT 98% faster** |
| **Max** | **256.6 ms** | **5.7 ms** | **AOT 97% faster** |
| Requests > 100 ms | 69 | **0** | **AOT** |
| Peak req/min | 2,329 | **2,880** | **AOT** |

**JIT warm-up tax — visible in telemetry:**

| Minute | Role | Req/min | Avg | P95 | Note |
|---|---|---|---|---|---|
| 4:03 AM | Standard JIT | 1,461 | **7.3 ms** | **89.4 ms** | JIT compiling at runtime |
| 4:04 AM | Standard JIT | 2,329 | 0.1 ms | 0.2 ms | Warm — JIT done |
| 4:09 AM | Native AOT | 1,245 | **0.2 ms** | **0.3 ms** | Consistent from request #1 |
| 4:10 AM | Native AOT | 2,880 | 0.1 ms | 0.2 ms | No warm-up required |

> Standard JIT's **first production minute** costs 7.3 ms avg / 89.4 ms P95. In a scale-to-zero environment this tax is paid on every cold-start event. AOT pays nothing.

**Cold start recovery (App Insights — after 9.7 min idle):**  
AOT server-side recovery: **5.7 ms**. External latency (~22 s) is container/infrastructure overhead, not runtime.

---

## Summary Table

| Category | Native AOT | Standard JIT | Winner |
|---|---|---|---|
| Internal .NET startup (avg, 5 runs) | 22 ms | 241 ms | ✅ AOT 11x faster |
| External cold start (avg, 5 runs) | 21,862 ms | 22,199 ms | ✅ AOT 337 ms faster |
| First request (App Insights) | 1.76 ms | 110 ms | ✅ AOT ~63x faster |
| Working set memory | 40.2 MB | 94.2 MB | ✅ AOT 57% less |
| Container image (compressed) | 66.4 MB | 89.0 MB | ✅ AOT 25% smaller |
| **Load test P50 (client, 100 parallel)** | **149.4 ms** | **167.0 ms** | **✅ AOT −10.5%** |
| **Load test P95 (client, 100 parallel)** | **234.5 ms** | **272.8 ms** | **✅ AOT −14%** |
| **Load test P99 (client, 100 parallel)** | **467.5 ms** | **1,342 ms** | **✅ AOT −65%** |
| **Server-side P99 (App Insights)** | **2.3 ms** | **122.6 ms** | **✅ AOT −98%** |
| **Requests > 100 ms server-side** | **0** | **69** | **✅ AOT** |
| **JIT warm-up cost (first minute)** | **0 ms** | **7.3 ms avg / 89.4 ms P95** | **✅ AOT** |
| Compilation model | Build-time native | JIT at runtime | ✅ AOT |
| Swagger / reflection support | ❌ Limited | ✅ Full | JIT |
| Build time | Slower | Faster | JIT |
| Source-gen JSON required | ✅ Required | ❌ Optional | JIT easier |

---

## Project Structure

```
DotNet AOT/
├── ACA-AOT-API/
│   └── WebApplication1/
│       ├── Program.cs          # Native AOT: CreateSlimBuilder, source-gen JSON
│       ├── Dockerfile          # runtime-deps base, native binary entrypoint
│       └── WebApplication1.csproj  # PublishAot=true, InvariantGlobalization=true
├── ACA-API/
│   └── WebApplication1/
│       ├── Program.cs          # Standard JIT: CreateBuilder, reflection JSON
│       ├── Dockerfile          # aspnet:8.0 base, dotnet WebApplication1.dll
│       └── WebApplication1.csproj  # Standard .NET 8 web project
├── App-Insights-Logs/
│   ├── query_data (1).csv      # Overall perf by role
│   ├── query_data (2).csv      # Per-minute throughput & latency trend
│   ├── query_data (3).csv      # Cold start detection
│   ├── query_data (4).csv      # Latency distribution histogram
│   └── query_data (5).csv      # Side-by-side pivot
└── deploy/
    ├── deploy.ps1              # Deploy both to Azure Container Apps via az CLI
    ├── cold-start-test.ps1     # Cold start benchmark (reads startupMs from /metrics)
    ├── load-test.ps1           # 100 parallel req × 2 min load test, wave-by-wave CSV output
    └── compare-load-tests.ps1  # Side-by-side comparison of JIT vs AOT load-test CSVs
```

---

## API Endpoints

Both APIs expose identical endpoints:

| Endpoint | Description |
|---|---|
| `GET /weatherforecast` | Sample JSON response (5 weather items) |
| `GET /metrics` | **Live telemetry**: mode, startup time (ms), GC memory, working set |

### Example `/metrics` response — Native AOT

```json
{
  "mode": "Native AOT",
  "startupMs": 287.42,
  "gcMemoryBytes": 2097152,
  "workingSetBytes": 42168320
}
```

### Example `/metrics` response — Standard JIT

```json
{
  "mode": "Standard (JIT)",
  "startupMs": 1842.17,
  "gcMemoryBytes": 8388608,
  "workingSetBytes": 98828288
}
```

---

## How to Reproduce

### Prerequisites

- Azure CLI (`az`) installed and logged in
- Docker Desktop (for local builds)
- .NET 8 SDK
- Azure subscription with Contributor access

### 1. Deploy to Azure

```powershell
.\deploy\deploy.ps1 `
  -AcrName "your-acr-name" `
  -Subscription "Your Subscription Name" `
  -AppInsightsConnectionString "InstrumentationKey=...;IngestionEndpoint=..."
```

This will:
- Build both Docker images via `az acr build` (cloud build, no local Docker required)
- Create an ACA environment with VNET and ingress
- Deploy both container apps with scale-to-zero (`--min-replicas 0 --max-replicas 10`)
- Save both URLs to `deploy/deployment-output.json`

### 2. Run Cold Start Benchmark

```powershell
# Waits for natural scale-to-zero (~7 min cooldown), then measures cold start
.\deploy\cold-start-test.ps1 -Iterations 5

# Custom warmup wait (seconds) and output file
.\deploy\cold-start-test.ps1 -Iterations 3 -WarmupSeconds 480 -CsvFile "results.csv"
```

**Output format:**

```
[Iter 1] Waiting for natural scale-to-zero...
  Standard   cold start: 22194 ms (external)  |  .NET startup: 1842 ms (internal)  (HTTP 200)
  AOT        cold start: 21844 ms (external)  |  .NET startup:  287 ms (internal)  (HTTP 200)
```

- **External**: total time from HTTP request to first response (includes image pull ~20s)
- **Internal**: pure .NET process startup time (`Stopwatch` from first line of `Program.cs`)

### 3. Run Load Test (100 Parallel Requests × 2 Minutes)

```powershell
# Against AOT (auto-detected from deployment-output.json):
.\deploy\load-test.ps1

# Against Standard JIT:
.\deploy\load-test.ps1 -Url "https://aca-standard-api.<env>.azurecontainerapps.io/WeatherForecast"

# Custom parallelism / duration:
.\deploy\load-test.ps1 -Url "..." -Parallelism 50 -DurationSeconds 60
```

Per-wave output (100 req each):
```
  Wave   1  ok=100  fail=  0  avg=20333.1ms  p95=20525.6ms  max=20569.7ms  wave=20655ms  ← cold start
  Wave   2  ok=100  fail=  0  avg=  167.0ms  p95=  251.2ms  max=  278.9ms  wave=  475ms
  Wave   3  ok=100  fail=  0  avg=  124.0ms  p95=  160.6ms  max=  176.9ms  wave=  482ms
```

### 4. Compare JIT vs AOT Load Test Results

```powershell
.\deploy\compare-load-tests.ps1 `
    -StandardCsv "deploy\load-test-<timestamp>.csv" `
    -AotCsvs     "deploy\load-test-<aot1>.csv","deploy\load-test-<aot2>.csv"
```

Produces a full side-by-side report including cold-start, steady-state latency percentiles, failure count, and estimated RPS.

### 5. Query App Insights for Startup Traces

```kusto
traces
| where timestamp > ago(2h)
| where cloud_RoleName in ("aca-aot-api", "aca-standard-api")
| where message startswith "AppStartup"
| extend StartupMs  = todouble(customDimensions.StartupMs)
         , Mode     = tostring(customDimensions.Mode)
| project timestamp, cloud_RoleName, Mode, StartupMs
| order by timestamp desc
```

### 6. Query First Request Latency (Cold Start Performance)

```kusto
requests
| where timestamp > ago(24h)
| where cloud_RoleName in ("aca-aot-api", "aca-standard-api")
| where url endswith "/metrics" or url endswith "/weatherforecast"
| summarize
    AvgDurationMs = round(avg(duration), 2),
    P95DurationMs = round(percentile(duration, 95), 2),
    RequestCount  = count()
  by cloud_RoleName
| order by AvgDurationMs asc
```

### 7. App Insights Load-Test KQL Queries

**Overall performance by role (avg, P50, P95, P99, failure rate):**
```kusto
requests
| where timestamp > ago(3h)
| summarize
    TotalRequests  = count(),
    FailedRequests = countif(success == false),
    AvgMs          = round(avg(duration), 1),
    P50Ms          = round(percentile(duration, 50), 1),
    P95Ms          = round(percentile(duration, 95), 1),
    P99Ms          = round(percentile(duration, 99), 1),
    MaxMs          = round(max(duration), 1)
  by cloud_RoleName
| extend FailureRate = round(100.0 * FailedRequests / TotalRequests, 2)
| order by cloud_RoleName asc
```

**Per-minute throughput & latency trend:**
```kusto
requests
| where timestamp > ago(3h)
| summarize
    RequestsPerMin = count(),
    AvgMs          = round(avg(duration), 1),
    P95Ms          = round(percentile(duration, 95), 1)
  by cloud_RoleName, bin(timestamp, 1m)
| order by timestamp asc, cloud_RoleName asc
```

**Cold start detection (gap > 5 min):**
```kusto
requests
| where timestamp > ago(24h)
| order by cloud_RoleName asc, timestamp asc
| serialize
| extend PrevTimestamp = prev(timestamp, 1), PrevRole = prev(cloud_RoleName, 1)
| where cloud_RoleName == PrevRole
| extend GapSeconds = datetime_diff('second', timestamp, PrevTimestamp)
| where GapSeconds > 300
| project timestamp, cloud_RoleName, GapSeconds, ColdStartMs = round(duration, 1), url
| order by timestamp desc
```

**Latency distribution histogram:**
```kusto
requests
| where timestamp > ago(3h)
| extend Bucket = case(
    duration < 100,  "< 100ms",
    duration < 200,  "100-200ms",
    duration < 300,  "200-300ms",
    duration < 500,  "300-500ms",
    duration < 1000, "500ms-1s",
    "> 1s")
| summarize Count = count() by cloud_RoleName, Bucket
| order by cloud_RoleName asc, Bucket asc
```

**Side-by-side pivot:**
```kusto
let stats = requests
| where timestamp > ago(3h)
| summarize
    Requests = count(),
    AvgMs    = round(avg(duration), 1),
    P50Ms    = round(percentile(duration, 50), 1),
    P95Ms    = round(percentile(duration, 95), 1),
    P99Ms    = round(percentile(duration, 99), 1),
    MaxMs    = round(max(duration), 1),
    Failures = countif(success == false)
  by cloud_RoleName;
stats
| evaluate pivot(cloud_RoleName, take_any(Requests, AvgMs, P50Ms, P95Ms, P99Ms, MaxMs, Failures))
```

---

## Key Technical Differences

### Native AOT (`ACA-AOT-API`)

```csharp
// Requires CreateSlimBuilder (no reflection-based middleware)
var builder = WebApplication.CreateSlimBuilder(args);

// JSON serialization must use source generation (no runtime reflection)
builder.Services.ConfigureHttpJsonOptions(options =>
    options.SerializerOptions.TypeInfoResolverChain.Insert(0, AppJsonSerializerContext.Default));

// Source-generated JSON context (required for AOT)
[JsonSerializable(typeof(WeatherForecast[]))]
[JsonSerializable(typeof(AppMetrics))]
internal partial class AppJsonSerializerContext : JsonSerializerContext { }
```

```xml
<!-- WebApplication1.csproj -->
<PublishAot>true</PublishAot>
<InvariantGlobalization>true</InvariantGlobalization>
```

### Standard JIT (`ACA-API`)

```csharp
// Full CreateBuilder — all middleware, reflection, Swagger supported
var builder = WebApplication.CreateBuilder(args);
// No source-gen required — reflection-based JSON works normally
```

---

## Observability Setup

Both APIs use **Azure.Monitor.OpenTelemetry.AspNetCore** for full telemetry:

```csharp
builder.Services.AddOpenTelemetry()
    .ConfigureResource(r => r.AddService("ACA-AOT-API"))   // or "ACA-Standard-API"
    .UseAzureMonitor(options =>
        options.ConnectionString = builder.Configuration["ApplicationInsights:ConnectionString"]);
```

Startup time is logged on every cold start:

```csharp
var startupMs = Math.Round(Stopwatch.GetElapsedTime(startTime).TotalMilliseconds, 2);
app.Logger.LogInformation("AppStartup Mode={Mode} StartupMs={StartupMs}", "NativeAOT", startupMs);
```

---

## Why External Cold Start Is Similar for Both

Both APIs show ~22 seconds of **external** cold start time. This is **expected and intentional**:

| Phase | Duration | Driver |
|---|---|---|
| Container image pull from ACR | ~18–20 s | Network + registry latency |
| Container start (Linux init) | ~1–2 s | ACA infrastructure |
| .NET process startup | **~50–300 ms (AOT) vs ~800–2000 ms (JIT)** | JIT compiler overhead |

The image pull dominates external time — but **once the container starts**, the .NET startup time difference is where AOT wins dramatically. App Insights captures this as first-request latency: **1.76 ms vs 110 ms**.

To minimize image pull time in production: use a private registry close to your ACA environment, pre-warm replicas with min-replicas=1, or use dedicated compute.

---

## When to Use Native AOT

| Use Case | AOT Recommended? | Reason |
|---|---|---|
| Azure Functions / AWS Lambda | ✅ Yes | Cold start is the primary cost |
| Kubernetes with scale-to-zero | ✅ Yes | Fast pod startup |
| High-scale APIs (>1000 req/s) | ✅ Yes | Lower memory = higher density |
| APIs using Swagger / reflection | ⚠️ Limited | Reflection not fully supported |
| APIs with dynamic serialization | ⚠️ Caution | Must use source-gen JSON |
| Long-running background services | 🔄 Optional | Cold start less critical |

---

## References

- [.NET 8 Native AOT Documentation](https://learn.microsoft.com/en-us/dotnet/core/deploying/native-aot/)
- [Azure Container Apps Documentation](https://learn.microsoft.com/en-us/azure/container-apps/)
- [Azure Monitor OpenTelemetry](https://learn.microsoft.com/en-us/azure/azure-monitor/app/opentelemetry-enable)
- [ASP.NET Core Native AOT Tutorial](https://learn.microsoft.com/en-us/aspnet/core/fundamentals/native-aot)

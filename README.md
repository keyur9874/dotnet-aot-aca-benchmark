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
┌─────────────────────────────────────────────────────┐
│             Azure Container Apps (Central India)     │
│                                                     │
│  ┌──────────────────┐    ┌──────────────────────┐  │
│  │   aca-aot-api    │    │  aca-standard-api    │  │
│  │  Native AOT      │    │  Standard JIT         │  │
│  │  runtime-deps    │    │  aspnet:8.0           │  │
│  │  min=0, max=10   │    │  min=0, max=10        │  │
│  └──────────────────┘    └──────────────────────┘  │
│           │                        │                │
│           └──────────┬─────────────┘               │
│                      │                             │
│              ┌───────────────┐                     │
│              │  App Insights │                     │
│              │ (Central India)                     │
│              └───────────────┘                     │
└─────────────────────────────────────────────────────┘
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

## Summary Table

| Category | Native AOT | Standard JIT | Winner |
|---|---|---|---|| Internal .NET startup (avg, 5 runs) | 22 ms | 241 ms | ✅ AOT 11x faster |
| External cold start (avg, 5 runs) | 21,862 ms | 22,199 ms | ✅ AOT 337ms faster || First request (App Insights) | 1.76 ms | 110 ms | ✅ AOT ~63x faster |
| Working set memory | 40.2 MB | 94.2 MB | ✅ AOT 57% less |
| Container image (compressed) | 66.4 MB | 89.0 MB | ✅ AOT 25% smaller |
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
└── deploy/
    ├── deploy.ps1              # Deploy both to Azure Container Apps via az CLI
    └── cold-start-test.ps1     # Cold start benchmark script (reads startupMs from /metrics)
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

### 3. Query App Insights for Startup Traces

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

### 4. Query First Request Latency (Cold Start Performance)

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

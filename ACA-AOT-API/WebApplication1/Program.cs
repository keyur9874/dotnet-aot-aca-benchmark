using Azure.Monitor.OpenTelemetry.AspNetCore;
using OpenTelemetry.Resources;
using System.Diagnostics;
using System.Text.Json.Serialization;
using WebApplication1;

// Capture startup timestamp as early as possible for accurate measurement
var startTime = Stopwatch.GetTimestamp();

var builder = WebApplication.CreateSlimBuilder(args);

// Source-generated JSON serializer context (required for Native AOT — no reflection)
builder.Services.ConfigureHttpJsonOptions(options =>
    options.SerializerOptions.TypeInfoResolverChain.Insert(0, AppJsonSerializerContext.Default));

// App Insights via OpenTelemetry — same connection string as ACA-Standard-API
builder.Services.AddOpenTelemetry()
    .ConfigureResource(r => r.AddService("ACA-AOT-API"))
    .UseAzureMonitor(options =>
        options.ConnectionString = builder.Configuration["ApplicationInsights:ConnectionString"]);

var app = builder.Build();

var summaries = new[] { "Freezing", "Bracing", "Chilly", "Cool", "Mild", "Warm", "Balmy", "Hot", "Sweltering", "Scorching" };

// Minimal API endpoint — AOT-friendly (no reflection-based routing)
app.MapGet("/weatherforecast", () =>
{
    return Enumerable.Range(1, 5).Select(index => new WeatherForecast
    {
        Date = DateOnly.FromDateTime(DateTime.Now.AddDays(index)),
        TemperatureC = Random.Shared.Next(-20, 55),
        Summary = summaries[Random.Shared.Next(summaries.Length)]
    }).ToArray();
});

// Capture startup duration BEFORE app.Run() — this is the true .NET startup time
var startupMs = Math.Round(Stopwatch.GetElapsedTime(startTime).TotalMilliseconds, 2);
app.Logger.LogInformation("AppStartup Mode={Mode} StartupMs={StartupMs}", "NativeAOT", startupMs);

// Metrics endpoint: returns fixed startup duration (not live elapsed time)
app.MapGet("/metrics", () =>
    new AppMetrics(
        Mode: "Native AOT",
        StartupMs: startupMs,
        GcMemoryBytes: GC.GetTotalMemory(false),
        WorkingSetBytes: Environment.WorkingSet
    ));
app.Run();

// Source-generated serializer context — eliminates reflection at runtime (AOT requirement)
[JsonSerializable(typeof(WeatherForecast[]))]
[JsonSerializable(typeof(AppMetrics))]
internal partial class AppJsonSerializerContext : JsonSerializerContext { }

internal record AppMetrics(string Mode, double StartupMs, long GcMemoryBytes, long WorkingSetBytes);

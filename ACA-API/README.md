# ACA-API — Standard JIT Version

ASP.NET Core 8 API using the default **JIT (Just-In-Time)** compilation — the baseline for comparison.

## Key differences from the AOT API

| Feature | This project (Standard) | ACA-AOT-API (AOT) |
|---|---|---|
| Compilation | JIT at runtime | Native binary |
| Base image | `aspnet` (~220 MB) | `runtime-deps` (~12 MB) |
| Serialization | Reflection-based | Source-generated (no reflection) |
| Swagger | ✅ `/swagger` | ❌ Not supported |
| Cold-start time | Slower | ⚡ Faster |
| Working set | Higher | 🪶 Lower |
| Build time | Faster | Slower |

## Running locally

```bash
dotnet run --project WebApplication1
```

Endpoints:
- `GET /weatherforecast` — sample weather data
- `GET /swagger` — Swagger UI
- `GET /metrics` — startup time, GC memory, working set

## Comparing with the AOT API

Start both APIs and call their `/metrics` endpoints:

```bash
# Standard
curl http://localhost:5000/metrics

# AOT (run ACA-AOT-API on a different port)
curl http://localhost:5001/metrics
```

Expect the standard version to show **higher `StartupMs`** and **higher `WorkingSetBytes`** than AOT.

# Build and Test
TODO: Describe and show how to build your code and run the tests. 

# Contribute
TODO: Explain how other users and developers can contribute to make your code better. 

If you want to learn more about creating good readme files then refer the following [guidelines](https://docs.microsoft.com/en-us/azure/devops/repos/git/create-a-readme?view=azure-devops). You can also seek inspiration from the below readme files:
- [ASP.NET Core](https://github.com/aspnet/Home)
- [Visual Studio Code](https://github.com/Microsoft/vscode)
- [Chakra Core](https://github.com/Microsoft/ChakraCore)
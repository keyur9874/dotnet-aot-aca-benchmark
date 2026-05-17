# ACA-AOT-API — Native AOT Version

ASP.NET Core 8 API published with **Native AOT** (`PublishAot=true`).

## Key differences from the standard API

| Feature | This project (AOT) | ACA-API (Standard) |
|---|---|---|
| Compilation | Native binary | JIT at runtime |
| Base image | `runtime-deps` (~12 MB) | `aspnet` (~220 MB) |
| Serialization | Source-generated (no reflection) | Reflection-based |
| Swagger | ❌ Not supported | ✅ Available |
| Cold-start time | ⚡ Faster | Slower |
| Working set | 🪶 Lower | Higher |
| Build time | Slower | Faster |

## Running locally

```bash
dotnet run --project WebApplication1
```

Endpoints:
- `GET /weatherforecast` — sample weather data
- `GET /metrics` — startup time, GC memory, working set

## Build & run via Docker (produces native binary)

```bash
cd WebApplication1
docker build -t aca-aot-api .
docker run -p 8080:8080 aca-aot-api
```

> **Note:** Docker build requires Linux — the native AOT compiler uses `clang` on Linux.
> On Windows, use WSL2 or a CI pipeline for Docker builds.

## Comparing with the standard API

Start both APIs and call their `/metrics` endpoints:

```bash
# AOT
curl http://localhost:5001/metrics

# Standard (run ACA-API on a different port)
curl http://localhost:5000/metrics
```

Expect the AOT version to show **lower `StartupMs`** and **lower `WorkingSetBytes`**.

# Build and Test
TODO: Describe and show how to build your code and run the tests. 

# Contribute
TODO: Explain how other users and developers can contribute to make your code better. 

If you want to learn more about creating good readme files then refer the following [guidelines](https://docs.microsoft.com/en-us/azure/devops/repos/git/create-a-readme?view=azure-devops). You can also seek inspiration from the below readme files:
- [ASP.NET Core](https://github.com/aspnet/Home)
- [Visual Studio Code](https://github.com/Microsoft/vscode)
- [Chakra Core](https://github.com/Microsoft/ChakraCore)
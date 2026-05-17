# AOT final image: uses runtime-deps (no .NET runtime — binary is fully self-contained)
# Image is ~30x smaller than the standard aspnet image
FROM mcr.microsoft.com/dotnet/runtime-deps:8.0 AS base
WORKDIR /app
EXPOSE 8080
# runtime-deps does not pre-set ASPNETCORE_HTTP_PORTS (unlike the aspnet image), so set it here
ENV ASPNETCORE_HTTP_PORTS=8080


# Build stage: SDK + native toolchain required to compile the AOT binary on Linux
FROM mcr.microsoft.com/dotnet/sdk:8.0 AS build
RUN apt-get update \
  && apt-get install -y --no-install-recommends clang zlib1g-dev \
  && rm -rf /var/lib/apt/lists/*
ARG BUILD_CONFIGURATION=Release
WORKDIR /src
COPY ["WebApplication1.csproj", "."]
RUN dotnet restore "./WebApplication1.csproj"
COPY . .
WORKDIR "/src/."
RUN dotnet build "./WebApplication1.csproj" -c $BUILD_CONFIGURATION -o /app/build

# Publish stage: produce the native AOT binary
FROM build AS publish
ARG BUILD_CONFIGURATION=Release
RUN dotnet publish "./WebApplication1.csproj" -c $BUILD_CONFIGURATION -o /app/publish

# Final stage: copy only the native binary — no dotnet runtime needed
FROM base AS final
WORKDIR /app
COPY --from=publish /app/publish .
# Ensure execute permission (preserved from publish, but explicit for safety)
RUN chmod +x WebApplication1
# Run as non-root for ACA / security best practice
RUN adduser --disabled-password --gecos "" appuser
USER appuser
ENTRYPOINT ["./WebApplication1"]
# ── Build stage ──────────────────────────────────────────
FROM mcr.microsoft.com/dotnet/sdk:8.0 AS build
WORKDIR /src

# Copy project files first for layer caching
COPY ["ADOGenerator.WebApi/ADOGenerator.WebApi.csproj", "ADOGenerator.WebApi/"]
COPY ["API/API.csproj", "API/"]
COPY ["ADOGenerator/ADOGenerator.csproj", "ADOGenerator/"]
RUN dotnet restore "ADOGenerator.WebApi/ADOGenerator.WebApi.csproj"

# Copy everything else
COPY . .

# Build
WORKDIR "/src/ADOGenerator.WebApi"
RUN dotnet build -c Release -o /app/build

# ── Publish stage ────────────────────────────────────────
FROM build AS publish
RUN dotnet publish -c Release -o /app/publish /p:UseAppHost=false

# ── Runtime stage ────────────────────────────────────────
FROM mcr.microsoft.com/dotnet/aspnet:8.0 AS runtime
WORKDIR /app

EXPOSE 5000

ENV ASPNETCORE_URLS=http://+:5000
ENV ASPNETCORE_ENVIRONMENT=Production

COPY --from=publish /app/publish .

ENTRYPOINT ["dotnet", "ADOGenerator.WebApi.dll"]

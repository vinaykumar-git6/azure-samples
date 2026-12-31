# Azure DevOps Demo Generator – Web API

REST API wrapper around the Azure DevOps Demo Generator CLI tool. Instead of interactive console prompts, you call HTTP endpoints to create demo projects and generate template artifacts.

## Quick Start

### Run locally

```bash
cd src/ADOGenerator.WebApi
dotnet run
```

Swagger UI opens at **http://localhost:5000**.

### Run with Docker

```bash
cd src
docker compose up --build
```

## API Endpoints

| Method | Endpoint                              | Description                                           |
| ------ | ------------------------------------- | ----------------------------------------------------- |
| GET    | `/api/demogenerator/health`           | Health check                                          |
| GET    | `/api/demogenerator/templates`        | List all available demo templates                     |
| POST   | `/api/demogenerator/projects/list`    | List projects in an Azure DevOps organization         |
| POST   | `/api/demogenerator/projects/create`  | Create a new project from a template                  |
| POST   | `/api/demogenerator/projects/analyze` | Analyze an existing project structure                 |
| POST   | `/api/demogenerator/artifacts/generate` | Generate template artifacts from an existing project |

## Example – Create a project

```bash
curl -X POST http://localhost:5000/api/demogenerator/projects/create \
  -H "Content-Type: application/json" \
  -d '{
    "auth": {
      "accessToken": "<YOUR_PAT>",
      "organizationName": "contoso",
      "authScheme": "Basic"
    },
    "projectName": "MyDemoProject",
    "templateName": "SmartHotel360",
    "acceptExtensionLicense": true
  }'
```

### Response

```json
{
  "success": true,
  "trackingId": "a1b2c3d4",
  "projectName": "MyDemoProject",
  "message": "Project created successfully.",
  "logs": ["Template 'SmartHotel360' resolved to folder ...", "Project MyDemoProject created", ...],
  "errors": []
}
```

## Example – Generate artifacts from an existing project

```bash
curl -X POST http://localhost:5000/api/demogenerator/artifacts/generate \
  -H "Content-Type: application/json" \
  -d '{
    "auth": {
      "accessToken": "<YOUR_PAT>",
      "organizationName": "contoso",
      "authScheme": "Basic"
    },
    "projectId": "xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx",
    "projectName": "ExistingProject",
    "overwriteExisting": true
  }'
```

## Authentication

The API supports two auth schemes:

| Scheme   | Description                        | `authScheme` value |
| -------- | ---------------------------------- | ------------------ |
| PAT      | Personal Access Token              | `Basic`            |
| OAuth    | Bearer token (device-code / OAuth) | `Bearer`           |

Pass credentials **per-request** in the `auth` block; the API itself is stateless.

## Configuration

Edit `appsettings.json` to set Azure AD app registration details (`clientId`, `tenantId`, `scopes`) or API version overrides.

## Project Structure

```
ADOGenerator.WebApi/
├── Contracts/          # Request/response DTOs
├── Controllers/        # REST controllers
├── Infrastructure/     # Log collector, extensions
├── Services/           # DemoGeneratorService (orchestration)
├── Properties/         # launchSettings.json
├── Program.cs          # ASP.NET Core host
├── appsettings.json    # Configuration
├── Dockerfile          # Container image
└── ADOGenerator.WebApi.csproj
```

The WebApi project shares source files (models, services) from the original `ADOGenerator` CLI project via MSBuild linked-file includes. No code duplication.

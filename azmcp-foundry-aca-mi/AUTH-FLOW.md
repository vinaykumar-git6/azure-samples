# Authentication Flow — Foundry Agent → MCP Server → Azure Storage

This document explains the end-to-end OAuth 2.0 authentication flow for this deployment,
using the actual resource values from the live environment.

---

## Architecture Overview

```
┌─────────────────────────────────────────────────────────────────────┐
│               Microsoft Entra ID                                    │
│               Tenant: 16b3c013-d300-468d-ac64-7eda0820b6d3         │
│                                                                     │
│  App Registration: "Azure MCP Storage Server API"                  │
│  ├── appId (client_id) : 500a9437-83b3-4531-9dff-c41a5fa4270b      │
│  ├── audience (uri)    : api://500a9437-83b3-4531-9dff-c41a5fa4270b│
│  └── App Role          : Mcp.Tools.ReadWrite.All                   │
│                          (id: 2eaf905e-6546-58bb...)               │
└─────┬────────────────────────────────────────────┬─────────────────┘
      │                                            │
      │ Step 1                                     │ Step 3
      │ Foundry MI asks:                           │ MCP Server asks:
      │ "Give me a token for                       │ "Is this token valid?"
      │  api://500a9437..."                        │
      ▼                                            ▼
┌─────────────────┐                 ┌──────────────────────────────────┐
│  Foundry Agent  │                 │  Container App (MCP Server)      │
│  Project MI     │─── Step 2 ─────▶│  azure-mcp-storage-server        │
│                 │  Authorization:  │  .ambitiousgrass-2f433ee9        │
│  (has           │  Bearer <token> │  .uaenorth.azurecontainerapps.io │
│  Mcp.Tools.     │                 │                                  │
│  ReadWrite.All  │                 │  AzureAd__Instance  = https://   │
│  role assigned) │                 │    login.microsoftonline.com/    │
│                 │                 │  AzureAd__TenantId  =            │
│  In Foundry UI: │                 │    16b3c013-d300...              │
│  Auth = Entra   │                 │  AzureAd__ClientId  =            │
│  Audience =     │                 │    500a9437-83b3...  ◀── checks  │
│  500a9437...    │                 │                         aud here │
└─────────────────┘                 └──────────────┬───────────────────┘
                                                   │ Step 4 (outbound)
                                                   │ System MI:
                                                   │ c06663a0-4edf-4fc2...
                                                   ▼
                                    ┌──────────────────────────────────┐
                                    │  Azure Storage Account           │
                                    │  (Storage Blob Data Reader)      │
                                    └──────────────────────────────────┘
```

---

## Resource Reference

| Resource | Value |
|---|---|
| Tenant ID | `16b3c013-d300-468d-ac64-7eda0820b6d3` |
| App Registration Name | `Azure MCP Storage Server API` |
| App Registration Client ID | `500a9437-83b3-4531-9dff-c41a5fa4270b` |
| Audience URI | `api://500a9437-83b3-4531-9dff-c41a5fa4270b` |
| App Role | `Mcp.Tools.ReadWrite.All` |
| App Role ID | `2eaf905e-6546-58bb-be2c-596349182b2f` |
| Container App URL | `https://azure-mcp-storage-server.ambitiousgrass-2f433ee9.uaenorth.azurecontainerapps.io` |
| Container App MI (Principal ID) | `c06663a0-4edf-4fc2-98dc-0daf086a3dc2` |

---

## Step-by-Step Flow

### Step 1 — Foundry requests a token from Entra ID

Foundry's **Project Managed Identity** calls the Entra token endpoint:

```
POST https://login.microsoftonline.com/16b3c013-d300-468d-ac64-7eda0820b6d3/oauth2/v2.0/token

grant_type = client_credentials
scope      = api://500a9437-83b3-4531-9dff-c41a5fa4270b/.default
```

Entra checks: *"Does this Foundry MI have the `Mcp.Tools.ReadWrite.All` role assigned on this App Registration?"*

- **Yes** → issues a signed JWT token
- **No** → returns `401 Unauthorized`

> This role assignment is done by `foundry-role-assignment-entraapp.bicep` at deploy time.

---

### Step 2 — Foundry calls the MCP Server with the token

Foundry sends the MCP request with the Bearer token in the `Authorization` header:

```http
POST https://azure-mcp-storage-server.ambitiousgrass-2f433ee9.uaenorth.azurecontainerapps.io/mcp
Authorization: Bearer eyJ0eXAiOiJKV1Qi...
Content-Type: application/json

{ "jsonrpc": "2.0", "method": "tools/call", "params": { ... } }
```

The decoded JWT token contains:

```json
{
  "aud": "api://500a9437-83b3-4531-9dff-c41a5fa4270b",
  "iss": "https://sts.windows.net/16b3c013-d300-468d-ac64-7eda0820b6d3/",
  "roles": ["Mcp.Tools.ReadWrite.All"],
  "appid": "<foundry-project-MI-client-id>"
}
```

In the **Foundry UI**, this is configured as:
- **Authentication**: Microsoft Entra → Project Managed Identity
- **Audience**: `500a9437-83b3-4531-9dff-c41a5fa4270b`

---

### Step 3 — MCP Server validates the token

The MCP Server uses its `AzureAd__*` environment variables to validate the incoming token:

| Environment Variable | Value | What it checks |
|---|---|---|
| `AzureAd__Instance` | `https://login.microsoftonline.com/` | Token endpoint base |
| `AzureAd__TenantId` | `16b3c013-d300-468d-ac64-7eda0820b6d3` | Token must be from this tenant |
| `AzureAd__ClientId` | `500a9437-83b3-4531-9dff-c41a5fa4270b` | Token `aud` must match this |

All three must pass. The server also verifies `roles` contains `Mcp.Tools.ReadWrite.All`.

✅ Passes → request is processed  
❌ Fails → `401 Unauthorized`

---

### Step 4 — MCP Server accesses Azure Storage (outbound)

The Container App has a **System-assigned Managed Identity** (`c06663a0-4edf-4fc2-98dc-0daf086a3dc2`).

This identity was granted at deploy time (`aca-role-assignment-resource-storage.bicep`):
- `Reader` — read storage account properties
- `Storage Blob Data Reader` — read blob data

The server uses `AZURE_TOKEN_CREDENTIALS=managedidentitycredential` — it automatically picks up the Container App's MI via `DefaultAzureCredential`. **No keys or secrets needed.**

---

## Two Auth Legs — Summary

| | Inbound (Foundry → MCP) | Outbound (MCP → Storage) |
|---|---|---|
| **Who authenticates** | Foundry Project MI | Container App System MI |
| **Mechanism** | OAuth 2.0 Bearer token | Managed Identity (automatic) |
| **Authorization check** | App Role: `Mcp.Tools.ReadWrite.All` | RBAC: `Storage Blob Data Reader` |
| **Configured by** | `foundry-role-assignment-entraapp.bicep` | `aca-role-assignment-resource-storage.bicep` |
| **Secrets required** | None | None |

> **Key principle**: Entra ID is the single source of truth for both legs. No passwords, no API keys, no shared secrets anywhere in the chain.

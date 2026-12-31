# Configure Azure Blob / ADLS Backup with Cross Region Backup (CRB)

## Overview

`configure-backup-blob.ps1` automates end-to-end Azure Backup configuration for **Azure Blob Storage** and **Azure Data Lake Storage Gen2 (ADLS)** with **Cross Region Backup** enabled on the vault.

The script follows the engineering team's onboarding requirements:

| Step | What the script does |
|------|----------------------|
| 1 | Ensures the `dataprotection` Azure CLI extension is installed |
| 2 | Sets the active subscription |
| 3 | Creates (or reuses) a Backup Vault with SystemAssigned identity, then enables **Cross Region Backup** via `crossRegionBackupSettings` REST API (`2025-08-15-preview`) with GeoRedundant storage |
| 4 | Creates the backup policy (30-day operational store + 90-day vault store, daily schedule) |
| 5 | Assigns required RBAC roles (`Reader` + `Storage Account Backup Contributor`) to the vault MSI |
| 6 | Fetches containers and SA location, builds the backup instance body, and creates it via `az rest PUT` (API `2023-11-01`) |
| 7 | Verifies the protection state reaches `ProtectionConfigured` |

> **API versions used:**
> - Vault CRB enablement: `2025-08-15-preview` (preview — `crossRegionBackupSettings`)
> - Backup instance creation: `2023-11-01` (GA)
> - Backup policy and other operations: standard `az dataprotection` CLI defaults

---

## Prerequisites

- **Azure CLI** installed and authenticated (`az login`)
- PowerShell 7+ (pwsh) or Windows PowerShell 5.1
- Contributor access on the vault resource group
- Owner or User Access Administrator access on the storage account (for role assignment)
- The vault resource group must already exist before running the script
- The storage account must already exist and contain at least one blob container

---

## Parameters

| Parameter | Required | Description |
|-----------|----------|-------------|
| `-VaultRegion` | Yes | Azure region where the backup vault will be created (e.g., `eastus2`, `eastasia`, `swedencentral`) |
| `-StorageAccountId` | Yes | Full ARM resource ID of the storage account to protect |
| `-VaultResourceGroup` | Yes | Existing resource group for the backup vault |
| `-Subscription` | Yes | Subscription ID (must contain both the vault and the storage account) |
| `-VaultName` | No | Name of the backup vault. Defaults to `test-vault-<VaultRegion>` |
| `-Tags` | No | Hashtable of Azure resource tags. Default: `@{ "createdby" = "configure-backup-blob" }` |
| `-SkipPermissions` | No | Switch — skip RBAC role assignment if you have already set up permissions manually |
| `-DatasourceType` | No | `Blob` (default) or `ADLS`. Controls the datasource type strings used in policy and backup instance |

---

## Usage

### Standard Azure Blob Storage — Cross Region Backup

```powershell
.\configure-backup-blob.ps1 `
    -VaultRegion eastus2 `
    -StorageAccountId "/subscriptions/<sub-id>/resourceGroups/<sa-rg>/providers/Microsoft.Storage/storageAccounts/<sa-name>" `
    -VaultResourceGroup "<vault-rg>" `
    -Subscription "<sub-id>" `
    -VaultName "<vault-name>"
```

### Azure Data Lake Storage Gen2 (ADLS) — Cross Region Backup

```powershell
.\configure-backup-blob.ps1 `
    -VaultRegion eastasia `
    -StorageAccountId "/subscriptions/<sub-id>/resourceGroups/<sa-rg>/providers/Microsoft.Storage/storageAccounts/<adls-sa-name>" `
    -VaultResourceGroup "<vault-rg>" `
    -Subscription "<sub-id>" `
    -VaultName "<vault-name>" `
    -DatasourceType ADLS
```

### Skip permission setup (permissions pre-configured)

```powershell
.\configure-backup-blob.ps1 `
    -VaultRegion eastus2 `
    -StorageAccountId "/subscriptions/<sub-id>/resourceGroups/<sa-rg>/providers/Microsoft.Storage/storageAccounts/<sa-name>" `
    -VaultResourceGroup "<vault-rg>" `
    -Subscription "<sub-id>" `
    -SkipPermissions
```

---

## Cross Region Backup — Vault Setting Detail

The script uses the following REST API call to enable Cross Region Backup on the vault (run after vault creation/verification):

**API Version:** `2025-08-15-preview`  
**Method:** `PUT`  
**URL:**
```
https://management.azure.com/subscriptions/{subscriptionId}/resourceGroups/{resourceGroupName}/providers/Microsoft.DataProtection/backupVaults/{vaultName}?api-version=2025-08-15-preview
```

**Body (key property):**
```json
{
  "location": "<vault-region>",
  "identity": { "type": "SystemAssigned" },
  "properties": {
    "storageSettings": [
      { "datastoreType": "VaultStore", "type": "GeoRedundant" }
    ],
    "crossRegionBackupSettings": "Enabled",
    "securitySettings": {
      "softDeleteSettings": {
        "state": "On",
        "retentionDurationInDays": 14
      }
    }
  }
}
```

> **Note:** `crossRegionBackupSettings` is the property name used by the `2025-08-15-preview` API. The vault storage type is set to `GeoRedundant` (required for CRB).

---

## Datasource Location Requirement

For Blob and ADLS backup instances, the `resourceLocation` field in both `dataSourceInfo` and `dataSourceSetInfo` **must match the storage account's actual Azure region**, not the vault region. The script automatically fetches the storage account location via `az storage account show` and uses it when building the backup instance payload.

### Backup Instance REST Body Structure

The backup instance is created via `az rest --method PUT` (API version `2023-11-01`). Key fields:

| Field | `dataSourceInfo` | `dataSourceSetInfo` |
|-------|-----------------|--------------------|
| `resourceID` | Storage Account ARM ID | Storage Account ARM ID |
| `resourceName` | Storage Account name | Storage Account name |
| `resourceType` | `Microsoft.Storage/storageAccounts` | `Microsoft.Storage/storageAccounts` |
| `datasourceType` | `Microsoft.Storage/storageAccounts/blobServices` | `Microsoft.Storage/storageAccounts/blobServices` |
| `resourceLocation` | SA location (e.g., `uaenorth`) | SA location |

The backup instance name follows the pattern: `{saName}-{saName}-blob`.

> **Important:** Both `dataSourceInfo` and `dataSourceSetInfo` point to the **storage account root** (not `blobServices/default`). The `resourceType` is `Microsoft.Storage/storageAccounts` for both. Only `datasourceType` uses the `blobServices` child type.

---

## Datasource Types

| `-DatasourceType` | `datasourceType` used in policy & backup instance |
|-------------------|---------------------------------------------------|
| `Blob` (default) | `Microsoft.Storage/storageAccounts/blobServices` |
| `ADLS` | `Microsoft.Storage/storageAccounts/adlsBlobServices` |

---

## RBAC Roles Assigned

| Identity | Role | Scope | Purpose |
|----------|------|-------|--------|
| Vault MSI | `Reader` | Storage Account | Read role assignments during backup validation |
| Vault MSI | `Storage Account Backup Contributor` | Storage Account | Data plane backup operations |

Both roles are required. Use `-SkipPermissions` if both are already assigned.

---

## Backup Policy Created

| Setting | Value |
|---------|-------|
| Policy name (Blob) | `Blob-Backup-Policy-30dOp-90dVault` |
| Policy name (ADLS) | `ADLS-Backup-Policy-30dOp-90dVault` |
| Operational store retention | 30 days |
| Vault store retention | 90 days |
| Schedule | Daily (00:00 UTC) |
| Copy to vault | Immediate |

---

## Troubleshooting

**Unknown CLI command or missing parameter errors**
```powershell
az upgrade
az extension remove --name dataprotection
az extension add --name dataprotection
```

**Validate-for-backup fails with `UserErrorMissingRequiredPermissions`**  
Ensure the vault MSI has **both** the `Reader` role and the `Storage Account Backup Contributor` role on the storage account. The `Reader` role is required so the vault can read role assignments during validation. Wait 1–2 minutes after role assignment propagation before retrying.

**`regionOfChoiceSettings` or `crossRegionBackupSettings` returns an error**  
Verify you are using API version `2025-08-15-preview`. The feature may not be available in all regions during preview. The vault storage type must be `GeoRedundant` for CRB to work.

**Storage account location mismatch error**  
The `resourceLocation` in the backup instance must match the storage account region exactly. The script fetches this automatically — if the fetch fails, confirm you have `Reader` access on the storage account.

**Protection state stays at `ConfiguringProtection`**  
The transition from `ConfiguringProtection` to `ProtectionConfigured` typically takes 30–60 seconds. The script waits 30 seconds before checking. If still configuring, re-run the verification command manually:
```powershell
az dataprotection backup-instance list `
    --vault-name <vault-name> `
    --resource-group <vault-rg> `
    --subscription <sub-id> `
    --query "[].{name:properties.friendlyName, state:properties.currentProtectionState}" `
    -o table
```

---

## Reference Links

- [Azure Backup REST API - Operation Groups](https://learn.microsoft.com/en-us/rest/api/dataprotection/operation-groups?view=rest-dataprotection-2025-07-01)
- [Backup Vaults - Create or Update](https://learn.microsoft.com/en-us/rest/api/dataprotection/backup-vaults/create-or-update?view=rest-dataprotection-2025-07-01)
- [Backup Instances API](https://learn.microsoft.com/en-us/rest/api/dataprotection/backup-instances?view=rest-dataprotection-2025-07-01)

---

## Validated Test Results

End-to-end test passed with cross-region setup: vault in `swedencentral`, storage account in `uaenorth`.

| Resource | Name | Details |
|----------|------|---------|
| Vault RG | `aarifcrb-rg` | swedencentral |
| Backup Vault | `aarifcrb-vault` | swedencentral · GeoRedundant · CRB Enabled |
| SA RG | `aarifcrb-sa-rg` | uaenorth |
| Storage Account | `aarifcrbsa01` | uaenorth · Standard_LRS |
| Containers | `awsdocs` · `azuredocs` · `documents` · `etihad-receipts` · `oracleclouddocs` | |
| Backup Policy | `aarifcrb-blob-policy` | 30d operational + 7d vaulted · Daily |
| Backup Instance | `aarifcrbsa01-aarifcrbsa01-blob` | ProtectionConfigured |

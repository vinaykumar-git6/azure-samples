<#
.SYNOPSIS
    Configure Azure Blob Storage backup end-to-end using standard az dataprotection CLI commands.

.DESCRIPTION
    1. Ensures dataprotection CLI extension is installed
    2. Creates a backup vault (LRS, SystemAssigned) in the specified region (existing RG only)
    3. Enables Cross Region Backup (crossRegionBackupSettings) on the vault via REST API (2025-08-15-preview)
    4. Creates a blob/ADLS backup policy (30d op-store + 90d vault-store, daily)
    5. Assigns permissions (vault MSI on storage account)
    6. Creates backup instance via az rest PUT and verifies protection state

.PARAMETER VaultRegion
    Azure region for backup vault (e.g., swedencentral, eastus2euap)

.PARAMETER StorageAccountId
    Full ARM resource ID of the Azure Storage Account to protect

.PARAMETER VaultResourceGroup
    Resource group containing the backup vault (must already exist)

.PARAMETER Subscription
    Subscription ID

.PARAMETER VaultName
    Name of the backup vault (default: test-vault-<region>)

.PARAMETER Tags
    Hashtable of tags (default: standard test tags)

.PARAMETER SkipPermissions
    Skip role assignment setup

.PARAMETER DatasourceType
    Datasource type: 'Blob' (standard Azure Blob Storage) or 'ADLS' (Azure Data Lake Storage Gen2 / hierarchical namespace).
    Default: Blob

.EXAMPLE
    .\configure-backup-blob.ps1 `
        -VaultRegion eastus2 `
        -StorageAccountId "/subscriptions/<sub-id>/resourceGroups/<sa-rg>/providers/Microsoft.Storage/storageAccounts/<sa-name>" `
        -VaultResourceGroup "<vault-rg>" `
        -Subscription "<sub-id>" `
        -VaultName "<vault-name>"

.EXAMPLE
    # ADLS (Azure Data Lake Storage Gen2) backup
    .\configure-backup-blob.ps1 `
        -VaultRegion eastasia `
        -StorageAccountId "/subscriptions/<sub-id>/resourceGroups/<sa-rg>/providers/Microsoft.Storage/storageAccounts/<adls-sa-name>" `
        -VaultResourceGroup "<vault-rg>" `
        -Subscription "<sub-id>" `
        -VaultName "<vault-name>" `
        -DatasourceType ADLS

.NOTES
    TROUBLESHOOTING - If failures appear to be caused by Azure CLI issues (e.g. unknown commands,
    missing parameters, or extension errors), try the following steps:

    1. Upgrade the Azure CLI to the latest version:
         az upgrade

    2. Remove and reinstall the dataprotection extension:
         az extension remove --name dataprotection
         az extension add --name dataprotection

    3. Re-run the script after the above steps.
#>

param(
    [Parameter(Mandatory=$true)]
    [string]$VaultRegion,

    [Parameter(Mandatory=$true)]
    [string]$StorageAccountId,

    [Parameter(Mandatory=$true)]
    [string]$VaultResourceGroup,

    [Parameter(Mandatory=$true)]
    [string]$Subscription,

    [string]$VaultName = "",

    [hashtable]$Tags = @{
        "createdby" = "configure-backup-blob"
    },

    [switch]$SkipPermissions,

    [ValidateSet("Blob", "ADLS")]
    [string]$DatasourceType = "Blob"
)

$ErrorActionPreference = "Stop"
if (-not $VaultName) { $VaultName = "test-vault-$VaultRegion" }

# Determine datasource-specific settings based on DatasourceType
if ($DatasourceType -eq "ADLS") {
    $policyName                = "ADLS-Backup-Policy-30dOp-90dVault"
    $datasourceTypeStr         = "Microsoft.Storage/storageAccounts/adlsBlobServices"
    $datasourceResourceTypeStr = "microsoft.storage/storageAccounts"
} else {
    $policyName                = "Blob-Backup-Policy-30dOp-90dVault"
    $datasourceTypeStr         = "Microsoft.Storage/storageAccounts/blobServices"
    $datasourceResourceTypeStr = "Microsoft.Storage/storageAccounts/blobServices"
}

# Extract storage account details from ARM ID
$saParts = $StorageAccountId -split '/'
$saSubscription = $saParts[2]
$saRg = $saParts[4]
$saName = $saParts[8]

# Validate storage account and vault are in the same subscription
if ($saSubscription -ne $Subscription) {
    Write-Host "ERROR: Storage account subscription ($saSubscription) does not match the vault subscription ($Subscription)." -ForegroundColor Red
    Write-Host "This script requires the storage account and backup vault to be in the same subscription." -ForegroundColor Red
    exit 1
}

Write-Host "============================================" -ForegroundColor Cyan
Write-Host "  Configure Azure Blob/ADLS Backup E2E Script ($DatasourceType)" -ForegroundColor Cyan
Write-Host "============================================" -ForegroundColor Cyan
Write-Host "Vault Region:     $VaultRegion"
Write-Host "Storage Account:  $saName"
Write-Host "Storage Acct RG:  $saRg"
Write-Host "Vault RG:         $VaultResourceGroup"
Write-Host "Subscription:     $Subscription"
Write-Host "Vault:            $VaultName"
Write-Host "Policy:           $policyName"
Write-Host ""

# ---- Step 1: Ensure CLI extension is installed ----
Write-Host "[1/7] Ensuring CLI extensions are installed..." -ForegroundColor Yellow

$prevEAP = $ErrorActionPreference
$ErrorActionPreference = "SilentlyContinue"

$dpVersion = az extension show -n dataprotection --query version -o tsv 2>$null
if ($dpVersion) {
    Write-Host "  dataprotection extension installed (v$dpVersion)"
} else {
    Write-Host "  Installing dataprotection extension..." -ForegroundColor Yellow
    az extension add -n dataprotection --yes 2>$null
    $dpVersion = az extension show -n dataprotection --query version -o tsv 2>$null
    Write-Host "  dataprotection extension installed (v$dpVersion)" -ForegroundColor Green
}

$ErrorActionPreference = $prevEAP

# ---- Step 2: Set Subscription ----
Write-Host ""
Write-Host "[2/7] Setting subscription..." -ForegroundColor Yellow
az account set -s $Subscription 2>$null
$currentSub = az account show --query id -o tsv 2>$null
Write-Host "  Active subscription: $currentSub"

# ---- Step 3: Create Backup Vault ----
Write-Host ""
Write-Host "[3/7] Creating backup vault: $VaultName in $VaultRegion..." -ForegroundColor Yellow

# Verify vault resource group exists (do not create)
$existingRg = az group show --name $VaultResourceGroup --query name -o tsv 2>$null
if ($existingRg -ne $VaultResourceGroup) {
    Write-Host "  ERROR: Resource group '$VaultResourceGroup' does not exist. Please provide an existing resource group." -ForegroundColor Red
    exit 1
} else {
    Write-Host "  Resource group '$VaultResourceGroup' found"
}

$existingVault = az dataprotection backup-vault show -g $VaultResourceGroup --vault-name $VaultName --query name -o tsv 2>$null
if ($existingVault -eq $VaultName) {
    Write-Host "  Vault already exists, skipping creation"
} else {
    $createArgs = @(
        "dataprotection", "backup-vault", "create",
        "-g", $VaultResourceGroup,
        "--vault-name", $VaultName,
        "-l", $VaultRegion,
        "--storage-settings", "datastore-type=VaultStore", "type=LocallyRedundant",
        "--mi-system-assigned",
        "--soft-delete-state", "On",
        "-o", "none"
    )
    if ($Tags.Count -gt 0) {
        $createArgs += "--tags"
        $Tags.GetEnumerator() | ForEach-Object { $createArgs += "$($_.Key)=$($_.Value)" }
    }
    az @createArgs

    if ($LASTEXITCODE -ne 0) {
        Write-Host "  ERROR: Failed to create vault" -ForegroundColor Red
        exit 1
    }
    Write-Host "  Vault created successfully" -ForegroundColor Green
}

# Enable Cross Region Backup (crossRegionBackupSettings) via REST API (2025-08-15-preview)
Write-Host "  Enabling Cross Region Backup (crossRegionBackupSettings) via REST API..." -ForegroundColor Yellow
$crbApiVersion = "2025-08-15-preview"
$vaultResourceId = "/subscriptions/$Subscription/resourceGroups/$VaultResourceGroup/providers/Microsoft.DataProtection/BackupVaults/$VaultName"
$crbUrl = "https://management.azure.com${vaultResourceId}?api-version=$crbApiVersion"

$crbBody = @{
    location   = $VaultRegion
    identity   = @{ type = "SystemAssigned" }
    properties = @{
        storageSettings = @(@{
            datastoreType = "VaultStore"
            type          = "GeoRedundant"
        })
        crossRegionBackupSettings = "Enabled"
        securitySettings = @{
            softDeleteSettings = @{
                state                   = "On"
                retentionDurationInDays = 14
            }
        }
    }
} | ConvertTo-Json -Depth 10

$crbBodyFile = "$env:TEMP\vault_crb.json"
$crbBody | Out-File -FilePath $crbBodyFile -Encoding utf8

az rest --method PUT `
    --url $crbUrl `
    --body "@$crbBodyFile" `
    --headers "Content-Type=application/json" -o none 2>$null
Remove-Item $crbBodyFile -Force -ErrorAction SilentlyContinue

if ($LASTEXITCODE -eq 0) {
    Write-Host "  Cross Region Backup (crossRegionBackupSettings) enabled" -ForegroundColor Green
} else {
    Write-Host "  Warning: Could not enable Cross Region Backup (may not be supported in $VaultRegion)" -ForegroundColor DarkYellow
}

$vaultJson = az dataprotection backup-vault show -g $VaultResourceGroup --vault-name $VaultName -o json 2>$null
$vault = $vaultJson | ConvertFrom-Json
$vaultId = $vault.id
$vaultPrincipalId = $vault.identity.principalId
Write-Host "  Vault ID: $vaultId"
Write-Host "  Vault MSI Principal ID: $vaultPrincipalId"

# ---- Step 4: Create Backup Policy ----
Write-Host ""
Write-Host "[4/7] Creating backup policy: $policyName..." -ForegroundColor Yellow

$existingPolicy = az dataprotection backup-policy show -g $VaultResourceGroup --vault-name $VaultName -n $policyName --query name -o tsv 2>$null
if ($existingPolicy -eq $policyName) {
    Write-Host "  Policy already exists, skipping creation"
} else {
    $policyJson = @{
        objectType      = "BackupPolicy"
        datasourceTypes = @($datasourceTypeStr)
        policyRules     = @(
            # Retention rule for OperationalStore (30 days)
            @{
                isDefault  = $true
                lifecycles = @(
                    @{
                        deleteAfter                 = @{ duration = "P30D"; objectType = "AbsoluteDeleteOption" }
                        sourceDataStore             = @{ dataStoreType = "OperationalStore"; objectType = "DataStoreInfoBase" }
                        targetDataStoreCopySettings = @()
                    }
                )
                name       = "Default_OperationalStore"
                objectType = "AzureRetentionRule"
            },
            # Retention rule for VaultStore (90 days)
            @{
                isDefault  = $true
                lifecycles = @(
                    @{
                        deleteAfter                 = @{ duration = "P90D"; objectType = "AbsoluteDeleteOption" }
                        sourceDataStore             = @{ dataStoreType = "VaultStore"; objectType = "DataStoreInfoBase" }
                        targetDataStoreCopySettings = @()
                    }
                )
                name       = "Default"
                objectType = "AzureRetentionRule"
            },
            # Backup schedule rule — targets VaultStore, daily cadence
            @{
                backupParameters = @{ backupType = "Discrete"; objectType = "AzureBackupParams" }
                dataStore        = @{ dataStoreType = "VaultStore"; objectType = "DataStoreInfoBase" }
                name             = "BackupDaily"
                objectType       = "AzureBackupRule"
                trigger          = @{
                    objectType      = "ScheduleBasedTriggerContext"
                    schedule        = @{
                        repeatingTimeIntervals = @("R/2024-01-01T00:00:00+00:00/P1D")
                        timeZone               = "Coordinated Universal Time"
                    }
                    taggingCriteria = @(
                        @{
                            isDefault       = $true
                            tagInfo         = @{ id = "Default_"; tagName = "Default" }
                            taggingPriority = 99
                        }
                    )
                }
            }
        )
    } | ConvertTo-Json -Depth 20 -Compress

    $policyFile = [System.IO.Path]::GetTempFileName() + ".json"
    $policyJson | Set-Content -Path $policyFile -Encoding utf8

    az dataprotection backup-policy create `
        -g $VaultResourceGroup `
        --vault-name $VaultName `
        -n $policyName `
        --policy "@$policyFile" `
        -o none 2>$null

    Remove-Item $policyFile -Force -ErrorAction SilentlyContinue

    if ($LASTEXITCODE -ne 0) {
        Write-Host "  ERROR: Failed to create policy" -ForegroundColor Red
        exit 1
    }
    Write-Host "  Policy created successfully" -ForegroundColor Green
}

$policyId = az dataprotection backup-policy show -g $VaultResourceGroup --vault-name $VaultName -n $policyName --query id -o tsv 2>$null
Write-Host "  Policy ID: $policyId"

# ---- Step 5: Assign Permissions ----
if (-not $SkipPermissions) {
    Write-Host ""
    Write-Host "[5/7] Setting up permissions..." -ForegroundColor Yellow

    function Assign-RoleIfMissing {
        param($Role, $Assignee, $Scope, $Label)
        $existing = az role assignment list --assignee $Assignee --role $Role --scope $Scope -o json 2>$null | ConvertFrom-Json
        if ($existing -and $existing.Count -gt 0) {
            Write-Host "  [OK] $Label - $Role already assigned" -ForegroundColor DarkGray
        } else {
            az role assignment create --role $Role --assignee-object-id $Assignee --assignee-principal-type ServicePrincipal --scope $Scope -o none 2>$null
            Write-Host "  [+] $Label - $Role assigned" -ForegroundColor Green
        }
    }

    # Vault MSI requires Reader on the storage account (to read role assignments during validation)
    Assign-RoleIfMissing -Role "Reader" -Assignee $vaultPrincipalId -Scope $StorageAccountId -Label "Vault MSI on Storage Account (Reader)"
    # Vault MSI requires Storage Account Backup Contributor on the storage account (data plane backup operations)
    Assign-RoleIfMissing -Role "Storage Account Backup Contributor" -Assignee $vaultPrincipalId -Scope $StorageAccountId -Label "Vault MSI on Storage Account (Backup Contributor)"
} else {
    Write-Host ""
    Write-Host "[5/7] Skipping permission setup (-SkipPermissions)" -ForegroundColor Yellow
}

# ---- Step 6: Configure Backup Instance via REST PUT ----
Write-Host ""
Write-Host "[6/7] Creating backup instance via REST PUT..." -ForegroundColor Yellow

# Step 6a: Fetch container list from the storage account
Write-Host "  Fetching containers from storage account: $saName..." -ForegroundColor Yellow
$prevEAP = $ErrorActionPreference
$ErrorActionPreference = "SilentlyContinue"
$containers = az storage container list `
    --account-name $saName `
    --subscription $Subscription `
    --auth-mode login `
    --query "[].name" `
    -o json 2>$null | ConvertFrom-Json
$ErrorActionPreference = $prevEAP

if (-not $containers -or $containers.Count -eq 0) {
    Write-Host "  ERROR: No containers found in storage account '$saName'. At least one container must exist to configure blob backup." -ForegroundColor Red
    exit 1
}
Write-Host "  Found $($containers.Count) container(s): $($containers -join ', ')" -ForegroundColor Green

# Step 6b: Fetch storage account location
Write-Host "  Fetching storage account location for '$saName'..." -ForegroundColor Yellow
$saDetails = az storage account show --name $saName --resource-group $saRg --subscription $Subscription -o json 2>$null | ConvertFrom-Json
if (-not $saDetails -or -not $saDetails.location) {
    Write-Host "  ERROR: Could not determine storage account location for '$saName'. Verify the StorageAccountId and your access." -ForegroundColor Red
    exit 1
}
$saLocation = $saDetails.location
Write-Host "  Storage Account Location: $saLocation" -ForegroundColor Green

# Step 6c: Build backup instance REST body and create via az rest PUT
$biName     = "$saName-$saName-blob"
$biApiVer   = "2023-11-01"
$biUrl      = "https://management.azure.com/subscriptions/$Subscription/resourceGroups/$VaultResourceGroup/providers/Microsoft.DataProtection/backupVaults/$VaultName/backupInstances/${biName}?api-version=$biApiVer"

$biBody = @{
    properties = @{
        objectType     = "BackupInstance"
        friendlyName   = $saName
        dataSourceInfo = @{
            objectType       = "Datasource"
            resourceID       = $StorageAccountId
            resourceUri      = $StorageAccountId
            resourceName     = $saName
            resourceType     = "Microsoft.Storage/storageAccounts"
            datasourceType   = $datasourceResourceTypeStr
            resourceLocation = $saLocation
        }
        dataSourceSetInfo = @{
            objectType       = "DatasourceSet"
            resourceID       = $StorageAccountId
            resourceUri      = $StorageAccountId
            resourceName     = $saName
            resourceType     = "Microsoft.Storage/storageAccounts"
            datasourceType   = $datasourceResourceTypeStr
            resourceLocation = $saLocation
        }
        policyInfo = @{
            policyId         = $policyId
            policyParameters = @{
                backupDatasourceParametersList = @(
                    @{
                        objectType     = "BlobBackupDatasourceParameters"
                        containersList = @($containers)
                    }
                )
            }
        }
    }
} | ConvertTo-Json -Depth 10

$biBodyFile = [System.IO.Path]::GetTempFileName() + ".json"
$biBody | Out-File -FilePath $biBodyFile -Encoding utf8

Write-Host "  Sending PUT request for backup instance: $biName" -ForegroundColor Yellow
az rest --method PUT `
    --url $biUrl `
    --body "@$biBodyFile" `
    --headers "Content-Type=application/json" `
    -o json 2>&1

$biExitCode = $LASTEXITCODE
Remove-Item $biBodyFile -Force -ErrorAction SilentlyContinue

if ($biExitCode -ne 0) {
    Write-Host ""
    Write-Host "============================================" -ForegroundColor Red
    Write-Host "  BACKUP INSTANCE CREATION FAILED (exit code: $biExitCode)" -ForegroundColor Red
    Write-Host "============================================" -ForegroundColor Red
    exit $biExitCode
}
Write-Host "  Backup instance creation request accepted" -ForegroundColor Green

# ---- Step 7: Verify Protection ----
Write-Host ""
Write-Host "[7/7] Verifying protection state..." -ForegroundColor Yellow
Write-Host "  Waiting 30 seconds for protection to configure..." -ForegroundColor DarkGray
Start-Sleep -Seconds 30

$verifyResult = az dataprotection backup-instance list `
    --vault-name $VaultName `
    --resource-group $VaultResourceGroup `
    --subscription $Subscription `
    --query "[?properties.friendlyName=='$saName'].{name:properties.friendlyName, state:properties.currentProtectionState}" `
    -o json 2>$null | ConvertFrom-Json

if ($verifyResult -and $verifyResult.Count -gt 0) {
    $protectionState = $verifyResult[0].state
    Write-Host "  Protection State: $protectionState" -ForegroundColor Cyan
    az dataprotection backup-instance list `
        --vault-name $VaultName `
        --resource-group $VaultResourceGroup `
        --subscription $Subscription `
        --query "[?properties.friendlyName=='$saName'].{name:properties.friendlyName, state:properties.currentProtectionState}" `
        -o table
} else {
    Write-Host "  Warning: Could not verify protection state. Check manually:" -ForegroundColor DarkYellow
    Write-Host "    az dataprotection backup-instance list --vault-name $VaultName --resource-group $VaultResourceGroup --subscription $Subscription -o table" -ForegroundColor DarkGray
}

Write-Host ""
Write-Host "============================================" -ForegroundColor Green
Write-Host "  BACKUP CONFIGURED SUCCESSFULLY" -ForegroundColor Green
Write-Host "============================================" -ForegroundColor Green

exit 0

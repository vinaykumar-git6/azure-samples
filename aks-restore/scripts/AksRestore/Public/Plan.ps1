Set-StrictMode -Version Latest

function Invoke-AksRestorePlan {
    <#
    .SYNOPSIS
        Plan stage (read-only): validates configuration and target readiness, selects the recovery point
        (n-1 by default), builds the restore request and validates it with Azure Backup. Nothing is restored.
    .DESCRIPTION
        All checks run before the stage fails, so one run reports every blocking issue. Artifacts written to
        -OutputDirectory: restore-plan.json, restore-config.json, restore-request.json, summary.md.
    .OUTPUTS
        The plan (the parsed contents of restore-plan.json).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string] $ConfigPath,
        [Parameter(Mandatory)][string] $OutputDirectory,
        [string] $SchemaPath = (Get-AksRestoreDefaultPath -Kind Schema),
        [ValidatePattern('^(config|n|n-\d{1,2})$')][string] $RecoveryPointSelection = 'config',
        [AllowEmptyString()][string] $RecoveryPointId = 'auto',
        [switch] $SkipValidation,
        [System.DateTimeOffset] $Now = [System.DateTimeOffset]::UtcNow
    )

    New-Item -ItemType Directory -Path $OutputDirectory -Force -WhatIf:$false | Out-Null
    $issues = [System.Collections.Generic.List[object]]::new()

    Write-AksRestoreLog -Level Section 'Loading target configuration'
    $loaded = Read-AksRestoreConfiguration -Path $ConfigPath -SchemaPath $SchemaPath
    $config = $loaded.Configuration
    $selectionOffset = ConvertFrom-RecoveryPointSelection $RecoveryPointSelection
    $offset = if ($null -ne $selectionOffset) { $selectionOffset } else { $config.recoveryPoint.offset }
    $pinned = Resolve-PinnedRecoveryPointId $RecoveryPointId
    $vaultArguments = @(Get-AksRestoreVaultArgument $config)
    $secondaryArguments = @(Get-AksRestoreSecondaryRegionArgument $config)
    $requested = if ($pinned) { "pinned recovery point $pinned" } elseif ($offset -eq 0) { 'n (latest)' } else { "n-$offset" }
    Write-AksRestoreLog "Target '$($config.name)': restore $requested from $($config.sourceDataStore) of '$($config.backupInstanceName)' into $($config.targetClusterResourceId)"

    Write-AksRestoreLog -Level Section 'Reading Backup vault, backup instance and target cluster'
    $context = Get-AksRestoreAzureContext -Configuration $config
    foreach ($issue in (Test-AksRestorePreflight -Configuration $config -VaultId $context.VaultId -BackupInstance $context.BackupInstance -TargetCluster $context.TargetCluster -BackupExtension $context.BackupExtension -TrustedAccessBinding $context.TrustedAccessBindings)) {
        $issues.Add($issue)
    }
    $restoreLocation = [string](Get-ObjectPropertyValue $context.TargetCluster 'location' '')

    $selection = $null
    if ($null -ne $context.BackupInstance) {
        Write-AksRestoreLog -Level Section "Selecting recovery point ($requested)"
        $points = @(Invoke-AzCli -Arguments (@('dataprotection', 'recovery-point', 'list', '--backup-instance-name', $config.backupInstanceName) + $vaultArguments + $secondaryArguments) -MaxRetries 3)
        try {
            $selection = Select-AksRecoveryPoint -RecoveryPoint $points -DataStore $config.sourceDataStore -Offset $offset -PinnedRecoveryPointId $pinned -AllowPartial:$config.recoveryPoint.allowPartial -MaxAgeHours $config.recoveryPoint.maxAgeHours -Now $Now
            Write-AksRestoreLog ("Selected {0}: {1} taken {2:u} ({3} h old, {4} eligible of {5} listed)" -f $selection.Label, $selection.RecoveryPoint.Id, $selection.RecoveryPoint.Time, $selection.AgeHours, $selection.EligibleCount, $points.Count)
        }
        catch {
            $issues.Add((New-AksRestoreIssue -Severity Error -Code 'RecoveryPointSelection' -Message $_.Exception.Message))
        }
    }

    $requestPath = $null
    $requestSha = $null
    if ($null -ne $selection -and $restoreLocation) {
        Write-AksRestoreLog -Level Section 'Building restore request'
        $templateArguments = @('dataprotection', 'backup-instance', 'initialize-restoreconfig', '--datasource-type', 'AzureKubernetesService')
        if ($config.sourceDataStore -eq 'VaultStore') {
            $templateArguments += @('--staging-resource-group-id', $config.staging.resourceGroupId, '--staging-storage-account-id', $config.staging.storageAccountId)
        }
        $criteria = ConvertTo-AksRestoreCriterion -Template (Invoke-AzCli -Arguments $templateArguments) -Configuration $config
        $criteriaPath = Join-Path $OutputDirectory 'restore-config.json'
        Write-JsonFile -Path $criteriaPath -InputObject $criteria

        $request = Invoke-AzCli -Arguments @(
            'dataprotection', 'backup-instance', 'restore', 'initialize-for-data-recovery',
            '--datasource-type', 'AzureKubernetesService',
            '--restore-location', $restoreLocation,
            '--source-datastore', $config.sourceDataStore,
            '--recovery-point-id', $selection.RecoveryPoint.Id,
            '--restore-configuration', $criteriaPath,
            '--target-resource-id', $config.targetClusterResourceId)
        foreach ($issue in (Test-AksRestoreRequest -Request $request -RecoveryPointId $selection.RecoveryPoint.Id -RestoreLocation $restoreLocation -DataStore $config.sourceDataStore -TargetClusterId $config.targetClusterResourceId)) {
            $issues.Add($issue)
        }
        $requestPath = Join-Path $OutputDirectory 'restore-request.json'
        Write-JsonFile -Path $requestPath -InputObject $request
        $requestSha = Get-FileSha256 $requestPath
    }

    $validation = [ordered]@{ performed = $false; succeeded = $null; message = 'Not run' }
    if ($SkipValidation) {
        $validation.message = 'Skipped (-SkipValidation)'
    }
    elseif (-not $requestPath -or @($issues | Where-Object { $_.Severity -eq 'Error' }).Count -gt 0) {
        $validation.message = 'Skipped because of earlier errors'
    }
    else {
        Write-AksRestoreLog -Level Section 'Validating the restore request with Azure Backup (validate-for-restore)'
        $validation.performed = $true
        try {
            Invoke-AzCli -Arguments (@('dataprotection', 'backup-instance', 'validate-for-restore', '--backup-instance-name', $config.backupInstanceName, '--restore-request-object', $requestPath) + $vaultArguments + $secondaryArguments) -MaxRetries 2 | Out-Null
            $validation.succeeded = $true
            $validation.message = 'Passed'
        }
        catch {
            $validation.succeeded = $false
            $validation.message = 'Failed'
            $issues.Add((New-AksRestoreIssue -Severity Error -Code 'ValidateForRestoreFailed' -Message $_.Exception.Message -Remediation 'Usually missing role assignments: run scripts/Initialize-AksRestorePrerequisites.ps1 as an administrator (or az dataprotection backup-instance update-msi-permissions), then rerun.'))
        }
    }

    $errorCount = @($issues | Where-Object { $_.Severity -eq 'Error' }).Count
    $sourceClusterId = [string](Get-ObjectPropertyValue $context.BackupInstance 'properties.dataSourceInfo.resourceID' '')
    $targetCluster = ConvertFrom-ArmResourceId $config.targetClusterResourceId
    $plan = [ordered]@{
        schemaVersion      = 1
        status             = if ($errorCount -eq 0) { 'Ready' } else { 'Blocked' }
        createdAtUtc       = $Now.ToUniversalTime().ToString('o')
        target             = $config.name
        configSha256       = $loaded.Sha256
        pipeline           = Get-AksRestorePipelineContext
        vault              = [ordered]@{
            id             = $context.VaultId
            name           = $config.backupVault.name
            resourceGroup  = $config.backupVault.resourceGroup
            subscriptionId = $config.backupVault.subscriptionId
            location       = [string](Get-ObjectPropertyValue $context.Vault 'location' '')
        }
        backupInstance     = [ordered]@{
            name              = $config.backupInstanceName
            id                = [string](Get-ObjectPropertyValue $context.BackupInstance 'id' '')
            protectionState   = [string](Get-ObjectPropertyValue $context.BackupInstance 'properties.currentProtectionState' '')
            sourceClusterId   = $sourceClusterId
            sourceClusterName = if ($sourceClusterId) { (ConvertFrom-ArmResourceId $sourceClusterId).Name } else { '' }
        }
        targetCluster      = [ordered]@{
            id                = $config.targetClusterResourceId
            name              = $targetCluster.Name
            location          = $restoreLocation
            kubernetesVersion = [string](Get-ObjectPropertyValue $context.TargetCluster 'kubernetesVersion' '')
            powerState        = [string](Get-ObjectPropertyValue $context.TargetCluster 'powerState.code' '')
            privateCluster    = [bool](Get-ObjectPropertyValue $context.TargetCluster 'apiServerAccessProfile.enablePrivateCluster' $false)
            entraIdEnabled    = Test-AksClusterEntraIdEnabled $context.TargetCluster
        }
        dataStore          = $config.sourceDataStore
        useSecondaryRegion = $config.useSecondaryRegion
        restoreLocation    = $restoreLocation
        targetNamespaces   = @(Get-AksRestoreTargetNamespace $config.restore)
        selection          = if ($null -eq $selection) { $null } else {
            [ordered]@{
                mode          = $selection.Mode
                label         = $selection.Label
                offset        = $selection.Offset
                eligibleCount = $selection.EligibleCount
                ageHours      = $selection.AgeHours
                recoveryPoint = [ordered]@{
                    id                  = $selection.RecoveryPoint.Id
                    time                = $selection.RecoveryPoint.Time.ToString('o')
                    type                = $selection.RecoveryPoint.Type
                    state               = $selection.RecoveryPoint.State
                    dataStoreExpiryTime = if ($null -eq $selection.RecoveryPoint.DataStoreExpiryTime) { $null } else { $selection.RecoveryPoint.DataStoreExpiryTime.ToString('o') }
                }
                candidates    = @($selection.Candidates | ForEach-Object { [ordered]@{ label = $_.Label; id = $_.Id; time = $_.Time.ToString('o'); selected = $_.Selected } })
            }
        }
        request            = if ($null -eq $requestPath) { $null } else { [ordered]@{ file = 'restore-request.json'; sha256 = $requestSha } }
        validation         = $validation
        issues             = @($issues | ForEach-Object { [ordered]@{ severity = $_.Severity; code = $_.Code; message = $_.Message; remediation = $_.Remediation } })
    }

    $planPath = Join-Path $OutputDirectory 'restore-plan.json'
    Write-JsonFile -Path $planPath -InputObject $plan
    $planObject = Get-Content -LiteralPath $planPath -Raw | ConvertFrom-Json
    $summaryPath = Join-Path $OutputDirectory 'summary.md'
    [System.IO.File]::WriteAllText($summaryPath, (Format-AksRestorePlanSummary $planObject), [System.Text.UTF8Encoding]::new($false))
    Write-AdoSummary -Path $summaryPath

    Write-AdoOutputVariable -Name 'planStatus' -Value $plan.status -IsOutput
    if ($null -ne $selection) {
        Write-AdoOutputVariable -Name 'recoveryPointId' -Value $selection.RecoveryPoint.Id -IsOutput
        Write-AdoOutputVariable -Name 'recoveryPointTime' -Value $selection.RecoveryPoint.Time.ToString('o') -IsOutput
    }
    Write-AksRestoreIssueLog $issues.ToArray()

    if ($errorCount -gt 0) {
        $codes = @($issues | Where-Object { $_.Severity -eq 'Error' } | ForEach-Object { $_.Code } | Select-Object -Unique) -join ', '
        throw [System.InvalidOperationException]::new("Restore plan for '$($config.name)' is blocked by $errorCount error(s): $codes. See $summaryPath.")
    }
    Write-AksRestoreLog "Plan ready: $($selection.Label) recovery point $($selection.RecoveryPoint.Id) -> $($targetCluster.Name) ($restoreLocation)."
    return $planObject
}

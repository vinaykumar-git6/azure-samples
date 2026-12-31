# Workflow helpers shared by the Plan, Restore, Verify and Bootstrap workflows (thin I/O compositions).

Set-StrictMode -Version Latest

function Get-AksRestoreDefaultPath {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][ValidateSet('Schema', 'RoleDefinitions')][string] $Kind)

    $repositoryRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '../../..')).ProviderPath
    switch ($Kind) {
        'Schema' { return Join-Path $repositoryRoot 'config/restore-target.schema.json' }
        'RoleDefinitions' { return Join-Path $repositoryRoot 'infra/rbac' }
    }
}

function Read-AksRestoreConfiguration {
    <#
    .SYNOPSIS
        Loads a target configuration: JSON schema validation, defaults, then cross-field validation.
        Throws with every problem listed when the configuration is invalid.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string] $Path,
        [Parameter(Mandatory)][string] $SchemaPath
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw [System.IO.FileNotFoundException]::new("Configuration file '$Path' was not found.") }
    $fullPath = (Resolve-Path -LiteralPath $Path).ProviderPath
    $text = [System.IO.File]::ReadAllText($fullPath)

    $schemaErrors = @()
    $valid = Test-Json -Json $text -SchemaFile $SchemaPath -ErrorAction SilentlyContinue -ErrorVariable schemaErrors
    if (-not $valid) {
        $details = @($schemaErrors | ForEach-Object { if ($_.ErrorDetails) { $_.ErrorDetails.Message } else { $_.Exception.Message } }) | Select-Object -Unique
        throw [System.IO.InvalidDataException]::new("Configuration '$fullPath' does not match the schema '$SchemaPath':`n - " + ($details -join "`n - "))
    }

    $configuration = Resolve-AksRestoreConfiguration ($text | ConvertFrom-Json)
    $errors = @(Test-AksRestoreConfiguration $configuration | Where-Object { $_.Severity -eq 'Error' })
    if ($errors.Count -gt 0) {
        throw [System.IO.InvalidDataException]::new("Configuration '$fullPath' is invalid:`n - " + (($errors | ForEach-Object { "[$($_.Code)] $($_.Message)" }) -join "`n - "))
    }

    [pscustomobject]@{
        Path          = $fullPath
        Sha256        = Get-FileSha256 $fullPath
        Configuration = $configuration
    }
}

function Get-AksRestoreVaultArgument {
    [CmdletBinding()]
    [OutputType([object[]])]
    param([Parameter(Mandatory)][pscustomobject] $Configuration)

    return @('--resource-group', $Configuration.backupVault.resourceGroup, '--vault-name', $Configuration.backupVault.name, '--subscription', $Configuration.backupVault.subscriptionId)
}

function Get-AksRestoreSecondaryRegionArgument {
    [CmdletBinding()]
    [OutputType([object[]])]
    param([Parameter(Mandatory)][pscustomobject] $Configuration)

    if ($Configuration.useSecondaryRegion) { return @('--use-secondary-region', 'true') }
}

function Get-AksManagedCluster {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $ClusterId,
        [switch] $AllowNotFound
    )

    $cluster = ConvertFrom-ArmResourceId $ClusterId
    Invoke-AzCli -Arguments @('aks', 'show', '--resource-group', $cluster.ResourceGroup, '--name', $cluster.Name, '--subscription', $cluster.SubscriptionId) -AllowNotFound:$AllowNotFound -MaxRetries 3
}

function Get-AksBackupExtension {
    <#
    .SYNOPSIS
        Reads the backup extension through ARM (az rest) rather than the k8s-extension CLI extension,
        whose Python dependencies are a frequent source of import failures.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string] $ClusterId)

    $url = '{0}/providers/Microsoft.KubernetesConfiguration/extensions/{1}?api-version=2024-11-01' -f $ClusterId.TrimEnd('/'), $script:AksRestore.BackupExtensionName
    Invoke-AzCli -Arguments @('rest', '--method', 'get', '--url', $url) -AllowNotFound -MaxRetries 3
}

function Get-AksRestoreAzureContext {
    <#
    .SYNOPSIS
        Reads the vault, backup instance, target cluster, backup extension and trusted access bindings (read-only).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject] $Configuration)

    $c = $Configuration
    $vaultArguments = @(Get-AksRestoreVaultArgument $c)
    $target = ConvertFrom-ArmResourceId $c.targetClusterResourceId

    $vault = Invoke-AzCli -Arguments (@('dataprotection', 'backup-vault', 'show') + $vaultArguments) -MaxRetries 3
    $instance = Invoke-AzCli -Arguments (@('dataprotection', 'backup-instance', 'show', '--name', $c.backupInstanceName) + $vaultArguments) -AllowNotFound -MaxRetries 3
    $cluster = Get-AksManagedCluster -ClusterId $c.targetClusterResourceId -AllowNotFound

    $extension = $null
    $bindings = @()
    if ($null -ne $cluster) {
        $extension = Get-AksBackupExtension -ClusterId $c.targetClusterResourceId
        $bindings = @(Invoke-AzCli -Arguments @('aks', 'trustedaccess', 'rolebinding', 'list', '--resource-group', $target.ResourceGroup, '--cluster-name', $target.Name, '--subscription', $target.SubscriptionId) -MaxRetries 3)
    }

    [pscustomobject]@{
        Vault                 = $vault
        VaultId               = [string](Get-ObjectPropertyValue $vault 'id' '')
        BackupInstance        = $instance
        TargetCluster         = $cluster
        BackupExtension       = $extension
        TrustedAccessBindings = $bindings
    }
}

function Get-AksRestorePipelineContext {
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param()

    [ordered]@{
        runId         = $env:BUILD_BUILDID
        runName       = $env:BUILD_BUILDNUMBER
        reason        = $env:BUILD_REASON
        definition    = $env:BUILD_DEFINITIONNAME
        sourceBranch  = $env:BUILD_SOURCEBRANCH
        sourceVersion = $env:BUILD_SOURCEVERSION
    }
}

function Write-AksRestoreIssueLog {
    [CmdletBinding()]
    param([Parameter(Position = 0)][AllowNull()][AllowEmptyCollection()][object[]] $Issue)

    foreach ($item in @(ConvertTo-ObjectArray $Issue)) {
        $text = "[$($item.Code)] $($item.Message)"
        if ($item.Remediation) { $text += " Remediation: $($item.Remediation)" }
        Write-AksRestoreLog -Level $(if ($item.Severity -eq 'Error') { 'Error' } else { 'Warning' }) $text
    }
}

function Test-AksClusterEntraIdEnabled {
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Position = 0)][AllowNull()][object] $Cluster)

    return $null -ne (Get-ObjectPropertyValue $Cluster 'aadProfile')
}

function Remove-AksRestoredNamespace {
    <#
    .SYNOPSIS
        Deletes namespaces restored by a previous run of the same target so this run restores a fresh copy.
        Every namespace is checked for the aks-restore/target ownership label BEFORE anything is deleted;
        protected/system namespaces are always refused.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string[]] $Namespace,
        [Parameter(Mandatory)][string] $TargetName,
        [ValidateRange(60, 3600)][int] $TimeoutSeconds = 900
    )

    $protected = @(Get-ProtectedNamespace $Namespace)
    if ($protected.Count -gt 0) { throw [System.InvalidOperationException]::new("Refusing to delete protected namespaces: $($protected -join ', ').") }

    $present = [System.Collections.Generic.List[string]]::new()
    foreach ($name in $Namespace) {
        $object = Invoke-Kubectl -Arguments @('get', 'namespace', $name) -AsJson -AllowNotFound
        if ($null -eq $object) { continue }
        if (-not (Test-NamespaceOwnership $object -TargetName $TargetName)) {
            throw [System.InvalidOperationException]::new("Namespace '$name' exists on the target cluster but is not labelled $($script:AksRestore.TargetLabelKey)=$TargetName, so this pipeline did not create it. Nothing was deleted. Review it, then delete it or label it: kubectl label namespace $name $($script:AksRestore.TargetLabelKey)=$TargetName")
        }
        $present.Add($name)
    }

    foreach ($name in $Namespace) {
        if (-not $present.Contains($name)) {
            [pscustomobject]@{ Namespace = $name; Action = 'Absent' }
        }
        elseif ($PSCmdlet.ShouldProcess($name, 'Delete namespace restored by a previous aks-restore run')) {
            Write-AksRestoreLog "Deleting namespace '$name' (owned by target '$TargetName')"
            Invoke-Kubectl -Arguments @('delete', 'namespace', $name, '--wait=true', "--timeout=$($TimeoutSeconds)s") -RequestTimeout '' | Out-Null
            [pscustomobject]@{ Namespace = $name; Action = 'Deleted' }
        }
        else {
            [pscustomobject]@{ Namespace = $name; Action = 'WouldDelete' }
        }
    }
}

function Set-AksRestoreNamespaceLabel {
    <#
    .SYNOPSIS
        Marks restored namespaces as owned by this target (enables safe cleanup on the next run) and records provenance.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string[]] $Namespace,
        [Parameter(Mandatory)][string] $TargetName,
        [Parameter(Mandatory)][string] $RecoveryPointId,
        [Parameter(Mandatory)][string] $RestoredAt,
        [AllowEmptyString()][string] $RunName = ''
    )

    foreach ($name in $Namespace) {
        $object = Invoke-Kubectl -Arguments @('get', 'namespace', $name) -AsJson -AllowNotFound
        if ($null -eq $object) {
            Write-AksRestoreLog -Level Warning "Namespace '$name' does not exist after the restore; it was not labelled."
            [pscustomobject]@{ Namespace = $name; Action = 'Missing' }
            continue
        }
        if ($PSCmdlet.ShouldProcess($name, "Label namespace $($script:AksRestore.TargetLabelKey)=$TargetName")) {
            Invoke-Kubectl -Arguments @('label', 'namespace', $name, "$($script:AksRestore.TargetLabelKey)=$TargetName", '--overwrite') | Out-Null
            Invoke-Kubectl -Arguments @('annotate', 'namespace', $name, "aks-restore/recovery-point-id=$RecoveryPointId", "aks-restore/restored-at=$RestoredAt", "aks-restore/run=$RunName", '--overwrite') | Out-Null
            [pscustomobject]@{ Namespace = $name; Action = 'Labelled' }
        }
    }
}

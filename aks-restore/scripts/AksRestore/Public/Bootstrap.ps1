Set-StrictMode -Version Latest

function Initialize-AksRestorePrerequisite {
    <#
    .SYNOPSIS
        One-time, idempotent setup run by an administrator: trusted access, the role assignments Azure Backup
        needs for the restore, and (optionally) least-privilege custom roles + assignments for the pipeline identity.
    .DESCRIPTION
        Re-running makes no changes once everything exists. Use -WhatIf for a dry run that lists every change.
        Requires Owner (or User Access Administrator + Contributor) on the vault, target cluster, snapshot/staging
        resource group and storage account scopes. The backup extension must already be installed on the target cluster.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string] $ConfigPath,
        [ValidatePattern('^$|^[0-9a-fA-F-]{36}$')][string] $PipelinePrincipalId = '',
        # OperationalStore only: overrides discovery from the source cluster's backup extension (e.g. source cluster deleted).
        [AllowEmptyString()][string] $BackupStorageAccountId = '',
        [string] $SchemaPath = (Get-AksRestoreDefaultPath -Kind Schema),
        [string] $RoleDefinitionDirectory = (Get-AksRestoreDefaultPath -Kind RoleDefinitions),
        [switch] $SkipCustomRoleDefinition
    )

    $config = (Read-AksRestoreConfiguration -Path $ConfigPath -SchemaPath $SchemaPath).Configuration
    Write-AksRestoreLog -Level Section "Reading current state for target '$($config.name)'"
    $context = Get-AksRestoreAzureContext -Configuration $config
    $target = ConvertFrom-ArmResourceId $config.targetClusterResourceId
    if ($null -eq $context.BackupInstance) { throw [System.InvalidOperationException]::new("Backup instance '$($config.backupInstanceName)' was not found in vault '$($config.backupVault.name)'.") }
    if ($null -eq $context.TargetCluster) { throw [System.InvalidOperationException]::new("Target cluster '$($target.Name)' was not found.") }
    $extension = Get-AksBackupExtensionStatus $context.BackupExtension
    if (-not $extension.Installed -or -not $extension.PrincipalId) {
        throw [System.InvalidOperationException]::new("Install the backup extension on '$($target.Name)' first (see README 'One-time setup'); its identity needs role assignments.")
    }
    $vaultPrincipalId = [string](Get-ObjectPropertyValue $context.Vault 'identity.principalId' '')
    if (-not $vaultPrincipalId) { throw [System.InvalidOperationException]::new("Backup vault '$($config.backupVault.name)' has no system-assigned managed identity.") }
    $clusterPrincipalId = Get-AksClusterIdentityPrincipalId $context.TargetCluster
    if (-not $clusterPrincipalId) { throw [System.InvalidOperationException]::new("Could not resolve the managed identity of cluster '$($target.Name)'.") }

    $results = [System.Collections.Generic.List[object]]::new()

    if (Test-TrustedAccessBinding -Binding $context.TrustedAccessBindings -VaultId $context.VaultId) {
        $results.Add([pscustomobject]@{ Item = 'Trusted access (vault -> target cluster)'; Scope = $config.targetClusterResourceId; Action = 'Exists' })
    }
    else {
        $bindingName = Get-TrustedAccessBindingName $context.VaultId
        if ($PSCmdlet.ShouldProcess($target.Name, "Create trusted access role binding '$bindingName' for vault '$($config.backupVault.name)'")) {
            Invoke-AzCli -Arguments @('aks', 'trustedaccess', 'rolebinding', 'create', '--resource-group', $target.ResourceGroup, '--cluster-name', $target.Name, '--subscription', $target.SubscriptionId, '--name', $bindingName, '--source-resource-id', $context.VaultId, '--roles', $script:AksRestore.TrustedAccessRole) -Output none | Out-Null
            $results.Add([pscustomobject]@{ Item = "Trusted access binding $bindingName"; Scope = $config.targetClusterResourceId; Action = 'Created' })
        }
        else {
            $results.Add([pscustomobject]@{ Item = "Trusted access binding $bindingName"; Scope = $config.targetClusterResourceId; Action = 'WouldCreate' })
        }
    }

    $planArguments = @{
        DataStore            = $config.sourceDataStore
        VaultPrincipalId     = $vaultPrincipalId
        ClusterPrincipalId   = $clusterPrincipalId
        ExtensionPrincipalId = $extension.PrincipalId
        TargetClusterId      = $config.targetClusterResourceId
    }
    if ($config.sourceDataStore -eq 'OperationalStore') {
        $operational = @(Get-ObjectPropertyValue $context.BackupInstance 'properties.policyInfo.policyParameters.dataStoreParametersList') |
            Where-Object { [string](Get-ObjectPropertyValue $_ 'dataStoreType' '') -eq 'OperationalStore' } | Select-Object -First 1
        $planArguments.SnapshotResourceGroupId = [string](Get-ObjectPropertyValue $operational 'resourceGroupId' '')
        if ($BackupStorageAccountId) {
            $planArguments.BackupStorageAccountId = $BackupStorageAccountId
        }
        else {
            $sourceClusterId = [string](Get-ObjectPropertyValue $context.BackupInstance 'properties.dataSourceInfo.resourceID' '')
            $planArguments.BackupStorageAccountId = [string](Get-AksBackupExtensionStatus (Get-AksBackupExtension -ClusterId $sourceClusterId)).StorageAccountId
        }
        if (-not $planArguments.SnapshotResourceGroupId -or -not $planArguments.BackupStorageAccountId) {
            throw [System.InvalidOperationException]::new('Could not determine the snapshot resource group or the backup storage account of the source cluster. Pass -BackupStorageAccountId explicitly.')
        }
    }
    else {
        $planArguments.StagingResourceGroupId = $config.staging.resourceGroupId
        $planArguments.StagingStorageAccountId = $config.staging.storageAccountId
    }
    $assignments = [System.Collections.Generic.List[object]]::new()
    foreach ($item in (Get-AksRestoreRoleAssignmentPlan @planArguments)) { $assignments.Add($item) }

    if ($PipelinePrincipalId) {
        $kubernetesAuthorization = if (-not (Test-AksClusterEntraIdEnabled $context.TargetCluster)) { 'None' }
        elseif ([bool](Get-ObjectPropertyValue $context.TargetCluster 'aadProfile.enableAzureRbac' $false)) { 'AzureRBAC' }
        else { 'KubernetesRBAC' }

        if (-not $SkipCustomRoleDefinition) {
            $subscriptions = @($config.backupVault.subscriptionId, $target.SubscriptionId)
            foreach ($file in 'aks-restore-operator.role.json', 'aks-restore-kubernetes-operator.role.json') {
                $desired = ConvertTo-AksRestoreRoleDefinition -Template (Get-Content -LiteralPath (Join-Path $RoleDefinitionDirectory $file) -Raw | ConvertFrom-Json) -SubscriptionId $subscriptions
                $existing = @(Invoke-AzCli -Arguments @('role', 'definition', 'list', '--name', $desired.Name, '--custom-role-only', 'true', '--scope', $desired.AssignableScopes[0]) -MaxRetries 3)
                $action = if ($existing.Count -gt 0 -and (Test-RoleDefinitionCurrent -Existing $existing[0] -Desired $desired)) { 'Exists' } elseif ($existing.Count -gt 0) { 'Update' } else { 'Create' }
                if ($action -ne 'Exists') {
                    if ($PSCmdlet.ShouldProcess($desired.AssignableScopes -join ', ', "$action custom role '$($desired.Name)'")) {
                        $definitionPath = Join-Path ([System.IO.Path]::GetTempPath()) "aks-restore-role-$PID-$file"
                        try {
                            Write-JsonFile -Path $definitionPath -InputObject $desired
                            Invoke-AzCli -Arguments @('role', 'definition', $action.ToLowerInvariant(), '--role-definition', $definitionPath) -MaxRetries 3 | Out-Null
                        }
                        finally { Remove-Item -LiteralPath $definitionPath -Force -ErrorAction SilentlyContinue }
                        $action = if ($action -eq 'Create') { 'Created' } else { 'Updated' }
                    }
                    else { $action = "Would$action" }
                }
                $results.Add([pscustomobject]@{ Item = "Custom role '$($desired.Name)'"; Scope = $desired.AssignableScopes -join ', '; Action = $action })
            }
        }

        foreach ($item in (Get-AksRestorePipelineRoleAssignmentPlan -PipelinePrincipalId $PipelinePrincipalId -VaultId $context.VaultId -TargetClusterId $config.targetClusterResourceId -UseSecondaryRegion $config.useSecondaryRegion -KubernetesEnabled $config.kubernetes.enabled -KubernetesAuthorization $kubernetesAuthorization)) {
            $assignments.Add($item)
        }
        if ($config.kubernetes.enabled -and $kubernetesAuthorization -eq 'KubernetesRBAC') {
            Write-AksRestoreLog -Level Warning "Cluster '$($target.Name)' uses Kubernetes RBAC: apply infra/k8s/aks-restore-pipeline-rbac.yaml (bind an Entra group that contains the pipeline identity)."
        }
    }

    Write-AksRestoreLog -Level Section 'Role assignments'
    foreach ($item in $assignments) {
        $existing = @()
        try {
            $existing = @(Invoke-AzCli -Arguments @('role', 'assignment', 'list', '--scope', $item.Scope, '--role', $item.Role, '--include-inherited') -MaxRetries 3)
        }
        catch {
            # A custom role that is only planned (-WhatIf) cannot be listed yet.
            if ($WhatIfPreference -and $_.Exception.Message -match "doesn't exist|does not exist") { $existing = @() } else { throw }
        }
        $label = "$($item.Principal): $($item.Role)"
        if (Test-RoleAssignmentPresent -Assignment $existing -PrincipalId $item.PrincipalId -Role $item.Role -Scope $item.Scope) {
            $results.Add([pscustomobject]@{ Item = $label; Scope = $item.Scope; Action = 'Exists' })
        }
        elseif ($PSCmdlet.ShouldProcess($item.Scope, "Assign '$($item.Role)' to $($item.Principal) ($($item.PrincipalId)) - $($item.Reason)")) {
            # New identities and custom roles take time to replicate; retry those errors.
            Invoke-AzCli -Arguments @('role', 'assignment', 'create', '--assignee-object-id', $item.PrincipalId, '--assignee-principal-type', 'ServicePrincipal', '--role', $item.Role, '--scope', $item.Scope) -MaxRetries 6 -RetryDelaySeconds 15 -RetryOnPattern @('PrincipalNotFound', 'RoleDefinitionDoesNotExist', 'does not exist in the directory', "doesn't exist") | Out-Null
            $results.Add([pscustomobject]@{ Item = $label; Scope = $item.Scope; Action = 'Created' })
        }
        else {
            $results.Add([pscustomobject]@{ Item = $label; Scope = $item.Scope; Action = 'WouldCreate' })
        }
    }

    $changes = @($results | Where-Object { $_.Action -ne 'Exists' }).Count
    Write-AksRestoreLog "Prerequisites for '$($config.name)': $($results.Count) item(s) checked, $changes change(s)$(if ($WhatIfPreference) { ' planned (WhatIf)' })."
    return $results.ToArray()
}

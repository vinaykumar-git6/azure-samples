# Shared helpers for the Pester suites. Dot-source from BeforeAll / BeforeDiscovery.

Set-StrictMode -Version Latest

$script:RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).ProviderPath
$script:FixtureRoot = Join-Path $PSScriptRoot 'fixtures'

function Import-AksRestoreTestModule {
    Import-Module (Join-Path $script:RepositoryRoot 'scripts/AksRestore/AksRestore.psd1') -Force
}

function Get-Fixture {
    param([Parameter(Mandatory)][string] $Name)

    # JSON arrays are emitted element by element (like Invoke-AzCli); wrap list fixtures in @().
    Get-Content -LiteralPath (Join-Path $script:FixtureRoot $Name) -Raw | ConvertFrom-Json
}

function Get-TestTargetClusterId {
    return '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-aks-dr/providers/Microsoft.ContainerService/managedClusters/aks-dr'
}

function Get-TestVaultId {
    return '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-backup-prod/providers/Microsoft.DataProtection/backupVaults/bv-aks-prod'
}

function New-TestConfigurationObject {
    <#
    .SYNOPSIS
        A raw (pre-defaults) target configuration matching the fixtures. -Set applies 'a.b.c' = value overrides.
    #>
    param(
        [ValidateSet('OperationalStore', 'VaultStore')][string] $DataStore = 'VaultStore',
        [hashtable] $Set = @{}
    )

    $config = [ordered]@{
        name                    = 'dr-uaenorth'
        backupVault             = [ordered]@{ subscriptionId = '00000000-0000-0000-0000-000000000001'; resourceGroup = 'rg-backup-prod'; name = 'bv-aks-prod' }
        backupInstanceName      = 'aks-prod-aks-prod-0b5e2c1a-0000-0000-0000-000000000000'
        targetClusterResourceId = Get-TestTargetClusterId
        sourceDataStore         = $DataStore
        recoveryPoint           = [ordered]@{ offset = 1; maxAgeHours = $null; allowPartial = $false }
        restore                 = [ordered]@{ includedNamespaces = @('orders', 'payments') }
        kubernetes              = [ordered]@{ enabled = $true; cleanupBeforeRestore = $false; verification = [ordered]@{ enabled = $true; timeoutMinutes = 5; requirePvcBound = $true } }
        restoreJob              = [ordered]@{ timeoutMinutes = 5; pollIntervalSeconds = 10; failOnWarnings = $false }
    }
    if ($DataStore -eq 'VaultStore') {
        $config.staging = [ordered]@{
            resourceGroupId  = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-aks-restore-staging'
            storageAccountId = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-aks-restore-staging/providers/Microsoft.Storage/storageAccounts/staksrestore'
        }
    }
    $object = $config | ConvertTo-Json -Depth 10 | ConvertFrom-Json
    foreach ($key in $Set.Keys) {
        $segments = $key.Split('.')
        $parent = $object
        for ($i = 0; $i -lt $segments.Count - 1; $i++) {
            if ($null -eq $parent.PSObject.Properties[$segments[$i]] -or $null -eq $parent.($segments[$i])) {
                $parent | Add-Member -NotePropertyName $segments[$i] -NotePropertyValue ([pscustomobject]@{}) -Force
            }
            $parent = $parent.($segments[$i])
        }
        $parent | Add-Member -NotePropertyName $segments[-1] -NotePropertyValue $Set[$key] -Force
    }
    return $object
}

function New-TestConfiguration {
    param(
        [ValidateSet('OperationalStore', 'VaultStore')][string] $DataStore = 'VaultStore',
        [hashtable] $Set = @{}
    )
    return Resolve-AksRestoreConfiguration (New-TestConfigurationObject -DataStore $DataStore -Set $Set)
}

function Write-TestConfigurationFile {
    param(
        [Parameter(Mandatory)][string] $Path,
        [ValidateSet('OperationalStore', 'VaultStore')][string] $DataStore = 'VaultStore',
        [hashtable] $Set = @{}
    )
    $object = New-TestConfigurationObject -DataStore $DataStore -Set $Set
    [System.IO.File]::WriteAllText($Path, ($object | ConvertTo-Json -Depth 10), [System.Text.UTF8Encoding]::new($false))
    return $Path
}

function Get-TestTargetCluster {
    param([string] $PowerState = 'Running', [switch] $Private)

    $cluster = Get-Fixture 'aks-cluster.json'
    $cluster.id = Get-TestTargetClusterId
    $cluster.name = 'aks-dr'
    $cluster.resourceGroup = 'rg-aks-dr'
    $cluster.powerState.code = $PowerState
    if ($Private) { $cluster.apiServerAccessProfile = [pscustomobject]@{ enablePrivateCluster = $true } }
    return $cluster
}

function Get-TestTrustedAccessBindingWithoutVault {
    # The real list contains several vaults with mixed resourcegroups/resourceGroups casing; drop the test vault's binding.
    $bindings = @(Get-Fixture 'trusted-access-bindings.json')
    $bindings | Where-Object { $_.sourceResourceId -notmatch 'bv-aks-prod$' }
}

function New-TestJob {
    param(
        [Parameter(Mandatory)][string] $Status,
        [string] $Category = 'Restore',
        [string] $InstanceName = 'aks-prod-aks-prod-0b5e2c1a-0000-0000-0000-000000000000',
        [string] $Name = '4f8c2d1e-7a6b-4c3d-9e8f-0a1b2c3d4e5f',
        [string] $StartTime = '2026-12-17T22:05:00Z',
        [object[]] $ErrorDetail = @(),
        [object[]] $Warning = @(),
        [object[]] $SubTask = @()
    )

    $properties = [ordered]@{
        operationCategory = $Category
        operation         = $Category
        status            = $Status
        startTime         = $StartTime
        backupInstanceId  = (Get-TestVaultId) + "/backupInstances/$InstanceName"
    }
    if ($ErrorDetail.Count -gt 0) { $properties.errorDetails = $ErrorDetail }
    if ($Warning.Count -gt 0 -or $SubTask.Count -gt 0) {
        $properties.extendedInfo = [ordered]@{}
        if ($Warning.Count -gt 0) { $properties.extendedInfo.warningDetails = $Warning }
        if ($SubTask.Count -gt 0) { $properties.extendedInfo.subTasks = $SubTask }
    }
    return [ordered]@{ id = (Get-TestVaultId) + "/backupJobs/$Name"; name = $Name; properties = $properties } | ConvertTo-Json -Depth 10 | ConvertFrom-Json
}

function Get-AzArgumentValue {
    param([string[]] $Arguments, [string] $Name)

    for ($i = 0; $i -lt $Arguments.Count - 1; $i++) {
        if ($Arguments[$i] -eq $Name) { return $Arguments[$i + 1] }
    }
    return $null
}

function New-FakeAzureState {
    <#
    .SYNOPSIS
        Mutable state behind the fake Azure CLI used by workflow tests.
    #>
    param([string] $PowerState = 'Running')

    [pscustomobject]@{
        Vault             = [pscustomobject]@{ id = Get-TestVaultId; location = 'swedencentral'; identity = [pscustomobject]@{ principalId = '00000000-0000-0000-0000-0000000000aa' } }
        BackupInstance    = Get-Fixture 'backup-instance.json'
        TargetCluster     = Get-TestTargetCluster -PowerState $PowerState
        Extension         = Get-Fixture 'backup-extension.json'
        Bindings          = @(Get-Fixture 'trusted-access-bindings.json')
        RecoveryPoints    = @(Get-Fixture 'recovery-points.json')
        Jobs              = @(Get-Fixture 'jobs-backup-only.json')
        ValidationError   = $null
        JobStatuses       = [System.Collections.Generic.Queue[string]]::new([string[]]@('InProgress', 'Completed'))
        JobErrors         = @()
        JobWarnings       = @()
        RoleAssignments   = @()
        RoleDefinitions   = @()
        Calls             = [System.Collections.Generic.List[string]]::new()
    }
}

function Invoke-FakeAzCli {
    <#
    .SYNOPSIS
        Behaves like the subset of the Azure CLI aks-restore uses, driven by New-FakeAzureState.
    #>
    param(
        [Parameter(Mandatory)][pscustomobject] $State,
        [Parameter(Mandatory)][string[]] $Arguments
    )

    $command = ($Arguments | Select-Object -First 4) -join ' '
    $State.Calls.Add(($Arguments -join ' '))
    switch -Regex ($command) {
        '^dataprotection backup-vault show' { return $State.Vault }
        '^dataprotection backup-instance show' { return $State.BackupInstance }
        '^aks show' { return $State.TargetCluster }
        '^aks get-credentials' { return }
        '^rest --method get' { return $State.Extension }
        '^aks trustedaccess rolebinding list' { return $State.Bindings }
        '^aks trustedaccess rolebinding create' { return }
        '^dataprotection recovery-point list' { return $State.RecoveryPoints }
        '^dataprotection backup-instance initialize-restoreconfig' {
            $name = if ($Arguments -contains '--staging-resource-group-id') { 'restore-config-template-vault.json' } else { 'restore-config-template-operational.json' }
            return Get-Fixture $name
        }
        '^dataprotection backup-instance restore initialize-for-data-recovery' {
            $criteria = Get-Content -LiteralPath (Get-AzArgumentValue $Arguments '--restore-configuration') -Raw | ConvertFrom-Json
            $target = Get-AzArgumentValue $Arguments '--target-resource-id'
            $location = Get-AzArgumentValue $Arguments '--restore-location'
            $info = [ordered]@{ datasource_type = 'Microsoft.ContainerService/managedClusters'; object_type = 'Datasource'; resource_id = $target; resource_location = $location; resource_name = ($target -split '/')[-1]; resource_type = 'Microsoft.ContainerService/managedclusters'; resource_uri = $target }
            return [ordered]@{
                object_type            = 'AzureBackupRecoveryPointBasedRestoreRequest'
                recovery_point_id      = Get-AzArgumentValue $Arguments '--recovery-point-id'
                restore_target_info    = [ordered]@{ datasource_info = $info; datasource_set_info = $info; object_type = 'ItemLevelRestoreTargetInfo'; recovery_option = 'FailIfExists'; restore_criteria = @($criteria); restore_location = $location }
                source_data_store_type = Get-AzArgumentValue $Arguments '--source-datastore'
            } | ConvertTo-Json -Depth 20 | ConvertFrom-Json
        }
        '^dataprotection backup-instance validate-for-restore' {
            if ($State.ValidationError) { throw [System.InvalidOperationException]::new($State.ValidationError) }
            return
        }
        '^dataprotection job list' { return $State.Jobs }
        '^dataprotection backup-instance restore trigger' { return [pscustomobject]@{ jobId = '4f8c2d1e-7a6b-4c3d-9e8f-0a1b2c3d4e5f'; objectType = 'OperationJobExtendedInfo' } }
        '^dataprotection job show' {
            $status = if ($State.JobStatuses.Count -gt 1) { $State.JobStatuses.Dequeue() } else { $State.JobStatuses.Peek() }
            return New-TestJob -Status $status -ErrorDetail $State.JobErrors -Warning $State.JobWarnings
        }
        '^role assignment list' {
            $scope = Get-AzArgumentValue $Arguments '--scope'
            $role = Get-AzArgumentValue $Arguments '--role'
            return @($State.RoleAssignments | Where-Object { $_.roleDefinitionName -eq $role -and $scope.StartsWith($_.scope, [System.StringComparison]::OrdinalIgnoreCase) })
        }
        '^role assignment create' { return }
        '^role definition list' { return @($State.RoleDefinitions | Where-Object { $_.roleName -eq (Get-AzArgumentValue $Arguments '--name') }) }
        '^role definition (create|update)' { return }
        default { throw "Unexpected az call in test: az $($Arguments -join ' ')" }
    }
}

function New-FakeNamespaceObject {
    param([Parameter(Mandatory)][string] $Name, [string] $OwnedBy = '')

    $namespace = Get-Fixture 'kubectl-namespace-owned.json'
    $namespace.metadata.name = $Name
    if ($OwnedBy) { $namespace.metadata.labels.'aks-restore/target' = $OwnedBy }
    else { $namespace.metadata.labels.PSObject.Properties.Remove('aks-restore/target') }
    return $namespace
}

function New-FakeKubernetesState {
    param([hashtable] $Namespace = @{})

    $state = [pscustomobject]@{
        Namespaces   = [ordered]@{}
        PendingCalls = 0
    }
    foreach ($name in $Namespace.Keys) { $state.Namespaces[$name] = New-FakeNamespaceObject -Name $name -OwnedBy $Namespace[$name] }
    return $state
}

function Invoke-FakeKubectl {
    <#
    .SYNOPSIS
        Behaves like the kubectl calls aks-restore makes. Workload lists are "pending" for the first PendingCalls calls.
    #>
    param(
        [Parameter(Mandatory)][pscustomobject] $Kube,
        [Parameter(Mandatory)][string[]] $Arguments,
        [Parameter(Mandatory)][System.Collections.Generic.List[string]] $Log
    )

    $Log.Add('kubectl ' + ($Arguments -join ' '))
    switch ($Arguments[0]) {
        'get' {
            if ($Arguments[1] -eq 'namespace') {
                if ($Kube.Namespaces.Contains($Arguments[2])) { return $Kube.Namespaces[$Arguments[2]] }
                return
            }
            $list = Get-Fixture 'kubectl-workloads-healthy.json'
            if ($Kube.PendingCalls -gt 0) {
                $Kube.PendingCalls--
                $list.items[0].status.availableReplicas = 1
            }
            return $list
        }
        'label' { return '' }
        'annotate' { return '' }
        'delete' { $Kube.Namespaces.Remove($Arguments[2]); return '' }
        default { throw "Unexpected kubectl call in test: kubectl $($Arguments -join ' ')" }
    }
}

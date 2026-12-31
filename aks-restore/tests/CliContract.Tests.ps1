# Contract tests against the real Azure CLI dataprotection extension. Fully offline: these commands only build
# JSON and need no login. CI installs the pinned extension first (scripts/tooling/Install-AzCliExtension.ps1),
# so a version bump that changes the request shape fails here before it reaches a restore.

BeforeDiscovery {
    $skipCliContract = $true
    if (Get-Command -Name az -ErrorAction SilentlyContinue) {
        $extensions = (az extension list --output json 2>$null | Out-String) | ConvertFrom-Json -ErrorAction SilentlyContinue
        $skipCliContract = -not @($extensions | Where-Object { $_.name -eq 'dataprotection' }).Count
    }
}

Describe 'Azure CLI dataprotection contract (offline)' -Tag 'CliContract' -Skip:$skipCliContract {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
        Import-AksRestoreTestModule
        $script:pinnedVersion = (Import-PowerShellDataFile (Join-Path $PSScriptRoot '../scripts/tooling/pins.psd1')).AzCliExtensions[0].Version
        $script:installedVersion = (Invoke-AzCli -Arguments @('extension', 'show', '--name', 'dataprotection')).version
        Write-Host "dataprotection extension: installed $installedVersion, pinned $pinnedVersion"
    }

    It 'initialize-restoreconfig emits exactly the fields the criteria mapping sets' {
        $template = Invoke-AzCli -Arguments @('dataprotection', 'backup-instance', 'initialize-restoreconfig', '--datasource-type', 'AzureKubernetesService')
        $criteria = ConvertTo-AksRestoreCriterion -Template $template -Configuration (New-TestConfiguration)
        @($criteria.PSObject.Properties.Name | Sort-Object) | Should -Be @($template.PSObject.Properties.Name | Sort-Object)
        $template.object_type | Should -Be 'KubernetesClusterRestoreCriteria'
    }

    It 'switches to vault-tier criteria when staging resources are passed' {
        $config = New-TestConfiguration -DataStore VaultStore
        $template = Invoke-AzCli -Arguments @('dataprotection', 'backup-instance', 'initialize-restoreconfig', '--datasource-type', 'AzureKubernetesService', '--staging-resource-group-id', $config.staging.resourceGroupId, '--staging-storage-account-id', $config.staging.storageAccountId)
        $template.object_type | Should -Be 'KubernetesClusterVaultTierRestoreCriteria'
        $template.staging_storage_account_id | Should -Be $config.staging.storageAccountId
    }

    It 'initialize-for-data-recovery turns the mapped criteria into a request that passes the consistency checks' -TestCases @(
        @{ DataStore = 'VaultStore' }
        @{ DataStore = 'OperationalStore' }
    ) {
        $config = New-TestConfiguration -DataStore $DataStore -Set @{ 'restore.namespaceMappings' = [pscustomobject]@{ orders = 'orders-dr' } }
        $template = Invoke-AzCli -Arguments @('dataprotection', 'backup-instance', 'initialize-restoreconfig', '--datasource-type', 'AzureKubernetesService')
        $criteriaPath = Join-Path $TestDrive "criteria-$DataStore.json"
        Write-JsonFile -Path $criteriaPath -InputObject (ConvertTo-AksRestoreCriterion -Template $template -Configuration $config)

        $request = Invoke-AzCli -Arguments @(
            'dataprotection', 'backup-instance', 'restore', 'initialize-for-data-recovery', '--datasource-type', 'AzureKubernetesService',
            '--restore-location', 'uaenorth', '--source-datastore', $DataStore, '--recovery-point-id', 'f5954571c5c64dbdbcef0c1ae006a99e',
            '--restore-configuration', $criteriaPath, '--target-resource-id', $config.targetClusterResourceId)

        @(Test-AksRestoreRequest -Request $request -RecoveryPointId 'f5954571c5c64dbdbcef0c1ae006a99e' -RestoreLocation 'uaenorth' -DataStore $DataStore -TargetClusterId $config.targetClusterResourceId) | Should -BeNullOrEmpty
        $request.restore_target_info.restore_criteria[0].namespace_mappings.orders | Should -Be 'orders-dr'
        $request.restore_target_info.restore_criteria[0].included_namespaces | Should -Be @('orders', 'payments')
    }
}

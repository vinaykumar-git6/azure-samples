BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-AksRestoreTestModule
}

Describe 'StrictMode-safe property access' {
    It 'reads nested values from objects and dictionaries' {
        $value = [pscustomobject]@{ a = @{ b = [pscustomobject]@{ c = 42 } } }
        Get-ObjectPropertyValue $value 'a.b.c' | Should -Be 42
    }

    It 'returns the default for missing paths instead of throwing' {
        Get-ObjectPropertyValue ([pscustomobject]@{ a = 1 }) 'a.b.c' 'fallback' | Should -Be 'fallback'
        Get-ObjectPropertyValue $null 'a' 7 | Should -Be 7
    }

    It 'emits nothing for missing values so @(...) is empty, not @($null) (regression)' {
        @(Get-ObjectPropertyValue ([pscustomobject]@{}) 'items').Count | Should -Be 0
        @(Get-ObjectPropertyValue ([pscustomobject]@{ items = @() }) 'items').Count | Should -Be 0
    }

    It 'keeps $false and 0 instead of replacing them with the default' {
        Get-ObjectPropertyValue ([pscustomobject]@{ v = $false }) 'v' $true | Should -BeFalse
        Get-ObjectPropertyValue ([pscustomobject]@{ v = 0 }) 'v' 5 | Should -Be 0
    }

    It 'reads keys that contain dots with Get-ObjectMemberValue' {
        $settings = [pscustomobject]@{ 'configuration.backupStorageLocation.bucket' = 'container' }
        Get-ObjectMemberValue $settings 'configuration.backupStorageLocation.bucket' | Should -Be 'container'
    }
}

Describe 'ConvertTo-UtcDateTimeOffset' {
    It 'normalises <Case> to UTC' -TestCases @(
        @{ Case = 'ISO string with Z'; Value = '2026-04-05T03:01:35Z' }
        @{ Case = 'ISO string with offset'; Value = '2026-04-05T07:01:35+04:00' }
        @{ Case = 'DateTime (Utc kind)'; Value = [datetime]::SpecifyKind([datetime]'2026-04-05T03:01:35', 'Utc') }
        @{ Case = 'DateTime (Unspecified kind)'; Value = [datetime]'2026-04-05T03:01:35' }
        @{ Case = 'DateTimeOffset'; Value = [System.DateTimeOffset]'2026-04-05T07:01:35+04:00' }
    ) {
        $result = ConvertTo-UtcDateTimeOffset $Value
        $result.Offset | Should -Be ([timespan]::Zero)
        $result.ToString('yyyy-MM-ddTHH:mm:ss') | Should -Be '2026-04-05T03:01:35'
    }

    It 'converts a Local DateTime (ConvertFrom-Json output for offset strings)' {
        $local = [System.DateTimeOffset]::new(2026, 4, 5, 3, 1, 35, [timespan]::Zero).LocalDateTime
        (ConvertTo-UtcDateTimeOffset $local).ToString('yyyy-MM-ddTHH:mm:ss') | Should -Be '2026-04-05T03:01:35'
    }

    It 'returns $null for empty input and throws for garbage' {
        ConvertTo-UtcDateTimeOffset '' | Should -BeNullOrEmpty
        { ConvertTo-UtcDateTimeOffset 'not-a-date' } | Should -Throw '*ISO-8601*'
    }
}

Describe 'ConvertFrom-ArmResourceId' {
    It 'parses a cluster ID even with ARM''s lowercase "resourcegroups" segment' {
        $id = ConvertFrom-ArmResourceId '/subscriptions/00000000-0000-0000-0000-000000000001/resourcegroups/rg-aks-prod/providers/Microsoft.ContainerService/managedClusters/aks-prod'
        $id.SubscriptionId | Should -Be '00000000-0000-0000-0000-000000000001'
        $id.ResourceGroup | Should -Be 'rg-aks-prod'
        $id.ResourceType | Should -Be 'Microsoft.ContainerService/managedClusters'
        $id.Name | Should -Be 'aks-prod'
    }

    It 'parses child resources, resource groups and subscriptions' {
        (ConvertFrom-ArmResourceId ((Get-TestVaultId) + '/backupInstances/bi-1')).ResourceType | Should -Be 'Microsoft.DataProtection/backupVaults/backupInstances'
        (ConvertFrom-ArmResourceId '/subscriptions/s1/resourceGroups/rg1').ResourceType | Should -Be 'Microsoft.Resources/resourceGroups'
        (ConvertFrom-ArmResourceId '/subscriptions/s1').ResourceType | Should -Be 'Microsoft.Resources/subscriptions'
    }

    It 'rejects malformed ID "<Id>"' -TestCases @(
        @{ Id = '' }
        @{ Id = 'aks-prod' }
        @{ Id = '/subscriptions/s1/resourceGroups' }
        @{ Id = '/subscriptions/s1/resourceGroups/rg/providers/Microsoft.ContainerService/managedClusters' }
        @{ Id = '/subscriptions/s1/foo/rg/providers/Microsoft.ContainerService/managedClusters/aks' }
    ) {
        { ConvertFrom-ArmResourceId $Id } | Should -Throw
    }

    It 'compares IDs case-insensitively and ignores trailing slashes' {
        Test-ArmResourceIdEqual '/subscriptions/S1/resourcegroups/RG/providers/X/y/z' '/subscriptions/s1/resourceGroups/rg/providers/x/Y/Z/' | Should -BeTrue
        Test-ArmResourceIdEqual '' '/subscriptions/s1' | Should -BeFalse
    }
}

Describe 'Recovery point selection (n-1)' {
    BeforeAll {
        # Real (sanitized) list: 4 points with Vault+Operational copies, the oldest one Operational only.
        $script:points = @(Get-Fixture 'recovery-points.json')
        $script:now = [System.DateTimeOffset]'2026-04-06T00:00:00Z'
    }

    It 'selects n-1 - the second newest eligible point - by default' {
        $selection = Select-AksRecoveryPoint -RecoveryPoint $points -DataStore VaultStore -Now $now
        $selection.Label | Should -Be 'n-1'
        $selection.RecoveryPoint.Id | Should -Be 'f5954571c5c64dbdbcef0c1ae006a99e'
        $selection.Mode | Should -Be 'offset'
    }

    It 'selects n (newest) with offset 0' {
        (Select-AksRecoveryPoint -RecoveryPoint $points -DataStore VaultStore -Offset 0 -Now $now).RecoveryPoint.Id | Should -Be '70df127dc4c441c199fb02dd1dd59536'
    }

    It 'orders by recovery point time, not by API order' {
        $shuffled = @($points[3], $points[0], $points[4], $points[2], $points[1])
        (Select-AksRecoveryPoint -RecoveryPoint $shuffled -DataStore VaultStore -Now $now).RecoveryPoint.Id | Should -Be 'f5954571c5c64dbdbcef0c1ae006a99e'
    }

    It 'counts only points that exist in the requested tier' {
        @(Get-EligibleRecoveryPoint -RecoveryPoint $points -DataStore VaultStore).Count | Should -Be 4
        @(Get-EligibleRecoveryPoint -RecoveryPoint $points -DataStore OperationalStore).Count | Should -Be 5
        (Select-AksRecoveryPoint -RecoveryPoint $points -DataStore OperationalStore -Offset 4 -Now $now).RecoveryPoint.Id | Should -Be '926ef1cac680409baf33a1649baf70e8'
        { Select-AksRecoveryPoint -RecoveryPoint $points -DataStore VaultStore -Offset 4 -Now $now } | Should -Throw '*only 4 eligible*'
    }

    It 'parses recovery point times whether ConvertFrom-Json produced DateTime or string' {
        $asStrings = @(Get-Fixture 'recovery-points.json')
        foreach ($point in $asStrings) { $point.properties.recoveryPointTime = (ConvertTo-UtcDateTimeOffset $point.properties.recoveryPointTime).ToString('o') }
        $asStrings[0].properties.recoveryPointTime | Should -BeOfType [string]
        (Select-AksRecoveryPoint -RecoveryPoint $asStrings -DataStore VaultStore -Now $now).RecoveryPoint.Id | Should -Be 'f5954571c5c64dbdbcef0c1ae006a99e'
    }

    It 'skips Partial points unless allowPartial is set' {
        $copy = @(Get-Fixture 'recovery-points.json')
        $copy[1].properties.recoveryPointState = 'Partial'
        (Select-AksRecoveryPoint -RecoveryPoint $copy -DataStore VaultStore -Now $now).RecoveryPoint.Id | Should -Be '9d6f643b09a347d894969755124a82d2'
        (Select-AksRecoveryPoint -RecoveryPoint $copy -DataStore VaultStore -AllowPartial -Now $now).RecoveryPoint.Id | Should -Be 'f5954571c5c64dbdbcef0c1ae006a99e'
    }

    It 'skips tier copies that are not COMMITTED or not visible (latest still being tiered)' {
        $copy = @(Get-Fixture 'recovery-points.json')
        ($copy[0].properties.recoveryPointDataStoresDetails | Where-Object type -eq 'VaultStore').state = 'IN_PROGRESS'
        ($copy[1].properties.recoveryPointDataStoresDetails | Where-Object type -eq 'VaultStore').visible = $false
        $selection = Select-AksRecoveryPoint -RecoveryPoint $copy -DataStore VaultStore -Now $now
        $selection.EligibleCount | Should -Be 2
        $selection.RecoveryPoint.Id | Should -Be '31cef68d5b524b8280c10cc5e5749c3e'
    }

    It 'fails clearly when n-1 does not exist yet' {
        { Select-AksRecoveryPoint -RecoveryPoint @($points[0]) -DataStore VaultStore -Now $now } | Should -Throw '*n-1 needs at least 2*'
    }

    It 'fails when no point is eligible' {
        { Select-AksRecoveryPoint -RecoveryPoint @() -DataStore VaultStore -Now $now } | Should -Throw '*No eligible recovery points*'
        { Select-AksRecoveryPoint -RecoveryPoint @($points[4]) -DataStore VaultStore -Now $now } | Should -Throw '*No eligible recovery points*'
    }

    It 'honours a pinned recovery point case-insensitively and rejects unknown pins' {
        $selection = Select-AksRecoveryPoint -RecoveryPoint $points -DataStore VaultStore -PinnedRecoveryPointId '9D6F643B09A347D894969755124A82D2' -Now $now
        $selection.Mode | Should -Be 'pinned'
        $selection.Label | Should -Be 'n-2'
        { Select-AksRecoveryPoint -RecoveryPoint $points -DataStore VaultStore -PinnedRecoveryPointId '926ef1cac680409baf33a1649baf70e8' -Now $now } | Should -Throw '*not an eligible recovery point*'
    }

    It 'fails when the selected point is older than maxAgeHours (stalled backups)' {
        { Select-AksRecoveryPoint -RecoveryPoint $points -DataStore VaultStore -MaxAgeHours 24 -Now ([System.DateTimeOffset]'2026-04-08T00:00:00Z') } | Should -Throw '*exceeds maxAgeHours=24*'
        { Select-AksRecoveryPoint -RecoveryPoint $points -DataStore VaultStore -MaxAgeHours 72 -Now ([System.DateTimeOffset]'2026-04-06T00:00:00Z') } | Should -Not -Throw
    }

    It 'lists candidates newest first and marks the selection' {
        $selection = Select-AksRecoveryPoint -RecoveryPoint $points -DataStore VaultStore -Now $now
        $selection.Candidates.Label | Should -Be @('n', 'n-1', 'n-2', 'n-3')
        @($selection.Candidates | Where-Object Selected).Id | Should -Be 'f5954571c5c64dbdbcef0c1ae006a99e'
    }
}

Describe 'Recovery point request parsing' {
    It 'maps "<Selection>" to offset <Expected>' -TestCases @(
        @{ Selection = 'config'; Expected = $null }
        @{ Selection = 'n'; Expected = 0 }
        @{ Selection = 'n-1'; Expected = 1 }
        @{ Selection = 'N-12'; Expected = 12 }
    ) {
        ConvertFrom-RecoveryPointSelection $Selection | Should -Be $Expected
    }

    It 'rejects selection "<Selection>"' -TestCases @(@{ Selection = 'n+1' }, @{ Selection = 'latest' }, @{ Selection = 'n-100' }) {
        { ConvertFrom-RecoveryPointSelection $Selection } | Should -Throw
    }

    It 'treats "<Value>" as no pin' -TestCases @(@{ Value = 'auto' }, @{ Value = 'AUTO' }, @{ Value = '' }, @{ Value = '  ' }) {
        Resolve-PinnedRecoveryPointId $Value | Should -BeNullOrEmpty
    }

    It 'rejects injection attempts in pinned IDs: <Value>' -TestCases @(
        @{ Value = 'abc; Remove-Item -Recurse /' }
        @{ Value = '$(whoami)' }
        @{ Value = "abc`nxyz" }
        @{ Value = '../../etc/passwd' }
    ) {
        { Resolve-PinnedRecoveryPointId $Value } | Should -Throw '*not valid*'
    }
}

Describe 'Configuration rules' {
    It 'applies defaults to a minimal configuration' {
        $raw = [pscustomobject]@{
            name = 'x'; backupVault = [pscustomobject]@{ subscriptionId = 's'; resourceGroup = 'rg'; name = 'v' }
            backupInstanceName = 'bi'; targetClusterResourceId = (Get-TestTargetClusterId); sourceDataStore = 'OperationalStore'
            restore = [pscustomobject]@{ includedNamespaces = @('a') }
        }
        $config = Resolve-AksRestoreConfiguration $raw
        $config.recoveryPoint.offset | Should -Be 1
        $config.recoveryPoint.maxAgeHours | Should -BeNullOrEmpty
        $config.restore.conflictPolicy | Should -Be 'Skip'
        $config.restore.includeClusterScopeResources | Should -BeTrue
        $config.restore.excludedNamespaces.Count | Should -Be 0
        $config.kubernetes.enabled | Should -BeTrue
        $config.kubernetes.cleanupBeforeRestore | Should -BeFalse
        $config.restoreJob.timeoutMinutes | Should -Be 180
        @(Test-AksRestoreConfiguration $config).Count | Should -Be 0
    }

    It 'reports <Code>' -TestCases @(
        @{ Code = 'ConfigStagingRequired'; DataStore = 'VaultStore'; Set = @{ staging = $null } }
        @{ Code = 'ConfigStagingNotAllowed'; DataStore = 'OperationalStore'; Set = @{ 'staging.resourceGroupId' = '/subscriptions/s/resourceGroups/rg'; 'staging.storageAccountId' = '/subscriptions/s/resourceGroups/rg/providers/Microsoft.Storage/storageAccounts/sa' } }
        @{ Code = 'ConfigSecondaryRegionNeedsVault'; DataStore = 'OperationalStore'; Set = @{ useSecondaryRegion = $true } }
        @{ Code = 'ConfigInvalidStaging'; DataStore = 'VaultStore'; Set = @{ 'staging.storageAccountId' = '/subscriptions/s/resourceGroups/rg' } }
        @{ Code = 'ConfigInvalidTarget'; DataStore = 'VaultStore'; Set = @{ targetClusterResourceId = '/subscriptions/s/resourceGroups/rg/providers/Microsoft.Compute/virtualMachines/vm' } }
        @{ Code = 'ConfigNoNamespaces'; DataStore = 'VaultStore'; Set = @{ 'restore.includedNamespaces' = @() } }
        @{ Code = 'ConfigInvalidNamespace'; DataStore = 'VaultStore'; Set = @{ 'restore.includedNamespaces' = @('Orders') } }
        @{ Code = 'ConfigDuplicateNamespace'; DataStore = 'VaultStore'; Set = @{ 'restore.includedNamespaces' = @('a', 'a') } }
        @{ Code = 'ConfigMappingNotIncluded'; DataStore = 'VaultStore'; Set = @{ 'restore.namespaceMappings' = [pscustomobject]@{ other = 'x' } } }
        @{ Code = 'ConfigMappingCollision'; DataStore = 'VaultStore'; Set = @{ 'restore.namespaceMappings' = [pscustomobject]@{ orders = 'payments' } } }
        @{ Code = 'ConfigNamespaceOverlap'; DataStore = 'VaultStore'; Set = @{ 'restore.excludedNamespaces' = @('orders') } }
        @{ Code = 'ConfigCleanupProtectedNamespace'; DataStore = 'VaultStore'; Set = @{ 'restore.includedNamespaces' = @('kube-system'); 'kubernetes.cleanupBeforeRestore' = $true } }
        @{ Code = 'ConfigCleanupProtectedNamespace'; DataStore = 'VaultStore'; Set = @{ 'restore.namespaceMappings' = [pscustomobject]@{ orders = 'dataprotection-microsoft' }; 'kubernetes.cleanupBeforeRestore' = $true } }
        @{ Code = 'ConfigCleanupOnSource'; DataStore = 'VaultStore'; Set = @{ allowRestoreToSourceCluster = $true; 'kubernetes.cleanupBeforeRestore' = $true } }
        @{ Code = 'ConfigCleanupNeedsKubernetes'; DataStore = 'VaultStore'; Set = @{ 'kubernetes.enabled' = $false; 'kubernetes.cleanupBeforeRestore' = $true } }
        @{ Code = 'ConfigInvalidTimeout'; DataStore = 'VaultStore'; Set = @{ 'restoreJob.timeoutMinutes' = 400 } }
    ) {
        $config = New-TestConfiguration -DataStore $DataStore -Set $Set
        @(Test-AksRestoreConfiguration $config).Code | Should -Contain $Code
    }

    It 'maps target namespaces through namespaceMappings' {
        $config = New-TestConfiguration -Set @{ 'restore.namespaceMappings' = [pscustomobject]@{ orders = 'orders-dr' } }
        Get-AksRestoreTargetNamespace $config.restore | Should -Be @('orders-dr', 'payments')
    }

    It 'identifies protected namespaces' {
        Get-ProtectedNamespace @('orders', 'kube-system', 'default', 'aks-command', 'dataprotection-microsoft', 'kube-public2') | Should -Be @('kube-system', 'default', 'aks-command', 'dataprotection-microsoft', 'kube-public2')
    }
}

Describe 'Restore criteria and request' {
    It 'builds operational-tier criteria from the CLI template' {
        $config = New-TestConfiguration -DataStore OperationalStore
        $criteria = ConvertTo-AksRestoreCriterion -Template (Get-Fixture 'restore-config-template-operational.json') -Configuration $config
        $criteria.object_type | Should -Be 'KubernetesClusterRestoreCriteria'
        $criteria.included_namespaces | Should -Be @('orders', 'payments')
        $criteria.staging_resource_group_id | Should -BeNullOrEmpty
        $criteria.conflict_policy | Should -Be 'Skip'
    }

    It 'builds vault-tier criteria carrying the staging resources' {
        $config = New-TestConfiguration -DataStore VaultStore
        $criteria = ConvertTo-AksRestoreCriterion -Template (Get-Fixture 'restore-config-template-operational.json') -Configuration $config
        $criteria.object_type | Should -Be 'KubernetesClusterVaultTierRestoreCriteria'
        $criteria.staging_storage_account_id | Should -Be $config.staging.storageAccountId
    }

    It 'serialises a single namespace as a JSON array (regression: PowerShell unrolls 1-item arrays)' {
        $config = New-TestConfiguration -Set @{ 'restore.includedNamespaces' = @('orders') }
        $json = ConvertTo-AksRestoreCriterion -Template (Get-Fixture 'restore-config-template-vault.json') -Configuration $config | ConvertTo-Json -Depth 10
        ($json | ConvertFrom-Json -NoEnumerate).included_namespaces.GetType().IsArray | Should -BeTrue
        $json | Should -Match '"included_namespaces":\s*\[\s*"orders"\s*\]'
    }

    It 'maps namespace mappings, hooks and resource modifier, without mutating the template' {
        $template = Get-Fixture 'restore-config-template-operational.json'
        $config = New-TestConfiguration -Set @{
            'restore.namespaceMappings'           = [pscustomobject]@{ orders = 'orders-dr' }
            'restore.restoreHookReferences'       = @([pscustomobject]@{ name = 'post-restore'; namespace = 'ops' })
            'restore.resourceModifierReference'   = [pscustomobject]@{ name = 'dr-modifier'; namespace = 'ops' }
            'restore.persistentVolumeRestoreMode' = 'RestoreWithoutVolumeData'
        }
        $criteria = ConvertTo-AksRestoreCriterion -Template $template -Configuration $config
        $criteria.namespace_mappings.orders | Should -Be 'orders-dr'
        $criteria.restore_hook_references[0].name | Should -Be 'post-restore'
        $criteria.resource_modifier_reference.namespace | Should -Be 'ops'
        $criteria.persistent_volume_restore_mode | Should -Be 'RestoreWithoutVolumeData'
        $template.included_namespaces | Should -BeNullOrEmpty
    }

    It 'accepts a consistent CLI-built request and flags every mismatch' {
        $request = Get-Fixture 'restore-request-vaultstore.json'
        $target = '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-aks-dr/providers/Microsoft.ContainerService/managedClusters/aks-dr'
        @(Test-AksRestoreRequest -Request $request -RecoveryPointId '1a2b3c' -RestoreLocation 'uaenorth' -DataStore VaultStore -TargetClusterId $target).Count | Should -Be 0
        $issues = @(Test-AksRestoreRequest -Request $request -RecoveryPointId 'other' -RestoreLocation 'qatarcentral' -DataStore OperationalStore -TargetClusterId (Get-TestTargetClusterId))
        $issues.Count | Should -Be 5
    }
}

Describe 'Preflight checks' {
    BeforeAll {
        $script:config = New-TestConfiguration
        $script:instance = Get-Fixture 'backup-instance.json'
        $script:extension = Get-Fixture 'backup-extension.json'
        $script:bindings = @(Get-Fixture 'trusted-access-bindings.json')
        $script:invoke = {
            param([hashtable] $Override = @{})
            $arguments = @{
                Configuration        = $config
                VaultId              = Get-TestVaultId
                BackupInstance       = $instance
                TargetCluster        = Get-TestTargetCluster
                BackupExtension      = $extension
                TrustedAccessBinding = $bindings
            }
            foreach ($key in $Override.Keys) { $arguments[$key] = $Override[$key] }
            @(Test-AksRestorePreflight @arguments)
        }
    }

    It 'passes for a running target with a healthy extension and trusted access' {
        @(& $invoke).Count | Should -Be 0
    }

    It 'matches trusted access case-insensitively (regression: ARM returns resourcegroups and resourceGroups)' {
        @(& $invoke @{ VaultId = (Get-TestVaultId).ToUpperInvariant().Replace('RESOURCEGROUPS', 'resourcegroups') }).Count | Should -Be 0
    }

    It 'reports <Code>' -TestCases @(
        # Test-case data is evaluated during discovery (before BeforeAll), so it must not call helpers.
        @{ Code = 'TargetClusterNotRunning'; Case = 'stoppedCluster' }
        @{ Code = 'TargetClusterNotFound'; Case = 'missingCluster' }
        @{ Code = 'BackupExtensionMissing'; Case = 'missingExtension' }
        @{ Code = 'TrustedAccessMissing'; Case = 'missingTrustedAccess' }
        @{ Code = 'BackupInstanceNotFound'; Case = 'missingInstance' }
    ) {
        $override = switch ($Case) {
            'stoppedCluster' { @{ TargetCluster = (Get-TestTargetCluster -PowerState 'Stopped') } }
            'missingCluster' { @{ TargetCluster = $null } }
            'missingExtension' { @{ BackupExtension = $null } }
            'missingTrustedAccess' { @{ TrustedAccessBinding = @(Get-TestTrustedAccessBindingWithoutVault) } }
            'missingInstance' { @{ BackupInstance = $null } }
        }
        $issues = & $invoke $override
        ($issues | Where-Object Code -eq $Code).Severity | Should -Be 'Error'
    }

    It 'reports an unhealthy backup extension' {
        $broken = Get-Fixture 'backup-extension.json'
        $broken.properties.provisioningState = 'Failed'
        (& $invoke @{ BackupExtension = $broken }).Code | Should -Contain 'BackupExtensionUnhealthy'
    }

    It 'blocks restoring into the protected source cluster unless explicitly allowed' {
        $sourceId = $instance.properties.dataSourceInfo.resourceID
        $blocked = New-TestConfiguration -Set @{ targetClusterResourceId = $sourceId }
        (& $invoke @{ Configuration = $blocked }).Code | Should -Contain 'TargetIsSourceCluster'
        $allowed = New-TestConfiguration -Set @{ targetClusterResourceId = $sourceId; allowRestoreToSourceCluster = $true }
        $issues = & $invoke @{ Configuration = $allowed }
        ($issues | Where-Object Code -eq 'RestoreToSourceCluster').Severity | Should -Be 'Warning'
    }

    It 'never allows namespace cleanup on the source cluster' {
        $config = New-TestConfiguration -Set @{ targetClusterResourceId = $instance.properties.dataSourceInfo.resourceID; 'kubernetes.cleanupBeforeRestore' = $true }
        (& $invoke @{ Configuration = $config }).Code | Should -Contain 'CleanupOnSourceCluster'
    }

    It 'warns when protection is stopped and when kubectl steps target a private cluster' {
        $stopped = Get-Fixture 'backup-instance.json'
        $stopped.properties.currentProtectionState = 'ProtectionStopped'
        $issues = & $invoke @{ BackupInstance = $stopped; TargetCluster = (Get-TestTargetCluster -Private) }
        ($issues | Where-Object Severity -eq 'Warning').Code | Should -Be @('ProtectionNotConfigured', 'PrivateCluster')
    }

    It 'gives a ready-to-run trusted access remediation' {
        $issue = (& $invoke @{ TrustedAccessBinding = @() }) | Where-Object Code -eq 'TrustedAccessMissing'
        $issue.Remediation | Should -Match 'az aks trustedaccess rolebinding create -g rg-aks-dr --cluster-name aks-dr -n aksrestore-[0-9a-f]{8} '
    }
}

Describe 'Target cluster details' {
    It 'derives the backup storage account from dotted extension settings' {
        $status = Get-AksBackupExtensionStatus (Get-Fixture 'backup-extension.json')
        $status.Healthy | Should -BeTrue
        $status.StorageAccountId | Should -Be '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-backup-prod/providers/Microsoft.Storage/storageAccounts/stbackupprod'
        $status.BlobContainer | Should -Be 'rg-aks-prod-aks-prod'
        (Get-AksBackupExtensionStatus $null).Installed | Should -BeFalse
    }

    It 'returns the user-assigned identity principal, or the system-assigned one' {
        Get-AksClusterIdentityPrincipalId (Get-Fixture 'aks-cluster.json') | Should -Be '00000000-0000-0000-0000-000000000012'
        Get-AksClusterIdentityPrincipalId ([pscustomobject]@{ identity = [pscustomobject]@{ type = 'SystemAssigned'; principalId = 'p-1' } }) | Should -Be 'p-1'
    }

    It 'resolves the identity while -WhatIf is active (regression: ForEach-Object member shorthand honours ShouldProcess)' {
        $principal = InModuleScope AksRestore -Parameters @{ Cluster = (Get-Fixture 'aks-cluster.json') } {
            param($Cluster)
            $WhatIfPreference = $true
            Get-AksClusterIdentityPrincipalId $Cluster
        }
        $principal | Should -Be '00000000-0000-0000-0000-000000000012'
    }

    It 'names trusted access bindings deterministically within 24 characters' {
        $name = Get-TrustedAccessBindingName (Get-TestVaultId)
        $name | Should -Match '^aksrestore-[0-9a-f]{8}$'
        $name.Length | Should -BeLessOrEqual 24
        Get-TrustedAccessBindingName ((Get-TestVaultId).ToUpperInvariant()) | Should -Be $name
    }
}

Describe 'Restore job tracking' {
    It 'extracts the job ID from <Case>' -TestCases @(
        @{ Case = 'a GUID'; Response = [pscustomobject]@{ jobId = '4f8c2d1e-7a6b-4c3d-9e8f-0a1b2c3d4e5f' } }
        @{ Case = 'an ARM ID'; Response = [pscustomobject]@{ jobId = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-backup-prod/providers/Microsoft.DataProtection/backupVaults/bv-aks-prod/backupJobs/4f8c2d1e-7a6b-4c3d-9e8f-0a1b2c3d4e5f' } }
    ) {
        Get-DataProtectionJobId $Response | Should -Be '4f8c2d1e-7a6b-4c3d-9e8f-0a1b2c3d4e5f'
    }

    It 'returns nothing without a job ID and rejects unexpected values' {
        Get-DataProtectionJobId ([pscustomobject]@{ objectType = 'OperationJobExtendedInfo' }) | Should -BeNullOrEmpty
        { Get-DataProtectionJobId ([pscustomobject]@{ jobId = 'not a job;id' }) } | Should -Throw
    }

    It 'maps status <Status> to <Outcome>' -TestCases @(
        @{ Status = 'Started'; Outcome = 'Running' }
        @{ Status = 'InProgress'; Outcome = 'Running' }
        @{ Status = 'Cancelling'; Outcome = 'Running' }
        @{ Status = 'Paused'; Outcome = 'Running' }
        @{ Status = 'Completed'; Outcome = 'Succeeded' }
        @{ Status = 'CompletedWithWarnings'; Outcome = 'SucceededWithIssues' }
        @{ Status = 'Failed'; Outcome = 'Failed' }
        @{ Status = 'Cancelled'; Outcome = 'Failed' }
    ) {
        $state = Get-AksRestoreJobState (New-TestJob -Status $Status)
        $state.Outcome | Should -Be $Outcome
        $state.IsTerminal | Should -Be ($Outcome -ne 'Running')
    }

    It 'collects error, warning and sub-task details' {
        $job = New-TestJob -Status Failed -ErrorDetail @([pscustomobject]@{ code = 'UserErrorMissingRole'; message = 'Vault lacks Reader'; recommendedAction = @('Grant Reader') }) `
            -Warning @([pscustomobject]@{ resourceName = 'pvc-1'; warning = [pscustomobject]@{ code = 'W1'; message = 'skipped' } }) `
            -SubTask @([pscustomobject]@{ taskName = 'Restore'; taskStatus = 'Failed' })
        $state = Get-AksRestoreJobState $job
        $state.Errors | Should -Be @('UserErrorMissingRole - Vault lacks Reader - Grant Reader')
        $state.Warnings | Should -Be @('pvc-1: W1 - skipped')
        $state.SubTasks | Should -Be @('Restore: Failed')
    }

    It 'finds only running restore jobs of the same backup instance' {
        $jobs = @(Get-Fixture 'jobs-backup-only.json') + @(
            (New-TestJob -Status InProgress -Name 'a0000000-0000-0000-0000-000000000001')
            (New-TestJob -Status Completed -Name 'a0000000-0000-0000-0000-000000000002')
            (New-TestJob -Status InProgress -Name 'a0000000-0000-0000-0000-000000000003' -InstanceName 'another-instance')
            (New-TestJob -Status InProgress -Name 'a0000000-0000-0000-0000-000000000004' -Category 'Backup')
        )
        $active = Find-ActiveRestoreJob -Job $jobs -BackupInstanceName 'aks-prod-aks-prod-0b5e2c1a-0000-0000-0000-000000000000'
        @($active).name | Should -Be @('a0000000-0000-0000-0000-000000000001')
        @(Find-ActiveRestoreJob -Job @(Get-Fixture 'jobs-backup-only.json') -BackupInstanceName 'x').Count | Should -Be 0
    }
}

Describe 'Namespace health and ownership' {
    BeforeAll {
        $script:namespace = Get-Fixture 'kubectl-namespace-owned.json'
        $script:workloads = Get-Fixture 'kubectl-workloads-healthy.json'
    }

    It 'is healthy when workloads are ready (including a Deployment scaled to zero) and PVCs are bound' {
        $health = Get-NamespaceHealth -Namespace orders -NamespaceObject $namespace -ResourceList $workloads
        $health.Healthy | Should -BeTrue
        $health.HasWorkloads | Should -BeTrue
        $health.Workloads.Count | Should -Be 4
    }

    It 'is unhealthy while replicas are not ready' {
        $pending = Get-Fixture 'kubectl-workloads-healthy.json'
        $pending.items[0].status.availableReplicas = 1
        $health = Get-NamespaceHealth -Namespace orders -NamespaceObject $namespace -ResourceList $pending
        $health.Healthy | Should -BeFalse
        $health.Unhealthy[0].Detail | Should -Be '1/2 ready'
    }

    It 'requires bound PVCs only when asked to' {
        $pending = Get-Fixture 'kubectl-workloads-healthy.json'
        $pending.items[3].status.phase = 'Pending'
        (Get-NamespaceHealth -Namespace orders -NamespaceObject $namespace -ResourceList $pending).Healthy | Should -BeFalse
        (Get-NamespaceHealth -Namespace orders -NamespaceObject $namespace -ResourceList $pending -RequirePvcBound $false).Healthy | Should -BeTrue
    }

    It 'is unhealthy when the namespace is missing or terminating' {
        (Get-NamespaceHealth -Namespace orders -NamespaceObject $null -ResourceList $null).Exists | Should -BeFalse
        $terminating = Get-Fixture 'kubectl-namespace-owned.json'
        $terminating.status.phase = 'Terminating'
        (Get-NamespaceHealth -Namespace orders -NamespaceObject $terminating -ResourceList $workloads).Healthy | Should -BeFalse
    }

    It 'recognises only namespaces labelled for the same target' {
        Test-NamespaceOwnership $namespace -TargetName 'dr-uaenorth' | Should -BeTrue
        Test-NamespaceOwnership $namespace -TargetName 'dr-other' | Should -BeFalse
        Test-NamespaceOwnership $namespace -TargetName 'DR-UAENORTH' | Should -BeFalse
        Test-NamespaceOwnership ([pscustomobject]@{ metadata = [pscustomobject]@{ name = 'x' } }) -TargetName 'dr-uaenorth' | Should -BeFalse
    }
}

Describe 'RBAC planning' {
    It 'plans the operational-tier restore roles from the AKS backup documentation' {
        $plan = Get-AksRestoreRoleAssignmentPlan -DataStore OperationalStore -VaultPrincipalId v -ClusterPrincipalId c -ExtensionPrincipalId e -TargetClusterId (Get-TestTargetClusterId) -SnapshotResourceGroupId '/subscriptions/s/resourceGroups/snap' -BackupStorageAccountId '/subscriptions/s/resourceGroups/rg/providers/Microsoft.Storage/storageAccounts/sa'
        @($plan | ForEach-Object { "$($_.PrincipalId)|$($_.Role)|$(($_.Scope -split '/')[-1])" }) | Should -Be @('v|Reader|aks-dr', 'v|Reader|snap', 'c|Contributor|snap', 'e|Storage Blob Data Contributor|sa')
    }

    It 'plans the vault-tier restore roles' {
        $plan = Get-AksRestoreRoleAssignmentPlan -DataStore VaultStore -VaultPrincipalId v -ClusterPrincipalId c -ExtensionPrincipalId e -TargetClusterId (Get-TestTargetClusterId) -StagingResourceGroupId '/subscriptions/s/resourceGroups/stage' -StagingStorageAccountId '/subscriptions/s/resourceGroups/stage/providers/Microsoft.Storage/storageAccounts/sa'
        @($plan | ForEach-Object { "$($_.PrincipalId)|$($_.Role)|$(($_.Scope -split '/')[-1])" }) | Should -Be @(
            'v|Reader|aks-dr', 'v|Contributor|stage', 'v|Storage Account Contributor|sa', 'v|Storage Blob Data Owner|sa', 'c|Contributor|stage', 'e|Storage Blob Data Contributor|sa')
    }

    It 'requires the tier-specific scopes' {
        { Get-AksRestoreRoleAssignmentPlan -DataStore VaultStore -VaultPrincipalId v -ClusterPrincipalId c -ExtensionPrincipalId e -TargetClusterId (Get-TestTargetClusterId) } | Should -Throw '*Staging*'
    }

    It 'scopes pipeline roles to the vault, or its resource group for cross-region restore' {
        $plan = Get-AksRestorePipelineRoleAssignmentPlan -PipelinePrincipalId p -VaultId (Get-TestVaultId) -TargetClusterId (Get-TestTargetClusterId)
        $plan.Scope | Should -Be @((Get-TestVaultId), (Get-TestTargetClusterId), (Get-TestTargetClusterId))
        $plan[2].Role | Should -Be 'AKS Restore Kubernetes Operator'
        $crr = Get-AksRestorePipelineRoleAssignmentPlan -PipelinePrincipalId p -VaultId (Get-TestVaultId) -TargetClusterId (Get-TestTargetClusterId) -UseSecondaryRegion $true -KubernetesAuthorization KubernetesRBAC
        $crr.Scope | Should -Be @('/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-backup-prod', (Get-TestTargetClusterId))
    }

    It 'treats an assignment at the same or an ancestor scope as present, but not a sibling' {
        $scope = Get-TestTargetClusterId
        $assignments = @(
            [pscustomobject]@{ principalId = 'p'; roleDefinitionName = 'Reader'; scope = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-aks-dr' }
            [pscustomobject]@{ principalId = 'p'; roleDefinitionName = 'Contributor'; scope = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-aks-d' }
        )
        Test-RoleAssignmentPresent -Assignment $assignments -PrincipalId p -Role Reader -Scope $scope | Should -BeTrue
        Test-RoleAssignmentPresent -Assignment $assignments -PrincipalId p -Role Contributor -Scope $scope | Should -BeFalse
        Test-RoleAssignmentPresent -Assignment $assignments -PrincipalId other -Role Reader -Scope $scope | Should -BeFalse
    }

    It 'renders custom roles and detects drift' {
        $template = Get-Content (Join-Path $PSScriptRoot '../infra/rbac/aks-restore-operator.role.json') -Raw | ConvertFrom-Json
        $desired = ConvertTo-AksRestoreRoleDefinition -Template $template -SubscriptionId @('B', 'a', 'b')
        $desired.AssignableScopes | Should -Be @('/subscriptions/a', '/subscriptions/b')
        $existing = [pscustomobject]@{ permissions = @([pscustomobject]@{ actions = @($template.Actions | Sort-Object -Descending); notActions = @(); dataActions = @(); notDataActions = @() }); assignableScopes = @('/subscriptions/a', '/subscriptions/b', '/subscriptions/c') }
        Test-RoleDefinitionCurrent -Existing $existing -Desired $desired | Should -BeTrue
        $existing.permissions[0].actions = @($template.Actions | Select-Object -Skip 1)
        Test-RoleDefinitionCurrent -Existing $existing -Desired $desired | Should -BeFalse
    }
}

Describe 'Error classification' {
    It 'treats "<Message>" as transient' -TestCases @(
        @{ Message = '(429) Too Many Requests' }
        @{ Message = '(ServiceUnavailable) The service is unavailable' }
        @{ Message = 'Connection aborted.' }
        @{ Message = 'Read timed out.' }
    ) {
        Test-TransientAzError $Message | Should -BeTrue
    }

    It 'treats authorization failures as permanent' {
        Test-TransientAzError '(AuthorizationFailed) The client does not have authorization' | Should -BeFalse
        Test-TransientAzError 'PrincipalNotFound' | Should -BeFalse
        Test-TransientAzError 'PrincipalNotFound' -AdditionalPattern 'PrincipalNotFound' | Should -BeTrue
    }

    It 'recognises real "not found" responses: <Case>' -TestCases @(
        @{ Case = 'az rest (extension)'; Message = 'ERROR: Not Found({"error":{"code":"ResourceNotFound","message":"Extension instance with name ''azure-aks-backup'' not found."}})' }
        @{ Case = 'backup-instance show'; Message = 'ERROR: (UserErrorGenericResourceNotFound) Azure resource does not exist.' }
        @{ Case = 'aks show'; Message = "ERROR: (ResourceNotFound) The Resource 'Microsoft.ContainerService/managedClusters/aks-dr' under resource group 'rg' was not found." }
    ) {
        Test-AzNotFoundError $Message | Should -BeTrue
    }

    It 'classifies kubectl connectivity errors as transient' {
        Test-TransientKubectlError 'Unable to connect to the server: dial tcp: i/o timeout' | Should -BeTrue
        Test-TransientKubectlError 'Error from server (Forbidden): namespaces is forbidden' | Should -BeFalse
    }
}

Describe 'Azure Pipelines logging commands' {
    It 'escapes message data and property values' {
        ConvertTo-AdoEscapedData "50% done`r`nnext" | Should -Be '50%AZP25 done%0D%0Anext'
        ConvertTo-AdoEscapedProperty 'a;b]c' | Should -Be 'a%3Bb%5Dc'
    }

    It 'formats commands with sorted properties' {
        Format-AdoLoggingCommand -Command 'task.setvariable' -Property @{ variable = 'rpId'; isOutput = 'true' } -Message 'abc' | Should -Be '##vso[task.setvariable isOutput=true;variable=rpId]abc'
        Format-AdoLoggingCommand -Command 'task.uploadsummary' -Message '/tmp/summary.md' | Should -Be '##vso[task.uploadsummary]/tmp/summary.md'
    }
}

Describe 'Summaries' {
    It 'renders a plan summary with the candidate list and issues, escaping table pipes' {
        $plan = [pscustomobject]@{
            target = 'dr-uaenorth'; status = 'Blocked'; dataStore = 'VaultStore'; restoreLocation = 'uaenorth'; targetNamespaces = @('orders')
            vault = [pscustomobject]@{ name = 'bv-aks-prod' }; backupInstance = [pscustomobject]@{ name = 'bi'; sourceClusterName = 'aks-prod' }
            targetCluster = [pscustomobject]@{ name = 'aks-dr' }; validation = [pscustomobject]@{ message = 'Skipped because of earlier errors' }
            selection = [pscustomobject]@{ label = 'n-1'; eligibleCount = 2; ageHours = 20.5; recoveryPoint = [pscustomobject]@{ id = 'rp-2'; time = [datetime]::SpecifyKind([datetime]'2026-04-05T02:57:50', 'Utc') }
                candidates = @([pscustomobject]@{ label = 'n'; id = 'rp-1'; time = '2026-04-05T03:01:35Z'; selected = $false }, [pscustomobject]@{ label = 'n-1'; id = 'rp-2'; time = '2026-04-05T02:57:50Z'; selected = $true }) }
            issues = @([pscustomobject]@{ severity = 'Error'; code = 'TargetClusterNotRunning'; message = 'power state | Stopped'; remediation = '' })
        }
        $markdown = Format-AksRestorePlanSummary $plan
        $markdown | Should -Match '\| Recovery point \| n-1 - rp-2 \|'
        $markdown | Should -Match '\| Recovery point time \| 2026-04-05 02:57:50 UTC \|'
        $markdown | Should -Match '\| n-1 \| rp-2 \| .* \| yes \|'
        $markdown | Should -Match 'power state \\\| Stopped'
    }

    It 'renders job and health summaries' {
        Format-AksRestoreJobSummary ([pscustomobject]@{ target = 't'; outcome = 'Succeeded'; jobId = 'j'; status = 'Completed'; recoveryPointId = 'rp'; targetClusterName = 'aks-dr'; startTime = $null; endTime = $null; duration = '00:10:00'; cleanup = 'Not enabled'; errors = @(); warnings = @('w1') }) |
            Should -Match '### Warnings'
        $report = [pscustomobject]@{ target = 't'; status = 'Healthy'; attempts = 1; namespaces = @([pscustomobject]@{ Namespace = 'orders'; Exists = $true; Healthy = $true; Workloads = @(1, 2); Unhealthy = @() }) }
        Format-AksRestoreHealthSummary $report | Should -Match '\| orders \| True \| True \| 2 \| - \|'
    }
}

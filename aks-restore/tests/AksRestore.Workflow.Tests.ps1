BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-AksRestoreTestModule

    function Register-FakeCloud {
        $script:state = New-FakeAzureState
        $script:kube = New-FakeKubernetesState
        Mock Invoke-AzCli -ModuleName AksRestore -MockWith { Invoke-FakeAzCli -State $script:state -Arguments $Arguments }
        Mock Invoke-Kubectl -ModuleName AksRestore -MockWith { Invoke-FakeKubectl -Kube $script:kube -Arguments $Arguments -Log $script:state.Calls }
        Mock Connect-AksRestoreCluster -ModuleName AksRestore -MockWith { $script:state.Calls.Add('connect'); $KubeconfigPath }
        Mock Disconnect-AksRestoreCluster -ModuleName AksRestore
        Mock Start-Sleep -ModuleName AksRestore
        Mock Write-AksRestoreLog -ModuleName AksRestore
    }

    $script:now = [System.DateTimeOffset]'2026-04-06T00:00:00Z'
    $script:triggerFilter = { $Arguments[2] -eq 'restore' -and $Arguments[3] -eq 'trigger' }
    $script:validateFilter = { $Arguments[2] -eq 'validate-for-restore' }
    $script:jobShowFilter = { $Arguments[1] -eq 'job' -and $Arguments[2] -eq 'show' }
}

Describe 'Invoke-AksRestorePlan' {
    BeforeEach {
        Register-FakeCloud
        $script:configPath = Write-TestConfigurationFile -Path (Join-Path $TestDrive 'dr-uaenorth.json')
        $script:out = Join-Path $TestDrive 'plan'
    }

    It 'writes a Ready plan for the n-1 recovery point and validates it exactly once' {
        $plan = Invoke-AksRestorePlan -ConfigPath $configPath -OutputDirectory $out -Now $now

        $plan.status | Should -Be 'Ready'
        $plan.selection.label | Should -Be 'n-1'
        $plan.selection.recoveryPoint.id | Should -Be 'f5954571c5c64dbdbcef0c1ae006a99e'
        $plan.restoreLocation | Should -Be 'uaenorth'
        $plan.validation.message | Should -Be 'Passed'
        $plan.targetNamespaces | Should -Be @('orders', 'payments')

        $request = Get-Content (Join-Path $out 'restore-request.json') -Raw | ConvertFrom-Json
        $request.recovery_point_id | Should -Be 'f5954571c5c64dbdbcef0c1ae006a99e'
        $request.restore_target_info.restore_criteria[0].object_type | Should -Be 'KubernetesClusterVaultTierRestoreCriteria'
        $request.restore_target_info.restore_criteria[0].included_namespaces | Should -Be @('orders', 'payments')
        (Get-FileHash (Join-Path $out 'restore-request.json') -Algorithm SHA256).Hash.ToLowerInvariant() | Should -Be $plan.request.sha256
        Test-Path (Join-Path $out 'summary.md') | Should -BeTrue

        Should -Invoke Invoke-AzCli -ModuleName AksRestore -Times 1 -Exactly -ParameterFilter $validateFilter
        Should -Invoke Invoke-AzCli -ModuleName AksRestore -Times 0 -Exactly -ParameterFilter $triggerFilter
    }

    It 'honours the run-time selection "n" and a pinned recovery point ID' {
        (Invoke-AksRestorePlan -ConfigPath $configPath -OutputDirectory $out -RecoveryPointSelection n -Now $now).selection.recoveryPoint.id | Should -Be '70df127dc4c441c199fb02dd1dd59536'
        $pinned = Invoke-AksRestorePlan -ConfigPath $configPath -OutputDirectory (Join-Path $TestDrive 'pinned') -RecoveryPointId '31cef68d5b524b8280c10cc5e5749c3e' -Now $now
        $pinned.selection.mode | Should -Be 'pinned'
        $pinned.selection.label | Should -Be 'n-3'
    }

    It 'is blocked - but still reports the selection - when the target cluster is stopped' {
        $state.TargetCluster.powerState.code = 'Stopped'

        { Invoke-AksRestorePlan -ConfigPath $configPath -OutputDirectory $out -Now $now } | Should -Throw '*TargetClusterNotRunning*'

        $plan = Get-Content (Join-Path $out 'restore-plan.json') -Raw | ConvertFrom-Json
        $plan.status | Should -Be 'Blocked'
        $plan.selection.recoveryPoint.id | Should -Be 'f5954571c5c64dbdbcef0c1ae006a99e'
        $plan.validation.message | Should -Be 'Skipped because of earlier errors'
        Should -Invoke Invoke-AzCli -ModuleName AksRestore -Times 0 -Exactly -ParameterFilter $validateFilter
    }

    It 'reports a validate-for-restore failure as a blocking issue with remediation' {
        $state.ValidationError = '(UserErrorMissingRequiredPermissions) The vault MSI lacks Reader on the target cluster'

        { Invoke-AksRestorePlan -ConfigPath $configPath -OutputDirectory $out -Now $now } | Should -Throw '*ValidateForRestoreFailed*'

        $plan = Get-Content (Join-Path $out 'restore-plan.json') -Raw | ConvertFrom-Json
        $plan.validation.message | Should -Be 'Failed'
        ($plan.issues | Where-Object code -eq 'ValidateForRestoreFailed').remediation | Should -Match 'Initialize-AksRestorePrerequisites'
    }

    It 'passes --use-secondary-region for cross-region targets' {
        $crr = Write-TestConfigurationFile -Path (Join-Path $TestDrive 'crr.json') -Set @{ useSecondaryRegion = $true }

        Invoke-AksRestorePlan -ConfigPath $crr -OutputDirectory $out -Now $now | Out-Null

        Should -Invoke Invoke-AzCli -ModuleName AksRestore -Times 1 -Exactly -ParameterFilter { $Arguments[1] -eq 'recovery-point' -and $Arguments -contains '--use-secondary-region' }
        Should -Invoke Invoke-AzCli -ModuleName AksRestore -Times 1 -Exactly -ParameterFilter { $Arguments[2] -eq 'validate-for-restore' -and $Arguments -contains '--use-secondary-region' }
    }

    It 'rejects an invalid configuration before calling Azure' {
        $invalid = Write-TestConfigurationFile -Path (Join-Path $TestDrive 'invalid.json') -Set @{ staging = $null }

        { Invoke-AksRestorePlan -ConfigPath $invalid -OutputDirectory $out -Now $now } | Should -Throw '*does not match the schema*'
        Should -Invoke Invoke-AzCli -ModuleName AksRestore -Times 0 -Exactly
    }
}

Describe 'Invoke-AksRestoreJob' {
    BeforeEach {
        Register-FakeCloud
        $script:configPath = Write-TestConfigurationFile -Path (Join-Path $TestDrive 'dr-uaenorth.json')
        $script:planDirectory = Join-Path $TestDrive 'plan'
        $script:out = Join-Path $TestDrive 'restore'
        Invoke-AksRestorePlan -ConfigPath $configPath -OutputDirectory $planDirectory -Now $now | Out-Null
        $state.Calls.Clear()
        # The namespaces the restore creates (unlabelled until the pipeline marks them).
        $script:kube = New-FakeKubernetesState -Namespace @{ orders = ''; payments = '' }
        $script:restore = { param([string] $Config = $configPath) Invoke-AksRestoreJob -ConfigPath $Config -PlanDirectory $planDirectory -OutputDirectory $out -Confirm:$false }
    }

    It 'triggers exactly once, waits for completion and labels the restored namespaces' {
        $result = & $restore

        $result.outcome | Should -Be 'Succeeded'
        $result.recoveryPointId | Should -Be 'f5954571c5c64dbdbcef0c1ae006a99e'
        Should -Invoke Invoke-AzCli -ModuleName AksRestore -Times 1 -Exactly -ParameterFilter $triggerFilter
        Should -Invoke Invoke-AzCli -ModuleName AksRestore -Times 2 -Exactly -ParameterFilter $jobShowFilter
        # One validation from building the plan in BeforeEach, one re-validation right before the trigger.
        Should -Invoke Invoke-AzCli -ModuleName AksRestore -Times 2 -Exactly -ParameterFilter $validateFilter
        Should -Invoke Invoke-Kubectl -ModuleName AksRestore -Times 2 -Exactly -ParameterFilter { $Arguments[0] -eq 'label' -and $Arguments -contains 'aks-restore/target=dr-uaenorth' }
        (Get-Content (Join-Path $out 'restore-result.json') -Raw | ConvertFrom-Json).jobId | Should -Be '4f8c2d1e-7a6b-4c3d-9e8f-0a1b2c3d4e5f'
    }

    It 'refuses when the configuration changed after the plan was made' {
        Write-TestConfigurationFile -Path $configPath -Set @{ 'restore.conflictPolicy' = 'Patch' } | Out-Null

        { & $restore } | Should -Throw '*changed after the plan*'
        Should -Invoke Invoke-AzCli -ModuleName AksRestore -Times 0 -Exactly -ParameterFilter $triggerFilter
    }

    It 'refuses a restore request that differs from the validated one' {
        Add-Content -Path (Join-Path $planDirectory 'restore-request.json') -Value ' '

        { & $restore } | Should -Throw '*does not match the SHA-256*'
        Should -Invoke Invoke-AzCli -ModuleName AksRestore -Times 0 -Exactly -ParameterFilter $triggerFilter
    }

    It 'refuses a plan that is not Ready' {
        $planFile = Join-Path $planDirectory 'restore-plan.json'
        $plan = Get-Content $planFile -Raw | ConvertFrom-Json
        $plan.status = 'Blocked'
        $plan | ConvertTo-Json -Depth 20 | Set-Content $planFile

        { & $restore } | Should -Throw '*only a Ready plan*'
    }

    It 'refuses while another restore of the same backup instance is running' {
        $state.Jobs = @($state.Jobs) + @(New-TestJob -Status InProgress -Name 'b0000000-0000-0000-0000-000000000001')

        { & $restore } | Should -Throw '*already running*b0000000-0000-0000-0000-000000000001*'
        Should -Invoke Invoke-AzCli -ModuleName AksRestore -Times 0 -Exactly -ParameterFilter $triggerFilter
    }

    It 'runs every check but triggers nothing with -WhatIf' {
        Invoke-AksRestoreJob -ConfigPath $configPath -PlanDirectory $planDirectory -OutputDirectory $out -WhatIf | Out-Null

        # Plan validation (BeforeEach) + the dry run's own re-validation.
        Should -Invoke Invoke-AzCli -ModuleName AksRestore -Times 2 -Exactly -ParameterFilter $validateFilter
        Should -Invoke Invoke-AzCli -ModuleName AksRestore -Times 0 -Exactly -ParameterFilter $triggerFilter
        Should -Invoke Invoke-Kubectl -ModuleName AksRestore -Times 0 -Exactly
    }

    It 'fails with the job error details when the restore job fails' {
        $state.JobStatuses = [System.Collections.Generic.Queue[string]]::new([string[]]@('InProgress', 'Failed'))
        $state.JobErrors = @([pscustomobject]@{ code = 'UserErrorRestoreFailed'; message = 'PVC data-orders-db-0 could not be restored' })

        { & $restore } | Should -Throw '*UserErrorRestoreFailed*PVC data-orders-db-0*'
        (Get-Content (Join-Path $out 'restore-result.json') -Raw | ConvertFrom-Json).outcome | Should -Be 'Failed'
        Should -Invoke Invoke-AzCli -ModuleName AksRestore -Times 1 -Exactly -ParameterFilter $triggerFilter
        Should -Invoke Invoke-Kubectl -ModuleName AksRestore -Times 0 -Exactly -ParameterFilter { $Arguments[0] -eq 'label' }
    }

    It 'stops polling at the timeout and never re-triggers' {
        $state.JobStatuses = [System.Collections.Generic.Queue[string]]::new([string[]]@('InProgress'))

        { & $restore } | Should -Throw '*did not finish within 5 minutes*'
        # 5 minutes / 10 s poll interval = 30 polls, then stop.
        Should -Invoke Invoke-AzCli -ModuleName AksRestore -Times 30 -Exactly -ParameterFilter $jobShowFilter
        Should -Invoke Invoke-AzCli -ModuleName AksRestore -Times 1 -Exactly -ParameterFilter $triggerFilter
        (Get-Content (Join-Path $out 'restore-result.json') -Raw | ConvertFrom-Json).outcome | Should -Be 'TimedOut'
    }

    It 'succeeds with issues on CompletedWithWarnings and fails when failOnWarnings is set' {
        $state.JobStatuses = [System.Collections.Generic.Queue[string]]::new([string[]]@('CompletedWithWarnings'))
        $state.JobWarnings = @([pscustomobject]@{ resourceName = 'orders/cm-1'; warning = [pscustomobject]@{ code = 'W1'; message = 'skipped existing' } })
        (& $restore).outcome | Should -Be 'SucceededWithIssues'

        # failOnWarnings changes the configuration, so plan again first.
        $strict = Write-TestConfigurationFile -Path (Join-Path $TestDrive 'dr-uaenorth.json') -Set @{ 'restoreJob.failOnWarnings' = $true }
        Invoke-AksRestorePlan -ConfigPath $strict -OutputDirectory $planDirectory -Now $now | Out-Null
        { & $restore $strict } | Should -Throw '*completed with warnings*'
    }

    Context 'cleanupBeforeRestore' {
        BeforeEach {
            Write-TestConfigurationFile -Path $configPath -Set @{ 'kubernetes.cleanupBeforeRestore' = $true } | Out-Null
            Invoke-AksRestorePlan -ConfigPath $configPath -OutputDirectory $planDirectory -Now $now | Out-Null
            $state.Calls.Clear()
        }

        It 'deletes only namespaces owned by this target, before triggering the restore' {
            $script:kube = New-FakeKubernetesState -Namespace @{ orders = 'dr-uaenorth' }

            (& $restore).cleanup | Should -Be 'orders=Deleted, payments=Absent'

            $deleteIndex = $state.Calls.FindIndex({ param($call) $call -like 'kubectl delete namespace orders*' })
            $triggerIndex = $state.Calls.FindIndex({ param($call) $call -like 'dataprotection backup-instance restore trigger*' })
            $deleteIndex | Should -BeGreaterOrEqual 0
            $deleteIndex | Should -BeLessThan $triggerIndex
            Should -Invoke Invoke-Kubectl -ModuleName AksRestore -Times 1 -Exactly -ParameterFilter { $Arguments[0] -eq 'delete' }
        }

        It 'deletes nothing and does not restore when a target namespace was not created by this pipeline' {
            $script:kube = New-FakeKubernetesState -Namespace @{ orders = 'dr-uaenorth'; payments = '' }

            { & $restore } | Should -Throw "*Namespace 'payments' exists*not labelled*"
            Should -Invoke Invoke-Kubectl -ModuleName AksRestore -Times 0 -Exactly -ParameterFilter { $Arguments[0] -eq 'delete' }
            Should -Invoke Invoke-AzCli -ModuleName AksRestore -Times 0 -Exactly -ParameterFilter $triggerFilter
        }
    }
}

Describe 'Test-AksRestoreHealth' {
    BeforeEach {
        Register-FakeCloud
        $script:configPath = Write-TestConfigurationFile -Path (Join-Path $TestDrive 'dr-uaenorth.json') -Set @{ 'kubernetes.verification.timeoutMinutes' = 1 }
        $script:out = Join-Path $TestDrive 'verify'
        $script:kube = New-FakeKubernetesState -Namespace @{ orders = 'dr-uaenorth'; payments = 'dr-uaenorth' }
    }

    It 'reports healthy restored namespaces' {
        $report = Test-AksRestoreHealth -ConfigPath $configPath -OutputDirectory $out -PollIntervalSeconds 20

        $report.status | Should -Be 'Healthy'
        $report.attempts | Should -Be 1
        Test-Path (Join-Path $out 'summary.md') | Should -BeTrue
        Should -Invoke Disconnect-AksRestoreCluster -ModuleName AksRestore -Times 1 -Exactly
    }

    It 'waits for workloads that become ready' {
        $kube.PendingCalls = 2

        (Test-AksRestoreHealth -ConfigPath $configPath -OutputDirectory $out -PollIntervalSeconds 20).attempts | Should -Be 2
        Should -Invoke Start-Sleep -ModuleName AksRestore -Times 1 -Exactly
    }

    It 'fails after the timeout when workloads stay unhealthy, and still disconnects' {
        $kube.PendingCalls = 1000

        { Test-AksRestoreHealth -ConfigPath $configPath -OutputDirectory $out -PollIntervalSeconds 20 } | Should -Throw '*not healthy after 1 minute*'
        # 1 minute / 20 s = 3 checks with 2 sleeps in between.
        Should -Invoke Start-Sleep -ModuleName AksRestore -Times 2 -Exactly
        Should -Invoke Disconnect-AksRestoreCluster -ModuleName AksRestore -Times 1 -Exactly
        (Get-Content (Join-Path $out 'verification.json') -Raw | ConvertFrom-Json).status | Should -Be 'Unhealthy'
    }

    It 'fails when a restored namespace is missing' {
        $kube.Namespaces.Remove('payments')

        { Test-AksRestoreHealth -ConfigPath $configPath -OutputDirectory $out -PollIntervalSeconds 20 } | Should -Throw '*payments*'
    }

    It 'skips without touching the cluster when verification is disabled' {
        $disabled = Write-TestConfigurationFile -Path (Join-Path $TestDrive 'off.json') -Set @{ 'kubernetes.verification.enabled' = $false }

        (Test-AksRestoreHealth -ConfigPath $disabled -OutputDirectory $out).status | Should -Be 'Skipped'
        Should -Invoke Connect-AksRestoreCluster -ModuleName AksRestore -Times 0 -Exactly
    }
}

Describe 'Initialize-AksRestorePrerequisite' {
    BeforeEach {
        Register-FakeCloud
        $script:configPath = Write-TestConfigurationFile -Path (Join-Path $TestDrive 'dr-uaenorth.json')
        $script:pipelinePrincipal = '00000000-0000-0000-0000-0000000000bb'
        $script:createFilter = { $Arguments[0] -eq 'role' -and $Arguments[1] -eq 'assignment' -and $Arguments[2] -eq 'create' }
    }

    It 'plans every change with -WhatIf and changes nothing' {
        $state.Bindings = @(Get-TestTrustedAccessBindingWithoutVault)

        $results = Initialize-AksRestorePrerequisite -ConfigPath $configPath -PipelinePrincipalId $pipelinePrincipal -WhatIf

        ($results | Where-Object Item -like 'Trusted access*').Action | Should -Be 'WouldCreate'
        @($results | Where-Object Item -like 'Custom role*').Action | Should -Be @('WouldCreate', 'WouldCreate')
        # 6 vault-tier restore roles + 3 pipeline roles (vault, cluster, Kubernetes data plane).
        @($results | Where-Object { $_.Item -notlike 'Trusted*' -and $_.Item -notlike 'Custom*' -and $_.Action -eq 'WouldCreate' }).Count | Should -Be 9
        Should -Invoke Invoke-AzCli -ModuleName AksRestore -Times 0 -Exactly -ParameterFilter $createFilter
        Should -Invoke Invoke-AzCli -ModuleName AksRestore -Times 0 -Exactly -ParameterFilter { $Arguments[0] -eq 'aks' -and $Arguments[2] -eq 'rolebinding' -and $Arguments[3] -eq 'create' }
        Should -Invoke Invoke-AzCli -ModuleName AksRestore -Times 0 -Exactly -ParameterFilter { $Arguments[0] -eq 'role' -and $Arguments[1] -eq 'definition' -and $Arguments[2] -in @('create', 'update') }
    }

    It 'creates missing assignments with retries for identity and role replication delays' {
        $results = Initialize-AksRestorePrerequisite -ConfigPath $configPath -Confirm:$false

        @($results | Where-Object Action -eq 'Created').Count | Should -Be 6
        Should -Invoke Invoke-AzCli -ModuleName AksRestore -Times 6 -Exactly -ParameterFilter { & $createFilter -and $MaxRetries -eq 6 -and $RetryOnPattern -contains 'PrincipalNotFound' }
    }

    It 'is idempotent: a second run against a configured environment changes nothing' {
        $cluster = Get-TestTargetCluster
        $planArguments = @{
            DataStore = 'VaultStore'; VaultPrincipalId = $state.Vault.identity.principalId; ClusterPrincipalId = (Get-AksClusterIdentityPrincipalId $cluster)
            ExtensionPrincipalId = (Get-AksBackupExtensionStatus $state.Extension).PrincipalId; TargetClusterId = (Get-TestTargetClusterId)
            StagingResourceGroupId = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-aks-restore-staging'
            StagingStorageAccountId = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-aks-restore-staging/providers/Microsoft.Storage/storageAccounts/staksrestore'
        }
        $state.RoleAssignments = @(Get-AksRestoreRoleAssignmentPlan @planArguments | ForEach-Object { [pscustomobject]@{ principalId = $_.PrincipalId; roleDefinitionName = $_.Role; scope = $_.Scope } })

        $results = Initialize-AksRestorePrerequisite -ConfigPath $configPath -Confirm:$false

        @($results | Where-Object Action -ne 'Exists').Count | Should -Be 0
        Should -Invoke Invoke-AzCli -ModuleName AksRestore -Times 0 -Exactly -ParameterFilter $createFilter
    }

    It 'derives operational-tier scopes from the backup instance and the source cluster extension' {
        $operational = Write-TestConfigurationFile -Path (Join-Path $TestDrive 'op.json') -DataStore OperationalStore

        $results = Initialize-AksRestorePrerequisite -ConfigPath $operational -WhatIf

        $results.Scope | Should -Contain '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-backup-prod'
        $results.Scope | Should -Contain '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-backup-prod/providers/Microsoft.Storage/storageAccounts/stbackupprod'
    }
}

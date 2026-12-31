Set-StrictMode -Version Latest

function Invoke-AksRestoreJob {
    <#
    .SYNOPSIS
        Restore stage: triggers the restore planned by Invoke-AksRestorePlan and waits for the job to finish.
    .DESCRIPTION
        Safety checks before anything changes:
          - the plan must be 'Ready', for the same target, and built from the same configuration (SHA-256);
          - the restore request must be byte-identical to the one the plan validated (SHA-256);
          - no other restore job may be running for the backup instance;
          - the target cluster must still be running and the request must still pass validate-for-restore.
        The trigger is called exactly once (it is not idempotent); only read calls are retried.
        Supports -WhatIf; interactive runs ask for confirmation (ConfirmImpact High).
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string] $ConfigPath,
        [Parameter(Mandatory)][string] $PlanDirectory,
        [Parameter(Mandatory)][string] $OutputDirectory,
        [string] $SchemaPath = (Get-AksRestoreDefaultPath -Kind Schema),
        [string] $KubeconfigPath = (Join-Path ([System.IO.Path]::GetTempPath()) "aks-restore-$PID.kubeconfig")
    )

    New-Item -ItemType Directory -Path $OutputDirectory -Force -WhatIf:$false | Out-Null
    Write-AksRestoreLog -Level Section 'Verifying the restore plan'
    $loaded = Read-AksRestoreConfiguration -Path $ConfigPath -SchemaPath $SchemaPath
    $config = $loaded.Configuration
    $planPath = Join-Path $PlanDirectory 'restore-plan.json'
    if (-not (Test-Path -LiteralPath $planPath)) { throw [System.IO.FileNotFoundException]::new("Restore plan '$planPath' was not found. Run the Plan stage first.") }
    $plan = Get-Content -LiteralPath $planPath -Raw | ConvertFrom-Json

    if ($plan.status -ne 'Ready') { throw [System.InvalidOperationException]::new("Restore plan status is '$($plan.status)'; only a Ready plan can be restored.") }
    if ($plan.target -ne $config.name) { throw [System.InvalidOperationException]::new("Restore plan is for target '$($plan.target)', not '$($config.name)'.") }
    if ($plan.configSha256 -ne $loaded.Sha256) { throw [System.InvalidOperationException]::new('The target configuration changed after the plan was created. Re-run the pipeline so the plan is rebuilt.') }
    $requestPath = Join-Path $PlanDirectory $plan.request.file
    if ((Get-FileSha256 $requestPath) -ne $plan.request.sha256) { throw [System.InvalidOperationException]::new("Restore request '$requestPath' does not match the SHA-256 recorded by the plan. Refusing to restore.") }
    $request = Get-Content -LiteralPath $requestPath -Raw | ConvertFrom-Json

    $recoveryPointId = [string]$plan.selection.recoveryPoint.id
    $requestIssues = @(Test-AksRestoreRequest -Request $request -RecoveryPointId $recoveryPointId -RestoreLocation $plan.restoreLocation -DataStore $config.sourceDataStore -TargetClusterId $config.targetClusterResourceId)
    if ($requestIssues.Count -gt 0) { throw [System.InvalidOperationException]::new('Restore request failed consistency checks: ' + (($requestIssues | ForEach-Object { $_.Message }) -join ' ')) }

    $vaultArguments = @(Get-AksRestoreVaultArgument $config)
    $secondaryArguments = @(Get-AksRestoreSecondaryRegionArgument $config)
    $target = ConvertFrom-ArmResourceId $config.targetClusterResourceId
    $targetNamespaces = @(Get-AksRestoreTargetNamespace $config.restore)

    Write-AksRestoreLog -Level Section 'Pre-restore checks'
    $jobs = @(Invoke-AzCli -Arguments (@('dataprotection', 'job', 'list') + $vaultArguments + $secondaryArguments) -MaxRetries 3)
    $active = @(Find-ActiveRestoreJob -Job $jobs -BackupInstanceName $config.backupInstanceName)
    if ($active.Count -gt 0) {
        throw [System.InvalidOperationException]::new("A restore job is already running for '$($config.backupInstanceName)': $((@($active | ForEach-Object { $_.name })) -join ', '). Wait for it to finish.")
    }
    $cluster = Get-AksManagedCluster -ClusterId $config.targetClusterResourceId
    $power = [string](Get-ObjectPropertyValue $cluster 'powerState.code' '')
    if ($power -ne 'Running') { throw [System.InvalidOperationException]::new("Target cluster '$($target.Name)' power state is '$power' (expected Running).") }
    Invoke-AzCli -Arguments (@('dataprotection', 'backup-instance', 'validate-for-restore', '--backup-instance-name', $config.backupInstanceName, '--restore-request-object', $requestPath) + $vaultArguments + $secondaryArguments) -MaxRetries 2 | Out-Null
    Write-AksRestoreLog "Re-validation passed for recovery point $recoveryPointId ($($plan.selection.label))."

    $kubernetesConnected = $false
    $cleanup = 'Not enabled'
    $result = $null
    try {
        if ($config.kubernetes.enabled -and $config.kubernetes.cleanupBeforeRestore) {
            Write-AksRestoreLog -Level Section 'Removing namespaces restored by the previous run'
            Connect-AksRestoreCluster -ClusterId $config.targetClusterResourceId -KubeconfigPath $KubeconfigPath -EntraIdEnabled (Test-AksClusterEntraIdEnabled $cluster) | Out-Null
            $kubernetesConnected = $true
            $cleanupResults = @(Remove-AksRestoredNamespace -Namespace $targetNamespaces -TargetName $config.name -Confirm:$false -WhatIf:$WhatIfPreference)
            $cleanup = (@($cleanupResults | ForEach-Object { "$($_.Namespace)=$($_.Action)" }) -join ', ')
        }

        $operation = "Restore recovery point $recoveryPointId ($($plan.selection.label), $($config.sourceDataStore)) from vault '$($config.backupVault.name)'"
        if (-not $PSCmdlet.ShouldProcess($target.Name, $operation)) {
            Write-AksRestoreLog 'WhatIf: the restore was not triggered.'
            return
        }

        Write-AksRestoreLog -Level Section 'Triggering the restore'
        $triggeredAt = [System.DateTimeOffset]::UtcNow
        # Not idempotent: never retried automatically.
        $trigger = Invoke-AzCli -Arguments (@('dataprotection', 'backup-instance', 'restore', 'trigger', '--backup-instance-name', $config.backupInstanceName, '--restore-request-object', $requestPath) + $vaultArguments + $secondaryArguments)
        $jobId = Get-DataProtectionJobId $trigger
        if (-not $jobId) {
            Write-AksRestoreLog -Level Warning 'The trigger response had no job ID; locating the restore job from the job list.'
            $recent = @(Find-ActiveRestoreJob -Job @(Invoke-AzCli -Arguments (@('dataprotection', 'job', 'list') + $vaultArguments + $secondaryArguments) -MaxRetries 3) -BackupInstanceName $config.backupInstanceName)
            $recent = @($recent | Where-Object { (ConvertTo-UtcDateTimeOffset (Get-ObjectPropertyValue $_ 'properties.startTime')) -ge $triggeredAt.AddMinutes(-5) })
            if ($recent.Count -ne 1) { throw [System.InvalidOperationException]::new("Restore was triggered but its job could not be identified ($($recent.Count) candidates). Check the vault's Backup jobs blade.") }
            $jobId = [string]$recent[0].name
        }
        Write-AksRestoreLog "Restore job $jobId started."
        Write-AdoOutputVariable -Name 'restoreJobId' -Value $jobId -IsOutput

        $maxPolls = [int][math]::Ceiling(($config.restoreJob.timeoutMinutes * 60) / $config.restoreJob.pollIntervalSeconds)
        $job = $null
        $state = $null
        $lastStatus = ''
        for ($poll = 1; $poll -le $maxPolls; $poll++) {
            $job = Invoke-AzCli -Arguments (@('dataprotection', 'job', 'show', '--job-id', $jobId) + $vaultArguments + $secondaryArguments) -MaxRetries 5
            $state = Get-AksRestoreJobState $job
            if ($state.Status -ne $lastStatus -or ($poll % 10) -eq 0) {
                $progress = if ($state.SubTasks.Count -gt 0) { ' [' + ($state.SubTasks -join '; ') + ']' } else { '' }
                Write-AksRestoreLog "Poll $poll/${maxPolls}: job $jobId is $($state.Status)$progress"
                $lastStatus = $state.Status
            }
            if ($state.IsTerminal) { break }
            Start-Sleep -Seconds $config.restoreJob.pollIntervalSeconds
        }

        $timedOut = -not $state.IsTerminal
        $outcome = if ($timedOut) { 'TimedOut' } else { $state.Outcome }
        $result = [ordered]@{
            target            = $config.name
            outcome           = $outcome
            jobId             = $jobId
            status            = $state.Status
            recoveryPointId   = $recoveryPointId
            recoveryPointTime = $plan.selection.recoveryPoint.time
            targetClusterName = $target.Name
            triggeredAtUtc    = $triggeredAt.ToString('o')
            startTime         = if ($state.StartTime) { $state.StartTime.ToString('o') } else { $null }
            endTime           = if ($state.EndTime) { $state.EndTime.ToString('o') } else { $null }
            duration          = $state.Duration
            cleanup           = $cleanup
            errors            = @($state.Errors)
            warnings          = @($state.Warnings)
            pipeline          = Get-AksRestorePipelineContext
        }
        Write-JsonFile -Path (Join-Path $OutputDirectory 'restore-job.json') -InputObject $job
        Write-JsonFile -Path (Join-Path $OutputDirectory 'restore-result.json') -InputObject $result
        $summaryPath = Join-Path $OutputDirectory 'summary.md'
        [System.IO.File]::WriteAllText($summaryPath, (Format-AksRestoreJobSummary ([pscustomobject]$result)), [System.Text.UTF8Encoding]::new($false))
        Write-AdoSummary -Path $summaryPath
        Write-AdoOutputVariable -Name 'restoreOutcome' -Value $outcome -IsOutput

        if ($timedOut) {
            throw [System.TimeoutException]::new("Restore job $jobId did not finish within $($config.restoreJob.timeoutMinutes) minutes (last status '$($state.Status)'). The job keeps running in Azure Backup - check the vault before re-running.")
        }
        if ($outcome -eq 'Failed') {
            throw [System.InvalidOperationException]::new("Restore job $jobId ended with status '$($state.Status)': " + ($state.Errors -join ' | '))
        }

        if ($config.kubernetes.enabled) {
            Write-AksRestoreLog -Level Section 'Labelling restored namespaces (ownership for future cleanup)'
            if (-not $kubernetesConnected) {
                Connect-AksRestoreCluster -ClusterId $config.targetClusterResourceId -KubeconfigPath $KubeconfigPath -EntraIdEnabled (Test-AksClusterEntraIdEnabled $cluster) | Out-Null
                $kubernetesConnected = $true
            }
            Set-AksRestoreNamespaceLabel -Namespace $targetNamespaces -TargetName $config.name -RecoveryPointId $recoveryPointId -RestoredAt ([System.DateTimeOffset]::UtcNow.ToString('yyyyMMddTHHmmssZ')) -RunName ([string]$env:BUILD_BUILDNUMBER) -Confirm:$false | Out-Null
        }

        if ($outcome -eq 'SucceededWithIssues') {
            foreach ($warning in $state.Warnings) { Write-AksRestoreLog -Level Warning $warning }
            if ($config.restoreJob.failOnWarnings) {
                throw [System.InvalidOperationException]::new("Restore job $jobId completed with warnings and restoreJob.failOnWarnings is true.")
            }
            Write-AdoTaskResult -Result SucceededWithIssues -Message "Restore job $jobId completed with warnings."
        }
        Write-AksRestoreLog "Restore job $jobId finished: $($state.Status)."
    }
    finally {
        if ($kubernetesConnected) { Disconnect-AksRestoreCluster -KubeconfigPath $KubeconfigPath }
    }
    return [pscustomobject]$result
}

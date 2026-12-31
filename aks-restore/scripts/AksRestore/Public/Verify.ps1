Set-StrictMode -Version Latest

function Test-AksRestoreHealth {
    <#
    .SYNOPSIS
        Verify stage: waits until every restored namespace is Active, its Deployments/StatefulSets are ready
        and (optionally) its PVCs are Bound. Fails when the namespaces are not healthy within the timeout.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string] $ConfigPath,
        [Parameter(Mandatory)][string] $OutputDirectory,
        [string] $SchemaPath = (Get-AksRestoreDefaultPath -Kind Schema),
        [string] $KubeconfigPath = (Join-Path ([System.IO.Path]::GetTempPath()) "aks-restore-verify-$PID.kubeconfig"),
        [ValidateRange(5, 300)][int] $PollIntervalSeconds = 20
    )

    New-Item -ItemType Directory -Path $OutputDirectory -Force -WhatIf:$false | Out-Null
    $config = (Read-AksRestoreConfiguration -Path $ConfigPath -SchemaPath $SchemaPath).Configuration
    $verification = $config.kubernetes.verification
    $report = [ordered]@{ target = $config.name; status = 'Skipped'; attempts = 0; checkedAtUtc = [System.DateTimeOffset]::UtcNow.ToString('o'); namespaces = @() }

    if (-not $config.kubernetes.enabled -or -not $verification.enabled) {
        Write-AksRestoreLog 'Post-restore verification is disabled for this target (kubernetes.enabled / kubernetes.verification.enabled).'
        Write-JsonFile -Path (Join-Path $OutputDirectory 'verification.json') -InputObject $report
        return [pscustomobject]$report
    }

    $requirePvcBound = $verification.requirePvcBound -and $config.restore.persistentVolumeRestoreMode -eq 'RestoreWithVolumeData'
    $namespaces = @(Get-AksRestoreTargetNamespace $config.restore)
    $maxAttempts = [int][math]::Max(1, [math]::Ceiling(($verification.timeoutMinutes * 60) / $PollIntervalSeconds))
    $cluster = Get-AksManagedCluster -ClusterId $config.targetClusterResourceId

    Write-AksRestoreLog -Level Section "Verifying $($namespaces.Count) restored namespace(s) for up to $($verification.timeoutMinutes) minute(s)"
    Connect-AksRestoreCluster -ClusterId $config.targetClusterResourceId -KubeconfigPath $KubeconfigPath -EntraIdEnabled (Test-AksClusterEntraIdEnabled $cluster) | Out-Null
    try {
        $health = @()
        for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
            $health = @(foreach ($namespace in $namespaces) {
                    $namespaceObject = Invoke-Kubectl -Arguments @('get', 'namespace', $namespace) -AsJson -AllowNotFound
                    $resources = if ($null -ne $namespaceObject) {
                        Invoke-Kubectl -Arguments @('get', 'deployments.apps,statefulsets.apps,persistentvolumeclaims', '--namespace', $namespace) -AsJson
                    }
                    Get-NamespaceHealth -Namespace $namespace -NamespaceObject $namespaceObject -ResourceList $resources -RequirePvcBound $requirePvcBound
                })
            $report.attempts = $attempt
            $pending = @($health | Where-Object { -not $_.Healthy })
            if ($pending.Count -eq 0) { break }
            $detail = @($pending | ForEach-Object {
                    if (-not $_.Exists) { "$($_.Namespace): missing" }
                    else { "$($_.Namespace): " + ((@($_.Unhealthy | ForEach-Object { "$($_.Kind)/$($_.Name) $($_.Detail)" })) -join ', ') }
                }) -join ' | '
            Write-AksRestoreLog "Check $attempt/${maxAttempts}: waiting for $detail"
            if ($attempt -lt $maxAttempts) { Start-Sleep -Seconds $PollIntervalSeconds }
        }

        foreach ($item in @($health | Where-Object { $_.Healthy -and -not $_.HasWorkloads })) {
            Write-AksRestoreLog -Level Warning "Namespace '$($item.Namespace)' was restored but contains no Deployments or StatefulSets."
        }
        $healthy = @($health | Where-Object { -not $_.Healthy }).Count -eq 0
        $report.status = if ($healthy) { 'Healthy' } else { 'Unhealthy' }
        $report.checkedAtUtc = [System.DateTimeOffset]::UtcNow.ToString('o')
        $report.namespaces = $health

        Write-JsonFile -Path (Join-Path $OutputDirectory 'verification.json') -InputObject $report
        $summaryPath = Join-Path $OutputDirectory 'summary.md'
        [System.IO.File]::WriteAllText($summaryPath, (Format-AksRestoreHealthSummary ([pscustomobject]$report)), [System.Text.UTF8Encoding]::new($false))
        Write-AdoSummary -Path $summaryPath

        if (-not $healthy) {
            throw [System.InvalidOperationException]::new("Restored workloads are not healthy after $($verification.timeoutMinutes) minute(s): " + ((@($health | Where-Object { -not $_.Healthy } | ForEach-Object { $_.Namespace })) -join ', '))
        }
        Write-AksRestoreLog "All $($namespaces.Count) restored namespace(s) are healthy."
    }
    finally {
        Disconnect-AksRestoreCluster -KubeconfigPath $KubeconfigPath
    }
    return [pscustomobject]$report
}

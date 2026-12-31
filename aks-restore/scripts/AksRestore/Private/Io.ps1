# I/O wrappers for aks-restore: Azure CLI, kubectl/kubelogin, Azure Pipelines logging and files.
# Every native call checks its exit code; retries are opt-in and only used for idempotent reads.

Set-StrictMode -Version Latest

function Test-AzurePipelinesRun {
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    return $env:TF_BUILD -eq 'True'
}

function Write-AksRestoreLog {
    <#
    .SYNOPSIS
        Writes a message as an Azure Pipelines logging command when running in a pipeline, plain text otherwise.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)][AllowEmptyString()][string] $Message,
        [ValidateSet('Info', 'Section', 'Warning', 'Error', 'Debug')][string] $Level = 'Info'
    )

    if (Test-AzurePipelinesRun) {
        switch ($Level) {
            'Section' { Write-Host "##[section]$Message" }
            'Warning' { Write-Host (Format-AdoLoggingCommand -Command 'task.logissue' -Property @{ type = 'warning' } -Message $Message) }
            'Error' { Write-Host (Format-AdoLoggingCommand -Command 'task.logissue' -Property @{ type = 'error' } -Message $Message) }
            'Debug' { if ($env:SYSTEM_DEBUG -eq 'true') { Write-Host "##[debug]$Message" } }
            default { Write-Host $Message }
        }
        return
    }

    switch ($Level) {
        'Section' { Write-Host "== $Message ==" -ForegroundColor Cyan }
        'Warning' { Write-Warning $Message }
        'Error' { Write-Host "ERROR: $Message" -ForegroundColor Red }
        'Debug' { Write-Verbose $Message }
        default { Write-Host $Message }
    }
}

function Write-AdoOutputVariable {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidatePattern('^[A-Za-z_][A-Za-z0-9_.]*$')][string] $Name,
        [Parameter(Mandatory)][AllowEmptyString()][string] $Value,
        [switch] $IsOutput
    )

    if (-not (Test-AzurePipelinesRun)) {
        Write-Verbose "[local] $Name=$Value"
        return
    }
    $properties = [ordered]@{ variable = $Name }
    if ($IsOutput) { $properties.isOutput = 'true' }
    Write-Host (Format-AdoLoggingCommand -Command 'task.setvariable' -Property $properties -Message $Value)
}

function Write-AdoSummary {
    <#
    .SYNOPSIS
        Attaches a markdown file to the run's Extensions/summary tab.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string] $Path)

    if (Test-AzurePipelinesRun) {
        $fullPath = (Resolve-Path -LiteralPath $Path).ProviderPath
        Write-Host (Format-AdoLoggingCommand -Command 'task.uploadsummary' -Message $fullPath)
    }
}

function Write-AdoTaskResult {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('Succeeded', 'SucceededWithIssues', 'Failed')][string] $Result,
        [AllowEmptyString()][string] $Message = ''
    )

    if (Test-AzurePipelinesRun) {
        Write-Host (Format-AdoLoggingCommand -Command 'task.complete' -Property @{ result = $Result } -Message $Message)
    }
}

function Write-JsonFile {
    <#
    .SYNOPSIS
        Writes an object as UTF-8 (no BOM) JSON; the Azure CLI reads these files via --restore-request-object.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $Path,
        [Parameter(Mandatory)][AllowNull()][object] $InputObject,
        [ValidateRange(2, 100)][int] $Depth = 50
    )

    $directory = Split-Path -Path $Path -Parent
    if ($directory -and -not (Test-Path -LiteralPath $directory)) { New-Item -ItemType Directory -Path $directory -Force -WhatIf:$false | Out-Null }
    $json = ConvertTo-Json -InputObject $InputObject -Depth $Depth
    [System.IO.File]::WriteAllText($Path, $json + "`n", [System.Text.UTF8Encoding]::new($false))
}

function Get-FileSha256 {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory, Position = 0)][string] $Path)

    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Invoke-NativeCommand {
    <#
    .SYNOPSIS
        Runs a native executable, capturing stdout and stderr separately. Never throws on a non-zero exit code;
        callers decide. Arguments are passed as an array (no shell interpolation).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string] $FilePath,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]] $ArgumentList
    )

    $errorFile = [System.IO.Path]::GetTempFileName()
    try {
        # Exit codes are inspected by the caller; never let PowerShell turn them into exceptions.
        $PSNativeCommandUseErrorActionPreference = $false
        # '2>' is implemented with Out-File, which honours -WhatIf and would silently drop stderr during dry runs.
        # Callers decide (via ShouldProcess) whether a command may run; capturing its output is always allowed.
        $WhatIfPreference = $false
        $stdout = & $FilePath @ArgumentList 2> $errorFile
        $exitCode = $LASTEXITCODE
        $stderr = [System.IO.File]::ReadAllText($errorFile)
    }
    finally {
        Remove-Item -LiteralPath $errorFile -Force -ErrorAction SilentlyContinue -WhatIf:$false
    }

    [pscustomobject]@{
        ExitCode = $exitCode
        StdOut   = (@($stdout) -join "`n").Trim()
        StdErr   = $stderr.Trim()
    }
}

function Invoke-AzCli {
    <#
    .SYNOPSIS
        Runs an Azure CLI command, checks the exit code and parses JSON output.
    .DESCRIPTION
        - JSON arrays are returned as a single array object (empty JSON arrays stay empty, never $null).
        - -AllowNotFound returns $null for ResourceNotFound/404 instead of throwing.
        - -MaxRetries retries transient failures (throttling, 5xx, network) with exponential backoff.
          Only use it for idempotent operations - never for restore trigger.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)][string[]] $Arguments,
        [ValidateSet('json', 'none', 'tsv')][string] $Output = 'json',
        [switch] $AllowNotFound,
        [ValidateRange(0, 10)][int] $MaxRetries = 0,
        [ValidateRange(1, 300)][int] $RetryDelaySeconds = 10,
        [AllowEmptyCollection()][string[]] $RetryOnPattern = @()
    )

    $fullArguments = @($Arguments) + @('--output', $Output, '--only-show-errors')
    $commandText = 'az ' + (@($Arguments | Select-Object -First 3) -join ' ')
    for ($attempt = 1; ; $attempt++) {
        Write-AksRestoreLog -Level Debug "Running: az $($Arguments -join ' ')"
        $result = Invoke-NativeCommand -FilePath 'az' -ArgumentList $fullArguments
        if ($result.ExitCode -eq 0) {
            if ($Output -ne 'json') { return $result.StdOut }
            if ([string]::IsNullOrWhiteSpace($result.StdOut)) { return }
            # JSON arrays are emitted element by element; wrap calls that return lists in @().
            ConvertFrom-Json -InputObject $result.StdOut -Depth 100
            return
        }

        if ($AllowNotFound -and (Test-AzNotFoundError $result.StdErr)) { return }
        if ($attempt -le $MaxRetries -and (Test-TransientAzError $result.StdErr -AdditionalPattern $RetryOnPattern)) {
            $delay = [int][math]::Min(300, $RetryDelaySeconds * [math]::Pow(2, $attempt - 1))
            Write-AksRestoreLog -Level Warning "$commandText failed with a transient error (attempt $attempt of $($MaxRetries + 1)); retrying in $delay s. $($result.StdErr)"
            Start-Sleep -Seconds $delay
            continue
        }
        throw [System.InvalidOperationException]::new("$commandText failed (exit code $($result.ExitCode)): $($result.StdErr)")
    }
}

function Invoke-Kubectl {
    <#
    .SYNOPSIS
        Runs kubectl against $env:KUBECONFIG with a request timeout, exit-code checks and transient retries.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)][string[]] $Arguments,
        [switch] $AsJson,
        [switch] $AllowNotFound,
        [ValidateRange(0, 10)][int] $MaxRetries = 2,
        [ValidateRange(1, 120)][int] $RetryDelaySeconds = 10,
        # Per-request timeout; pass '' for long waits (for example 'delete --wait') bounded by their own --timeout.
        [AllowEmptyString()][string] $RequestTimeout = '60s'
    )

    $fullArguments = @($Arguments)
    if ($RequestTimeout) { $fullArguments += "--request-timeout=$RequestTimeout" }
    if ($AsJson) { $fullArguments += @('--output', 'json') }
    $commandText = 'kubectl ' + (@($Arguments | Select-Object -First 3) -join ' ')
    for ($attempt = 1; ; $attempt++) {
        Write-AksRestoreLog -Level Debug "Running: kubectl $($Arguments -join ' ')"
        $result = Invoke-NativeCommand -FilePath 'kubectl' -ArgumentList $fullArguments
        if ($result.ExitCode -eq 0) {
            if (-not $AsJson) { return $result.StdOut }
            if ([string]::IsNullOrWhiteSpace($result.StdOut)) { return }
            ConvertFrom-Json -InputObject $result.StdOut -Depth 100
            return
        }
        if ($AllowNotFound -and $result.StdErr -match '(NotFound|not found)') { return }
        if ($attempt -le $MaxRetries -and (Test-TransientKubectlError $result.StdErr)) {
            $delay = $RetryDelaySeconds * $attempt
            Write-AksRestoreLog -Level Warning "$commandText failed with a transient error (attempt $attempt of $($MaxRetries + 1)); retrying in $delay s. $($result.StdErr)"
            Start-Sleep -Seconds $delay
            continue
        }
        throw [System.InvalidOperationException]::new("$commandText failed (exit code $($result.ExitCode)): $($result.StdErr)")
    }
}

function Connect-AksRestoreCluster {
    <#
    .SYNOPSIS
        Writes a job-scoped kubeconfig for the target cluster (user credentials, never admin) and points
        $env:KUBECONFIG at it. Entra ID clusters are converted to kubelogin's azurecli mode, which reuses the
        pipeline's workload identity federation login - no secrets are stored.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string] $ClusterId,
        [Parameter(Mandatory)][string] $KubeconfigPath,
        [bool] $EntraIdEnabled = $true
    )

    $cluster = ConvertFrom-ArmResourceId $ClusterId
    $directory = Split-Path -Path $KubeconfigPath -Parent
    if ($directory -and -not (Test-Path -LiteralPath $directory)) { New-Item -ItemType Directory -Path $directory -Force -WhatIf:$false | Out-Null }

    Invoke-AzCli -Arguments @('aks', 'get-credentials', '--resource-group', $cluster.ResourceGroup, '--name', $cluster.Name, '--subscription', $cluster.SubscriptionId, '--file', $KubeconfigPath, '--overwrite-existing') -Output none -MaxRetries 2 | Out-Null
    if ($EntraIdEnabled) {
        $conversion = Invoke-NativeCommand -FilePath 'kubelogin' -ArgumentList @('convert-kubeconfig', '--login', 'azurecli', '--kubeconfig', $KubeconfigPath)
        if ($conversion.ExitCode -ne 0) { throw [System.InvalidOperationException]::new("kubelogin convert-kubeconfig failed (exit code $($conversion.ExitCode)): $($conversion.StdErr)") }
    }
    $env:KUBECONFIG = $KubeconfigPath
    return $KubeconfigPath
}

function Disconnect-AksRestoreCluster {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string] $KubeconfigPath)

    if ($KubeconfigPath -and (Test-Path -LiteralPath $KubeconfigPath)) { Remove-Item -LiteralPath $KubeconfigPath -Force -WhatIf:$false }
    Remove-Item -Path 'Env:KUBECONFIG' -ErrorAction SilentlyContinue -WhatIf:$false
}

#Requires -Version 7.4
<#
.SYNOPSIS
    Plan stage: selects the recovery point (n-1 by default) and validates the restore. Read-only.
.DESCRIPTION
    Writes restore-plan.json, restore-config.json, restore-request.json and summary.md to -OutputDirectory.
    In Azure Pipelines the user-selectable values arrive through AKSRESTORE_RECOVERY_POINT and
    AKSRESTORE_RECOVERY_POINT_ID environment variables (never through inline script arguments).
.EXAMPLE
    ./scripts/Invoke-AksRestorePlan.ps1 -ConfigPath config/targets/dr-uaenorth.json -OutputDirectory out/plan
.EXAMPLE
    ./scripts/Invoke-AksRestorePlan.ps1 -ConfigPath config/targets/dr-uaenorth.json -OutputDirectory out/plan -RecoveryPointSelection n
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $ConfigPath,
    [Parameter(Mandatory)][string] $OutputDirectory,
    [string] $RecoveryPointSelection = $(if ($env:AKSRESTORE_RECOVERY_POINT) { $env:AKSRESTORE_RECOVERY_POINT } else { 'config' }),
    [string] $RecoveryPointId = $(if ($env:AKSRESTORE_RECOVERY_POINT_ID) { $env:AKSRESTORE_RECOVERY_POINT_ID } else { 'auto' }),
    [switch] $SkipValidation
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AksRestore/AksRestore.psd1') -Force

try {
    Invoke-AksRestorePlan -ConfigPath $ConfigPath -OutputDirectory $OutputDirectory -RecoveryPointSelection $RecoveryPointSelection -RecoveryPointId $RecoveryPointId -SkipValidation:$SkipValidation | Out-Null
    exit 0
}
catch {
    Write-AksRestoreLog -Level Error $_.Exception.Message
    exit 1
}

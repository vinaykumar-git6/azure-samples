#Requires -Version 7.4
<#
.SYNOPSIS
    Restore stage: triggers the restore described by a Ready plan and waits for the Azure Backup job.
.DESCRIPTION
    Interactive runs ask for confirmation. -DryRun runs every pre-restore check (plan integrity, overlapping
    jobs, cluster state, re-validation, cleanup ownership) without changing anything.
.EXAMPLE
    ./scripts/Invoke-AksRestore.ps1 -ConfigPath config/targets/dr-uaenorth.json -PlanDirectory out/plan -OutputDirectory out/restore -DryRun
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $ConfigPath,
    [Parameter(Mandatory)][string] $PlanDirectory,
    [Parameter(Mandatory)][string] $OutputDirectory,
    [string] $KubeconfigPath,
    # Pipeline runs pass -Force: the Azure Pipelines environment checks are the approval.
    [switch] $Force,
    [switch] $DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AksRestore/AksRestore.psd1') -Force

$arguments = @{
    ConfigPath      = $ConfigPath
    PlanDirectory   = $PlanDirectory
    OutputDirectory = $OutputDirectory
    WhatIf          = [bool]$DryRun
}
if ($KubeconfigPath) { $arguments.KubeconfigPath = $KubeconfigPath }
if ($Force) { $arguments.Confirm = $false }

try {
    Invoke-AksRestoreJob @arguments | Out-Null
    exit 0
}
catch {
    Write-AksRestoreLog -Level Error $_.Exception.Message
    exit 1
}

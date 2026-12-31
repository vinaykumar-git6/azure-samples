#Requires -Version 7.4
<#
.SYNOPSIS
    One-time, idempotent prerequisite setup for a restore target (run by an administrator, not the pipeline).
.DESCRIPTION
    Creates the trusted access binding, the role assignments Azure Backup needs for the restore and, with
    -PipelinePrincipalId, the least-privilege custom roles and assignments for the pipeline identity.
    Always run with -DryRun first and review the planned changes.
.EXAMPLE
    ./scripts/Initialize-AksRestorePrerequisites.ps1 -ConfigPath config/targets/dr-uaenorth.json -PipelinePrincipalId <object-id> -DryRun
.EXAMPLE
    ./scripts/Initialize-AksRestorePrerequisites.ps1 -ConfigPath config/targets/dr-uaenorth.json -PipelinePrincipalId <object-id>
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $ConfigPath,
    # Object (principal) ID of the identity behind the Azure Resource Manager service connection.
    [string] $PipelinePrincipalId = '',
    # OperationalStore only: backup storage account ID when the source cluster no longer exists.
    [string] $BackupStorageAccountId = '',
    [switch] $SkipCustomRoleDefinition,
    [switch] $DryRun,
    [switch] $Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AksRestore/AksRestore.psd1') -Force

$arguments = @{
    ConfigPath               = $ConfigPath
    PipelinePrincipalId      = $PipelinePrincipalId
    BackupStorageAccountId   = $BackupStorageAccountId
    SkipCustomRoleDefinition = $SkipCustomRoleDefinition
    WhatIf                   = [bool]$DryRun
}
if ($Force) { $arguments.Confirm = $false }

try {
    Initialize-AksRestorePrerequisite @arguments | Format-Table -Property Action, Item, Scope -AutoSize -Wrap | Out-String -Width 250 | Write-Host
    exit 0
}
catch {
    Write-AksRestoreLog -Level Error $_.Exception.Message
    exit 1
}

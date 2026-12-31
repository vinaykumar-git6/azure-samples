#Requires -Version 7.4
<#
.SYNOPSIS
    Verify stage: waits for the restored namespaces to become healthy (namespace Active, workloads ready, PVCs Bound).
.EXAMPLE
    ./scripts/Test-AksRestoreHealth.ps1 -ConfigPath config/targets/dr-uaenorth.json -OutputDirectory out/verify
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $ConfigPath,
    [Parameter(Mandatory)][string] $OutputDirectory,
    [string] $KubeconfigPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AksRestore/AksRestore.psd1') -Force

$arguments = @{ ConfigPath = $ConfigPath; OutputDirectory = $OutputDirectory }
if ($KubeconfigPath) { $arguments.KubeconfigPath = $KubeconfigPath }

try {
    Test-AksRestoreHealth @arguments | Out-Null
    exit 0
}
catch {
    Write-AksRestoreLog -Level Error $_.Exception.Message
    exit 1
}

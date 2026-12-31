#Requires -Version 7.4
<#
.SYNOPSIS
    Prepares the PowerShell modules CI needs: verifies the preinstalled Pester/PSScriptAnalyzer versions and
    downloads the pinned extra modules, rejecting any whose content digest differs from scripts/tooling/pins.psd1.
#>
[CmdletBinding()]
param(
    [string] $PinsPath = (Join-Path $PSScriptRoot 'pins.psd1'),
    [string] $Destination = $(if ($env:AGENT_TEMPDIRECTORY) { Join-Path $env:AGENT_TEMPDIRECTORY 'psmodules' } else { Join-Path ([System.IO.Path]::GetTempPath()) 'aks-restore-psmodules' })
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Tooling.psm1') -Force

$pins = Read-ToolPin -Path $PinsPath

foreach ($module in $pins.PreinstalledModules) {
    $available = Get-Module -ListAvailable -Name $module.Name | Sort-Object -Property Version -Descending | Select-Object -First 1
    if ($null -eq $available -or $available.Version -lt [version]$module.MinimumVersion) {
        throw "$($module.Name) $($module.MinimumVersion)+ is required (found '$($available.Version)'). Use the Microsoft-hosted ubuntu-24.04 image or preinstall it on the agent."
    }
    Write-Host "Using preinstalled $($module.Name) $($available.Version)"
}

New-Item -ItemType Directory -Path $Destination -Force | Out-Null
foreach ($module in $pins.PowerShellModules) {
    $moduleBase = Join-Path (Join-Path $Destination $module.Name) $module.Version
    if (-not (Test-Path -LiteralPath $moduleBase) -or (Get-DirectoryContentDigest $moduleBase) -ne $module.ContentSha256) {
        if (Test-Path -LiteralPath $moduleBase) { Remove-Item -LiteralPath $moduleBase -Recurse -Force }
        Save-PSResource -Name $module.Name -Version $module.Version -Repository PSGallery -TrustRepository -Path $Destination -SkipDependencyCheck
    }
    $digest = Get-DirectoryContentDigest $moduleBase
    if ($digest -ne $module.ContentSha256) {
        Remove-Item -LiteralPath $moduleBase -Recurse -Force
        throw "Content digest mismatch for $($module.Name) $($module.Version): expected $($module.ContentSha256), got $digest. The module was rejected."
    }
    Write-Host "Verified $($module.Name) $($module.Version) (content sha256 $digest)"
}

$resolved = (Resolve-Path -LiteralPath $Destination).ProviderPath
Set-PipelineVariable -Name 'PSModulePath' -Value ($resolved + [System.IO.Path]::PathSeparator + $env:PSModulePath)

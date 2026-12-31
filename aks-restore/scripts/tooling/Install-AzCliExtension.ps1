#Requires -Version 7.4
<#
.SYNOPSIS
    Installs the pinned Azure CLI extensions (SHA-256 verified wheels) into an isolated extension directory.
.DESCRIPTION
    Idempotent: an extension already installed at the pinned version is left alone. Exports
    AZURE_EXTENSION_DIR (and disables dynamic extension installs) for the following pipeline steps.
#>
[CmdletBinding()]
param(
    [string] $PinsPath = (Join-Path $PSScriptRoot 'pins.psd1'),
    [string] $ExtensionDirectory = $(if ($env:AGENT_TEMPDIRECTORY) { Join-Path $env:AGENT_TEMPDIRECTORY 'azext' } else { Join-Path ([System.IO.Path]::GetTempPath()) 'aks-restore-azext' }),
    [string] $DownloadDirectory = $(if ($env:AGENT_TEMPDIRECTORY) { Join-Path $env:AGENT_TEMPDIRECTORY 'downloads' } else { Join-Path ([System.IO.Path]::GetTempPath()) 'aks-restore-downloads' })
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Tooling.psm1') -Force

$pins = Read-ToolPin -Path $PinsPath

$azVersionJson = az version --output json
if ($LASTEXITCODE -ne 0) { throw 'Azure CLI (az) is not available on this agent.' }
$azVersion = [version](($azVersionJson | ConvertFrom-Json).'azure-cli')
if ($azVersion -lt [version]$pins.AzureCliMinVersion) {
    throw "Azure CLI $azVersion is older than the required $($pins.AzureCliMinVersion)."
}
Write-Host "Azure CLI $azVersion"

New-Item -ItemType Directory -Path $ExtensionDirectory -Force | Out-Null
Set-PipelineVariable -Name 'AZURE_EXTENSION_DIR' -Value (Resolve-Path -LiteralPath $ExtensionDirectory).ProviderPath
Set-PipelineVariable -Name 'AZURE_EXTENSION_USE_DYNAMIC_INSTALL' -Value 'no'

foreach ($extension in $pins.AzCliExtensions) {
    # Filter in PowerShell: JMESPath with '|' or '[' is mangled by az.cmd on Windows workstations.
    $listJson = az extension list --output json
    if ($LASTEXITCODE -ne 0) { throw "az extension list failed (exit code $LASTEXITCODE)." }
    $installed = @(($listJson | Out-String) | ConvertFrom-Json) | Where-Object { $_.name -eq $extension.Name } | ForEach-Object { [string]$_.version } | Select-Object -First 1
    if ($installed -eq $extension.Version) {
        Write-Host "Extension $($extension.Name) $($extension.Version) already installed."
        continue
    }

    $wheel = Join-Path $DownloadDirectory ([System.IO.Path]::GetFileName(([uri]$extension.Url).AbsolutePath))
    Save-VerifiedDownload -Url $extension.Url -ExpectedSha256 $extension.Sha256 -Destination $wheel | Out-Null
    Write-Host "Verified $([System.IO.Path]::GetFileName($wheel)) (sha256 $($extension.Sha256))"

    if ($installed) {
        az extension remove --name $extension.Name --only-show-errors
        if ($LASTEXITCODE -ne 0) { throw "Removing $($extension.Name) $installed failed (exit code $LASTEXITCODE)." }
    }
    az extension add --source $wheel --yes --only-show-errors
    if ($LASTEXITCODE -ne 0) { throw "Installing $($extension.Name) $($extension.Version) failed (exit code $LASTEXITCODE)." }

    $actual = az extension show --name $extension.Name --query version --output tsv
    if ($LASTEXITCODE -ne 0 -or $actual -ne $extension.Version) { throw "Expected $($extension.Name) $($extension.Version) after install, found '$actual'." }
    Write-Host "Installed Azure CLI extension $($extension.Name) $actual into $ExtensionDirectory"
}

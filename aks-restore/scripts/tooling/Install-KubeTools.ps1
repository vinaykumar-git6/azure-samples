#Requires -Version 7.4
<#
.SYNOPSIS
    Installs the pinned kubectl and kubelogin (SHA-256 verified) into a job-scoped directory and adds it to PATH.
.DESCRIPTION
    Idempotent: verified downloads are cached and reused. Only linux-amd64 pins are maintained because the
    pipelines run on Linux agents; add pins for other platforms before using them.
#>
[CmdletBinding()]
param(
    [string] $PinsPath = (Join-Path $PSScriptRoot 'pins.psd1'),
    [string] $Destination = $(if ($env:AGENT_TEMPDIRECTORY) { Join-Path $env:AGENT_TEMPDIRECTORY 'kubetools' } else { Join-Path ([System.IO.Path]::GetTempPath()) 'aks-restore-kubetools' }),
    # Optional target configuration: nothing is installed when its kubernetes.enabled is false.
    [string] $ConfigPath = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Tooling.psm1') -Force

if ($ConfigPath) {
    $kubernetes = (Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json).PSObject.Properties['kubernetes']
    $enabled = ($kubernetes -and $kubernetes.Value.PSObject.Properties['enabled']) ? [bool]$kubernetes.Value.enabled : $true
    if (-not $enabled) {
        Write-Host "kubernetes.enabled is false in $ConfigPath - kubectl/kubelogin are not needed."
        return
    }
}

$pins = Read-ToolPin -Path $PinsPath
$architecture = [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture
if (-not $IsLinux -or $architecture -ne [System.Runtime.InteropServices.Architecture]::X64) {
    throw "Pinned tools are '$($pins.Platform)' but this agent is $([System.Runtime.InteropServices.RuntimeInformation]::OSDescription) ($architecture)."
}

$downloads = Join-Path $Destination '.downloads'
New-Item -ItemType Directory -Path $downloads -Force | Out-Null
$executableMode = [System.IO.UnixFileMode]'UserRead, UserWrite, UserExecute, GroupRead, GroupExecute, OtherRead, OtherExecute'

foreach ($tool in $pins.Tools) {
    $artifact = Join-Path $downloads ([System.IO.Path]::GetFileName(([uri]$tool.Url).AbsolutePath))
    Save-VerifiedDownload -Url $tool.Url -ExpectedSha256 $tool.Sha256 -Destination $artifact | Out-Null
    $binary = Join-Path $Destination $tool.Name
    if ($tool.ArchiveEntry) {
        Expand-ArchiveEntry -ArchivePath $artifact -EntryPath $tool.ArchiveEntry -Destination $binary | Out-Null
    }
    else {
        Copy-Item -LiteralPath $artifact -Destination $binary -Force
    }
    [System.IO.File]::SetUnixFileMode($binary, $executableMode)
    Write-Host "Installed $($tool.Name) $($tool.Version) (sha256 $($tool.Sha256))"
}

Add-ToolPath -Directory $Destination
& (Join-Path $Destination 'kubectl') version --client=true --output=yaml
if ($LASTEXITCODE -ne 0) { throw "kubectl failed to run (exit code $LASTEXITCODE)." }
& (Join-Path $Destination 'kubelogin') --version
if ($LASTEXITCODE -ne 0) { throw "kubelogin failed to run (exit code $LASTEXITCODE)." }

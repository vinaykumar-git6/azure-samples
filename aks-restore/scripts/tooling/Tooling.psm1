# Supply-chain helpers: every download is pinned by SHA-256 and verified before use.
# Independent of the AksRestore module so CI and tool setup can run before anything else is trusted.

Set-StrictMode -Version Latest

function Test-Sha256Format {
    <#
    .SYNOPSIS
        True when the value is a 64-character hexadecimal SHA-256 digest.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Position = 0)][AllowNull()][AllowEmptyString()][string] $Value)

    return [bool]($Value -match '^[0-9a-fA-F]{64}$')
}

function Assert-FileSha256 {
    <#
    .SYNOPSIS
        Throws (and deletes the file) when its SHA-256 differs from the pinned value.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $Path,
        [Parameter(Mandatory)][string] $ExpectedSha256,
        [switch] $KeepOnMismatch
    )

    if (-not (Test-Sha256Format $ExpectedSha256)) { throw [System.ArgumentException]::new("'$ExpectedSha256' is not a SHA-256 digest.") }
    $actual = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
    if (-not $actual.Equals($ExpectedSha256, [System.StringComparison]::OrdinalIgnoreCase)) {
        if (-not $KeepOnMismatch) { Remove-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue }
        throw [System.Security.SecurityException]::new("SHA-256 mismatch for '$Path': expected $($ExpectedSha256.ToLowerInvariant()), got $($actual.ToLowerInvariant()). The file was rejected.")
    }
}

function Save-VerifiedDownload {
    <#
    .SYNOPSIS
        Downloads a file to a temporary name, verifies its SHA-256, then moves it into place.
        Idempotent: an existing file with the pinned digest is reused without downloading.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][ValidatePattern('^https://')][string] $Url,
        [Parameter(Mandatory)][string] $ExpectedSha256,
        [Parameter(Mandatory)][string] $Destination
    )

    if (Test-Path -LiteralPath $Destination -PathType Leaf) {
        $existing = (Get-FileHash -LiteralPath $Destination -Algorithm SHA256).Hash
        if ($existing.Equals($ExpectedSha256, [System.StringComparison]::OrdinalIgnoreCase)) {
            Write-Verbose "Reusing verified $Destination"
            return $Destination
        }
        Remove-Item -LiteralPath $Destination -Force
    }

    $directory = Split-Path -Path $Destination -Parent
    if ($directory) { New-Item -ItemType Directory -Path $directory -Force | Out-Null }
    $partial = "$Destination.partial"
    try {
        Invoke-WebRequest -Uri $Url -OutFile $partial -MaximumRetryCount 3 -RetryIntervalSec 5 -ErrorAction Stop | Out-Null
        Assert-FileSha256 -Path $partial -ExpectedSha256 $ExpectedSha256
        Move-Item -LiteralPath $partial -Destination $Destination -Force
    }
    finally {
        Remove-Item -LiteralPath $partial -Force -ErrorAction SilentlyContinue
    }
    return $Destination
}

function Expand-ArchiveEntry {
    <#
    .SYNOPSIS
        Extracts exactly one named entry from a zip to an explicit destination file (no path traversal possible).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string] $ArchivePath,
        [Parameter(Mandatory)][string] $EntryPath,
        [Parameter(Mandatory)][string] $Destination
    )

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [System.IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath $ArchivePath).ProviderPath)
    try {
        $entry = $archive.Entries | Where-Object { $_.FullName -eq $EntryPath } | Select-Object -First 1
        if ($null -eq $entry) { throw [System.IO.InvalidDataException]::new("Archive '$ArchivePath' has no entry '$EntryPath'.") }
        $directory = Split-Path -Path $Destination -Parent
        if ($directory) { New-Item -ItemType Directory -Path $directory -Force | Out-Null }
        [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $Destination, $true)
    }
    finally {
        $archive.Dispose()
    }
    return $Destination
}

function Get-DirectoryContentDigest {
    <#
    .SYNOPSIS
        Deterministic SHA-256 over a directory's files: sha256(sorted "<file sha256>  <relative path>" lines).
        Package-manager metadata (PSGetModuleInfo.xml, *.nuspec, [Content_Types].xml, _rels/, package/,
        .signature.p7s) is excluded so the digest only depends on the module content.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory, Position = 0)][string] $Path)

    $root = (Resolve-Path -LiteralPath $Path).ProviderPath
    $excludedNames = @('PSGetModuleInfo.xml', '[Content_Types].xml', '.signature.p7s')
    $excludedRoots = @('_rels', 'package')
    $lines = [System.Collections.Generic.List[string]]::new()
    foreach ($file in Get-ChildItem -LiteralPath $root -Recurse -File -Force) {
        $relative = [System.IO.Path]::GetRelativePath($root, $file.FullName).Replace('\', '/')
        $topLevel = $relative.Split('/')[0]
        if ($excludedNames -contains $file.Name -or $file.Extension -in @('.nuspec', '.nupkg') -or ($relative.Contains('/') -and $excludedRoots -contains $topLevel)) { continue }
        $hash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        $lines.Add("$hash  $($relative.ToLowerInvariant())")
    }
    $sorted = $lines.ToArray()
    [System.Array]::Sort($sorted, [System.StringComparer]::Ordinal)
    $manifest = [System.Text.Encoding]::UTF8.GetBytes(($sorted -join "`n") + "`n")
    return [System.Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($manifest)).ToLowerInvariant()
}

function Add-ToolPath {
    <#
    .SYNOPSIS
        Prepends a directory to PATH for this process and, in Azure Pipelines, for the following steps.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string] $Directory)

    $full = (Resolve-Path -LiteralPath $Directory).ProviderPath
    $env:PATH = $full + [System.IO.Path]::PathSeparator + $env:PATH
    if ($env:TF_BUILD -eq 'True') { Write-Host "##vso[task.prependpath]$full" }
}

function Set-PipelineVariable {
    <#
    .SYNOPSIS
        Sets an environment variable for this process and, in Azure Pipelines, for the following steps.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][ValidatePattern('^[A-Za-z_][A-Za-z0-9_]*$')][string] $Name,
        [Parameter(Mandatory)][AllowEmptyString()][string] $Value
    )

    if (-not $PSCmdlet.ShouldProcess($Name, 'Set environment variable')) { return }
    Set-Item -Path "Env:$Name" -Value $Value
    if ($env:TF_BUILD -eq 'True') {
        $escaped = $Value.Replace('%', '%AZP25').Replace("`r", '%0D').Replace("`n", '%0A')
        Write-Host "##vso[task.setvariable variable=$Name]$escaped"
    }
}

function Read-ToolPin {
    <#
    .SYNOPSIS
        Loads scripts/tooling/pins.psd1 and validates every digest format.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([string] $Path = (Join-Path $PSScriptRoot 'pins.psd1'))

    $pins = Import-PowerShellDataFile -LiteralPath $Path
    foreach ($item in @($pins.AzCliExtensions) + @($pins.Tools)) {
        if (-not (Test-Sha256Format $item.Sha256)) { throw [System.IO.InvalidDataException]::new("Pin '$($item.Name)' has an invalid Sha256 in '$Path'.") }
        if ($item.Url -notmatch '^https://') { throw [System.IO.InvalidDataException]::new("Pin '$($item.Name)' must use an https URL.") }
    }
    foreach ($item in @($pins.PowerShellModules)) {
        if (-not (Test-Sha256Format $item.ContentSha256)) { throw [System.IO.InvalidDataException]::new("Module pin '$($item.Name)' has an invalid ContentSha256 in '$Path'.") }
    }
    return $pins
}

Export-ModuleMember -Function Test-Sha256Format, Assert-FileSha256, Save-VerifiedDownload, Expand-ArchiveEntry, Get-DirectoryContentDigest, Add-ToolPath, Set-PipelineVariable, Read-ToolPin

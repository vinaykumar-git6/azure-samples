Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Private: pure logic + I/O wrappers. Public: stage workflows. Loaded in a fixed order for determinism.
foreach ($folder in 'Private', 'Public') {
    $folderPath = Join-Path -Path $PSScriptRoot -ChildPath $folder
    foreach ($file in Get-ChildItem -LiteralPath $folderPath -Filter '*.ps1' -File | Sort-Object -Property Name) {
        . $file.FullName
    }
}

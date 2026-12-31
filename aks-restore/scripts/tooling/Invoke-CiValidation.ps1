#Requires -Version 7.4
<#
.SYNOPSIS
    Offline validation used by the PR pipeline and locally: PSScriptAnalyzer + Pester (unit, workflow,
    configuration, pipeline-structure and tooling tests). Needs no cloud credentials.
.EXAMPLE
    ./scripts/tooling/Invoke-CiValidation.ps1
.EXAMPLE
    ./scripts/tooling/Invoke-CiValidation.ps1 -ExcludeTag CliContract
#>
[CmdletBinding()]
param(
    [string] $OutputDirectory = (Join-Path (Resolve-Path (Join-Path $PSScriptRoot '../..')).ProviderPath 'out/ci'),
    [string[]] $ExcludeTag = @(),
    [switch] $SkipAnalyzer,
    [switch] $SkipCoverage
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).ProviderPath
Import-Module (Join-Path $PSScriptRoot 'Tooling.psm1') -Force
$pins = Read-ToolPin -Path (Join-Path $PSScriptRoot 'pins.psd1')

foreach ($module in $pins.PreinstalledModules) { Import-Module -Name $module.Name -MinimumVersion $module.MinimumVersion -Force }
foreach ($module in $pins.PowerShellModules) { Import-Module -Name $module.Name -RequiredVersion $module.Version -Force }
New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
$failed = $false

if (-not $SkipAnalyzer) {
    Write-Host '== PSScriptAnalyzer =='
    $findings = @(Invoke-ScriptAnalyzer -Path (Join-Path $repositoryRoot 'scripts') -Recurse -Settings (Join-Path $repositoryRoot 'PSScriptAnalyzerSettings.psd1'))
    if ($findings.Count -gt 0) {
        $findings | Sort-Object -Property ScriptName, Line | Format-Table -Property Severity, RuleName, ScriptName, Line, Message -AutoSize -Wrap | Out-String -Width 220 | Write-Host
    }
    $blocking = @($findings | Where-Object { $_.Severity -in @('Error', 'Warning', 'ParseError') })
    Write-Host "PSScriptAnalyzer: $($findings.Count) finding(s), $($blocking.Count) blocking (Error/Warning)."
    if ($blocking.Count -gt 0) { $failed = $true }
}

Write-Host '== Pester =='
$configuration = New-PesterConfiguration
$configuration.Run.Path = Join-Path $repositoryRoot 'tests'
$configuration.Run.PassThru = $true
$configuration.Filter.ExcludeTag = $ExcludeTag
$configuration.Output.Verbosity = 'Detailed'
$configuration.TestResult.Enabled = $true
$configuration.TestResult.OutputFormat = 'NUnitXml'
$configuration.TestResult.OutputPath = Join-Path $OutputDirectory 'testResults.xml'
if (-not $SkipCoverage) {
    $configuration.CodeCoverage.Enabled = $true
    $configuration.CodeCoverage.Path = @(
        (Join-Path $repositoryRoot 'scripts/AksRestore/Private/*.ps1')
        (Join-Path $repositoryRoot 'scripts/AksRestore/Public/*.ps1')
        (Join-Path $repositoryRoot 'scripts/tooling/Tooling.psm1')
    )
    $configuration.CodeCoverage.OutputFormat = 'Cobertura'
    $configuration.CodeCoverage.OutputPath = Join-Path $OutputDirectory 'coverage.xml'
}
$result = Invoke-Pester -Configuration $configuration
Write-Host ("Pester: {0} passed, {1} failed, {2} skipped." -f $result.PassedCount, $result.FailedCount, $result.SkippedCount)
if ($result.FailedCount -gt 0 -or $result.Result -ne 'Passed') { $failed = $true }

if ($failed) {
    Write-Host 'Validation FAILED.'
    exit 1
}
Write-Host 'Validation passed.'
exit 0

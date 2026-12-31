#requires -Version 7.2
[CmdletBinding()]
param(
    [string]$CertificateDirectory = (Join-Path $env:LOCALAPPDATA 'AksFrontendMtls\aks-vk-with-cilium\customer-api-gateway'),
    [string]$OpenSslPath,
    [ValidateRange(30, 600)][int]$ReadyTimeoutSeconds = 180
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Mtls.Common.ps1')
$context = Get-MtlsTestContext $CertificateDirectory $OpenSslPath
$reportPath = Join-Path $context.Directory 'test-results.json'
if (Test-Path -LiteralPath $reportPath) { Remove-Item -LiteralPath $reportPath }
$arguments = @{ CertificateDirectory = $CertificateDirectory; OpenSslPath = $OpenSslPath }
$results = @(& (Join-Path $PSScriptRoot 'Test-TrustedClient.ps1') @arguments -ReadyTimeoutSeconds $ReadyTimeoutSeconds)
$results += @(& (Join-Path $PSScriptRoot 'Test-RejectedClients.ps1') @arguments)
$results += @(& (Join-Path $PSScriptRoot 'Test-HttpRedirect.ps1') @arguments)
if ($results.Count -ne 8 -or @($results | Where-Object { -not $_.Passed }).Count -ne 0) { throw 'The eight required mTLS checks did not all pass.' }
[pscustomobject]@{ ObservedAt = [DateTime]::UtcNow.ToString('o'); TestRunnerExitCode = 0; Passed = $results.Count; Failed = 0; Tests = $results } |
    ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $reportPath
$results | Format-Table Test, Passed, ClientExitCode -AutoSize
Write-Host 'PASS: 8 checks. Server trust and hostname verification remained enabled; no -k/insecure mode was used.'

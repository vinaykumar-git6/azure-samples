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
$deadline = [DateTime]::UtcNow.AddSeconds($ReadyTimeoutSeconds)
do {
    $response = Invoke-MtlsExchange -TestContext $context
    $success = -not $response.TimedOut -and $response.ExitCode -eq 0 -and
        $response.StdOut -match '(?m)^HTTP/1\.[01] 200\b' -and
        $response.StdOut -match '"url"\s*:\s*"[^"]*/get"'
    if ($success) { break }
    if ($response.StdErr -match 'certificate verify failed|hostname mismatch|alert unknown ca|alert certificate required') {
        throw "Trusted-client TLS verification failed: $($response.StdErr)"
    }
    if ([DateTime]::UtcNow -ge $deadline) { throw "Sample did not return verified HTTP 200: $($response.StdErr) $($response.StdOut)" }
    Write-Host 'Waiting for the ingress load-balancer/SDS configuration and sample HTTP 200...'
    Start-Sleep -Seconds 3
} while ($true)
[pscustomobject]@{ Test = 'Trusted client and verified server return sample HTTP 200'; Passed = $true; ClientExitCode = 0 }

$wrongCa = Invoke-MtlsExchange -TestContext $context -ServerCa 'untrusted-ca.crt'
Assert-MtlsRejection $wrongCa 'Untrusted server CA is rejected' 'certificate verify failed|unable to get local issuer|self-signed certificate'
$wrongName = Invoke-MtlsExchange -TestContext $context -VerifyHostname "wrong.$($context.ServerName)"
Assert-MtlsRejection $wrongName 'Wrong server hostname is rejected' 'hostname mismatch|verify error:num=62'

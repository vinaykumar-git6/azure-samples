#requires -Version 7.2
[CmdletBinding()]
param(
    [string]$CertificateDirectory = (Join-Path $env:LOCALAPPDATA 'AksFrontendMtls\aks-vk-with-cilium\customer-api-gateway'),
    [string]$OpenSslPath
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Mtls.Common.ps1')
$context = Get-MtlsTestContext $CertificateDirectory $OpenSslPath
# TLS 1.2 delivers explicit fatal alerts here; this Windows OpenSSL build sees
# a socket reset for TLS 1.3 rejection, which must not be mistaken for proof.
$control = Invoke-MtlsExchange -TestContext $context -TlsVersion TLS1.2
if ($control.TimedOut -or $control.ExitCode -ne 0 -or $control.StdOut -notmatch '(?m)^HTTP/1\.[01] 200\b') {
    throw "TLS 1.2 trusted-client control failed; rejection tests would be inconclusive: $($control.StdErr)"
}
$missing = Invoke-MtlsExchange -TestContext $context -Client none -TlsVersion TLS1.2
Assert-MtlsRejection $missing 'Missing client certificate is rejected (TLS 1.2)' 'alert certificate required|peer did not return a certificate|handshake failure'
$untrusted = Invoke-MtlsExchange -TestContext $context -Client untrusted -TlsVersion TLS1.2
Assert-MtlsRejection $untrusted 'Untrusted client CA is rejected (TLS 1.2)' 'alert unknown ca|bad certificate|certificate unknown|certificate required|handshake failure|certificate verify failed'

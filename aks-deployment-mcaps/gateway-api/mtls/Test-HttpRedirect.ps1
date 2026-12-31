#requires -Version 7.2
[CmdletBinding()]
param(
    [string]$CertificateDirectory = (Join-Path $env:LOCALAPPDATA 'AksFrontendMtls\aks-vk-with-cilium\customer-api-gateway'),
    [string]$OpenSslPath
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Mtls.Common.ps1')
$context = Get-MtlsTestContext $CertificateDirectory $OpenSslPath
$curl = Get-MtlsTool -Name curl.exe
foreach ($path in @('/mtls/get', '/portal', '/')) {
    $result = Invoke-MtlsProcess -File $curl -ToolArguments @(
        '--silent', '--show-error', '--noproxy', '*', '--connect-timeout', '5', '--max-time', '20',
        '--resolve', "$($context.ServerName):80:$($context.Address)",
        '--dump-header', '-', '--output', 'NUL', "http://$($context.ServerName)$path"
    )
    $location = '(?im)^location:\s*https://' + [regex]::Escape($context.ServerName) + '(?::443)?' + [regex]::Escape($path) + '\s*$'
    if ($result.StdOut -notmatch '(?m)^HTTP/1\.[01] 301\b' -or $result.StdOut -notmatch $location) {
        throw "HTTP $path did not redirect to the canonical HTTPS endpoint: $($result.StdOut)"
    }
    [pscustomobject]@{ Test = "HTTP $path redirects without serving application data"; Passed = $true; ClientExitCode = 0 }
}

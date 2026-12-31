#requires -Version 7.2

function Get-MtlsTool {
    param([string]$Name, [string]$Path)
    if ($Path) {
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "Tool not found: $Path" }
        return (Get-Item -LiteralPath $Path).FullName
    }
    $command = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command) { return $command.Source }
    $gitOpenSsl = Join-Path $env:ProgramFiles 'Git\usr\bin\openssl.exe'
    if ($Name -eq 'openssl' -and (Test-Path -LiteralPath $gitOpenSsl)) { return $gitOpenSsl }
    throw "Required tool '$Name' is missing. Install it or supply its executable path."
}

function Invoke-MtlsProcess {
    param(
        [string]$File,
        [string[]]$ToolArguments,
        [string]$InputText,
        [int]$TimeoutSeconds = 300,
        [switch]$AllowFailure
    )
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = $File
    $start.UseShellExecute = $false
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    foreach ($argument in $ToolArguments) { $start.ArgumentList.Add($argument) }
    $process = [Diagnostics.Process]::new()
    $process.StartInfo = $start
    try {
        if (-not $process.Start()) { throw "Could not start $File" }
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if ($InputText) { $process.StandardInput.Write($InputText) }
        $process.StandardInput.Close()
        $timedOut = -not $process.WaitForExit($TimeoutSeconds * 1000)
        if ($timedOut) {
            Stop-Process -Id $process.Id -Force
            $process.WaitForExit()
        }
        $result = [pscustomobject]@{
            ExitCode = $process.ExitCode
            StdOut = $stdout.GetAwaiter().GetResult()
            StdErr = $stderr.GetAwaiter().GetResult()
            TimedOut = $timedOut
        }
        if (-not $AllowFailure -and ($timedOut -or $result.ExitCode -ne 0)) {
            throw "$([IO.Path]::GetFileName($File)) failed (exit $($result.ExitCode), timeout=$timedOut): $($result.StdErr)"
        }
        return $result
    }
    finally { $process.Dispose() }
}

function Get-MtlsTestContext {
    param([string]$CertificateDirectory, [string]$OpenSslPath)
    $directory = [IO.Path]::GetFullPath($CertificateDirectory)
    $connection = Get-Content -LiteralPath (Join-Path $directory 'connection.json') -Raw | ConvertFrom-Json
    if ($connection.serverName -notmatch '\A[a-zA-Z0-9.-]+\z') { throw 'Invalid server name in connection.json.' }
    $address = $null
    if (-not [Net.IPAddress]::TryParse($connection.ingressAddress, [ref]$address) -or $address.AddressFamily -ne 'InterNetwork') {
        throw 'connection.json must contain an IPv4 ingress address.'
    }
    foreach ($file in @('server-ca.crt', 'client.crt', 'client.key', 'untrusted-ca.crt', 'untrusted-client.crt', 'untrusted-client.key')) {
        if (-not (Test-Path -LiteralPath (Join-Path $directory $file) -PathType Leaf)) { throw "Missing certificate file: $file" }
    }
    return [pscustomobject]@{
        Directory = $directory
        ServerName = $connection.serverName
        Address = $connection.ingressAddress
        OpenSsl = Get-MtlsTool -Name openssl -Path $OpenSslPath
    }
}

function Invoke-MtlsExchange {
    param(
        $TestContext,
        [ValidateSet('trusted', 'none', 'untrusted')][string]$Client = 'trusted',
        [string]$ServerCa = 'server-ca.crt',
        [string]$VerifyHostname,
        [ValidateSet('TLS1.2', 'TLS1.3')][string]$TlsVersion = 'TLS1.3',
        [int]$TimeoutSeconds = 25
    )
    if (-not $VerifyHostname) { $VerifyHostname = $TestContext.ServerName }
    $arguments = @(
        's_client', '-quiet', $(if ($TlsVersion -eq 'TLS1.2') { '-tls1_2' } else { '-tls1_3' }), '-verify_return_error',
        '-verify_hostname', $VerifyHostname,
        '-CAfile', (Join-Path $TestContext.Directory $ServerCa),
        '-connect', "$($TestContext.Address):443", '-servername', $TestContext.ServerName,
        '-alpn', 'http/1.1'
    )
    if ($Client -ne 'none') {
        $prefix = if ($Client -eq 'trusted') { 'client' } else { 'untrusted-client' }
        $arguments += @('-cert', (Join-Path $TestContext.Directory "$prefix.crt"), '-key', (Join-Path $TestContext.Directory "$prefix.key"))
    }
    $request = "GET /mtls/get HTTP/1.1`r`nHost: $($TestContext.ServerName)`r`nAccept-Encoding: identity`r`nConnection: close`r`n`r`n"
    return Invoke-MtlsProcess -File $TestContext.OpenSsl -ToolArguments $arguments -InputText $request -TimeoutSeconds $TimeoutSeconds -AllowFailure
}

function Assert-MtlsRejection {
    param($Result, [string]$Test, [string]$ExpectedError)
    if ($Result.TimedOut -or $Result.ExitCode -eq 0 -or $Result.StdOut -match 'HTTP/1\.[01] \d{3}' -or $Result.StdErr -notmatch $ExpectedError) {
        throw "$Test did not fail at the expected TLS validation boundary (exit $($Result.ExitCode), timeout=$($Result.TimedOut)): $($Result.StdErr)"
    }
    return [pscustomobject]@{ Test = $Test; Passed = $true; ClientExitCode = $Result.ExitCode }
}

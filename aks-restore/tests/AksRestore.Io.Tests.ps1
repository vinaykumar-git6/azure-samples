BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-AksRestoreTestModule
    $script:pwsh = (Get-Process -Id $PID).Path
}

Describe 'Invoke-NativeCommand' {
    It 'captures stdout, stderr and the exit code separately' {
        $result = InModuleScope AksRestore -Parameters @{ Exe = $pwsh } {
            param($Exe)
            Invoke-NativeCommand -FilePath $Exe -ArgumentList @('-NoProfile', '-Command', "[Console]::Out.WriteLine('out'); [Console]::Error.WriteLine('boom'); exit 3")
        }
        $result.ExitCode | Should -Be 3
        $result.StdOut | Should -Be 'out'
        $result.StdErr | Should -Be 'boom'
    }

    It 'still captures stderr during -WhatIf (regression: "2>" uses Out-File, which honours WhatIf)' {
        $result = InModuleScope AksRestore -Parameters @{ Exe = $pwsh } {
            param($Exe)
            $WhatIfPreference = $true
            Invoke-NativeCommand -FilePath $Exe -ArgumentList @('-NoProfile', '-Command', "[Console]::Error.WriteLine('boom'); exit 3")
        }
        $result.StdErr | Should -Be 'boom'
    }
}

Describe 'Invoke-AzCli' {
    BeforeEach {
        Mock Start-Sleep -ModuleName AksRestore
        Mock Write-AksRestoreLog -ModuleName AksRestore
    }

    It 'emits JSON array elements so callers can wrap the call in @()' {
        Mock Invoke-NativeCommand -ModuleName AksRestore -MockWith { [pscustomobject]@{ ExitCode = 0; StdOut = '[{"a":1},{"a":2}]'; StdErr = '' } }
        @(Invoke-AzCli -Arguments @('x')).a | Should -Be @(1, 2)
        Mock Invoke-NativeCommand -ModuleName AksRestore -MockWith { [pscustomobject]@{ ExitCode = 0; StdOut = '[]'; StdErr = '' } }
        @(Invoke-AzCli -Arguments @('x')).Count | Should -Be 0
    }

    It 'always appends the output format and suppresses warnings' {
        Mock Invoke-NativeCommand -ModuleName AksRestore -MockWith { [pscustomobject]@{ ExitCode = 0; StdOut = '{}'; StdErr = '' } }
        Invoke-AzCli -Arguments @('aks', 'show') | Out-Null
        Should -Invoke Invoke-NativeCommand -ModuleName AksRestore -Times 1 -Exactly -ParameterFilter { ($ArgumentList -join ' ') -eq 'aks show --output json --only-show-errors' }
    }

    It 'returns nothing for not-found errors only when -AllowNotFound is set' {
        Mock Invoke-NativeCommand -ModuleName AksRestore -MockWith { [pscustomobject]@{ ExitCode = 3; StdOut = ''; StdErr = 'ERROR: (ResourceNotFound) The Resource was not found.' } }
        Invoke-AzCli -Arguments @('aks', 'show') -AllowNotFound | Should -BeNullOrEmpty
        { Invoke-AzCli -Arguments @('aks', 'show') } | Should -Throw '*ResourceNotFound*'
    }

    It 'retries transient failures with backoff, then succeeds' {
        $script:attempt = 0
        Mock Invoke-NativeCommand -ModuleName AksRestore -MockWith {
            $script:attempt++
            if ($script:attempt -lt 3) { return [pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = 'ERROR: (429) Too Many Requests' } }
            [pscustomobject]@{ ExitCode = 0; StdOut = '{"ok":true}'; StdErr = '' }
        }
        (Invoke-AzCli -Arguments @('x') -MaxRetries 3 -RetryDelaySeconds 5).ok | Should -BeTrue
        Should -Invoke Start-Sleep -ModuleName AksRestore -Times 1 -Exactly -ParameterFilter { $Seconds -eq 5 }
        Should -Invoke Start-Sleep -ModuleName AksRestore -Times 1 -Exactly -ParameterFilter { $Seconds -eq 10 }
    }

    It 'never retries without -MaxRetries (non-idempotent calls such as restore trigger)' {
        Mock Invoke-NativeCommand -ModuleName AksRestore -MockWith { [pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = 'ERROR: (503) Service Unavailable' } }
        { Invoke-AzCli -Arguments @('dataprotection', 'backup-instance', 'restore', 'trigger') } | Should -Throw '*az dataprotection backup-instance restore failed (exit code 1)*503*'
        Should -Invoke Invoke-NativeCommand -ModuleName AksRestore -Times 1 -Exactly
    }

    It 'does not retry permanent errors even when retries are allowed' {
        Mock Invoke-NativeCommand -ModuleName AksRestore -MockWith { [pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = 'ERROR: (AuthorizationFailed) no access' } }
        { Invoke-AzCli -Arguments @('x') -MaxRetries 5 } | Should -Throw '*AuthorizationFailed*'
        Should -Invoke Invoke-NativeCommand -ModuleName AksRestore -Times 1 -Exactly
    }
}

Describe 'Invoke-Kubectl' {
    BeforeEach {
        Mock Start-Sleep -ModuleName AksRestore
        Mock Write-AksRestoreLog -ModuleName AksRestore
    }

    It 'adds a per-request timeout unless it is disabled for long waits' {
        Mock Invoke-NativeCommand -ModuleName AksRestore -MockWith { [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = '' } }
        Invoke-Kubectl -Arguments @('get', 'ns') | Out-Null
        Invoke-Kubectl -Arguments @('delete', 'namespace', 'orders', '--wait=true') -RequestTimeout '' | Out-Null
        Should -Invoke Invoke-NativeCommand -ModuleName AksRestore -Times 1 -Exactly -ParameterFilter { $ArgumentList -contains '--request-timeout=60s' -and $ArgumentList[0] -eq 'get' }
        Should -Invoke Invoke-NativeCommand -ModuleName AksRestore -Times 1 -Exactly -ParameterFilter { $ArgumentList[0] -eq 'delete' -and -not ($ArgumentList -match '^--request-timeout') }
    }

    It 'returns nothing for NotFound with -AllowNotFound' {
        Mock Invoke-NativeCommand -ModuleName AksRestore -MockWith { [pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = 'Error from server (NotFound): namespaces "orders" not found' } }
        Invoke-Kubectl -Arguments @('get', 'namespace', 'orders') -AsJson -AllowNotFound | Should -BeNullOrEmpty
        { Invoke-Kubectl -Arguments @('get', 'namespace', 'orders') -AsJson } | Should -Throw '*NotFound*'
    }
}

Describe 'Azure Pipelines logging' {
    BeforeEach { $script:previous = $env:TF_BUILD }
    AfterEach { $env:TF_BUILD = $script:previous }

    It 'emits escaped logging commands inside a pipeline run' {
        $env:TF_BUILD = 'True'
        (Write-AksRestoreLog -Level Warning "50% done`nnext" 6>&1 | Out-String).Trim() | Should -Be '##vso[task.logissue type=warning]50%AZP25 done%0Anext'
        (Write-AdoOutputVariable -Name 'recoveryPointId' -Value 'abc' -IsOutput 6>&1 | Out-String).Trim() | Should -Be '##vso[task.setvariable isOutput=true;variable=recoveryPointId]abc'
    }

    It 'emits no logging commands outside a pipeline run' {
        $env:TF_BUILD = $null
        (Write-AdoOutputVariable -Name 'recoveryPointId' -Value 'abc' -IsOutput 6>&1 | Out-String).Trim() | Should -BeNullOrEmpty
    }
}

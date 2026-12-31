BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../scripts/tooling/Tooling.psm1') -Force
    $script:pinsPath = Join-Path $PSScriptRoot '../scripts/tooling/pins.psd1'

    function Get-Sha256Hex([string] $Path) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }
}

Describe 'SHA-256 verification' {
    It 'accepts a matching digest in any case' {
        $file = Join-Path $TestDrive 'tool.bin'
        Set-Content -Path $file -Value 'payload' -NoNewline
        { Assert-FileSha256 -Path $file -ExpectedSha256 (Get-Sha256Hex $file).ToUpperInvariant() } | Should -Not -Throw
    }

    It 'rejects and deletes a file whose digest differs' {
        $file = Join-Path $TestDrive 'tampered.bin'
        Set-Content -Path $file -Value 'tampered' -NoNewline
        { Assert-FileSha256 -Path $file -ExpectedSha256 ('0' * 64) } | Should -Throw '*SHA-256 mismatch*'
        $file | Should -Not -Exist
    }

    It 'validates the digest format' {
        Test-Sha256Format ('a' * 64) | Should -BeTrue
        Test-Sha256Format 'abc' | Should -BeFalse
        { Assert-FileSha256 -Path $PSCommandPath -ExpectedSha256 'not-a-digest' } | Should -Throw '*not a SHA-256*'
    }
}

Describe 'Save-VerifiedDownload' {
    BeforeAll {
        $reference = Join-Path $TestDrive 'reference.bin'
        Set-Content -Path $reference -Value 'payload' -NoNewline
        $script:payloadSha = Get-Sha256Hex $reference
    }

    It 'reuses an already verified file without downloading (idempotent)' {
        $destination = Join-Path $TestDrive 'cached.bin'
        Set-Content -Path $destination -Value 'payload' -NoNewline
        Mock Invoke-WebRequest -ModuleName Tooling

        Save-VerifiedDownload -Url 'https://example.invalid/tool' -ExpectedSha256 $payloadSha -Destination $destination | Should -Be $destination
        Should -Invoke Invoke-WebRequest -ModuleName Tooling -Times 0 -Exactly
    }

    It 'downloads, verifies and then moves the file into place' {
        $destination = Join-Path $TestDrive 'fresh/tool.bin'
        Mock Invoke-WebRequest -ModuleName Tooling -MockWith { Set-Content -Path $OutFile -Value 'payload' -NoNewline }

        Save-VerifiedDownload -Url 'https://example.invalid/tool' -ExpectedSha256 $payloadSha -Destination $destination | Out-Null
        Get-Sha256Hex $destination | Should -Be $payloadSha
        "$destination.partial" | Should -Not -Exist
    }

    It 'rejects a tampered download and leaves nothing behind' {
        $destination = Join-Path $TestDrive 'evil/tool.bin'
        Mock Invoke-WebRequest -ModuleName Tooling -MockWith { Set-Content -Path $OutFile -Value 'malware' -NoNewline }

        { Save-VerifiedDownload -Url 'https://example.invalid/tool' -ExpectedSha256 $payloadSha -Destination $destination } | Should -Throw '*SHA-256 mismatch*'
        $destination | Should -Not -Exist
        "$destination.partial" | Should -Not -Exist
    }

    It 'refuses plain http' {
        { Save-VerifiedDownload -Url 'http://example.invalid/tool' -ExpectedSha256 $payloadSha -Destination (Join-Path $TestDrive 'x') } | Should -Throw
    }
}

Describe 'Expand-ArchiveEntry' {
    BeforeAll {
        Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
        $script:zipPath = Join-Path $TestDrive 'kubelogin.zip'
        $archive = [System.IO.Compression.ZipFile]::Open($zipPath, [System.IO.Compression.ZipArchiveMode]::Create)
        try {
            foreach ($entry in @(@('bin/linux_amd64/kubelogin', 'binary'), @('../../escape.sh', 'evil'))) {
                $writer = [System.IO.StreamWriter]::new($archive.CreateEntry($entry[0]).Open())
                $writer.Write($entry[1])
                $writer.Dispose()
            }
        }
        finally { $archive.Dispose() }
    }

    It 'extracts only the requested entry to the requested path' {
        $destination = Join-Path $TestDrive 'out/kubelogin'
        Expand-ArchiveEntry -ArchivePath $zipPath -EntryPath 'bin/linux_amd64/kubelogin' -Destination $destination | Out-Null
        Get-Content -Path $destination -Raw | Should -Be 'binary'
        @(Get-ChildItem -Path (Join-Path $TestDrive 'out') -Recurse -File).Count | Should -Be 1
        Join-Path $TestDrive '../escape.sh' | Should -Not -Exist
    }

    It 'fails when the entry is missing' {
        { Expand-ArchiveEntry -ArchivePath $zipPath -EntryPath 'bin/missing' -Destination (Join-Path $TestDrive 'y') } | Should -Throw '*has no entry*'
    }
}

Describe 'Get-DirectoryContentDigest' {
    BeforeEach {
        $script:moduleDirectory = Join-Path $TestDrive "module-$([guid]::NewGuid().ToString('N'))"
        New-Item -ItemType Directory -Path (Join-Path $moduleDirectory 'lib') -Force | Out-Null
        Set-Content -Path (Join-Path $moduleDirectory 'm.psm1') -Value 'function A {}' -NoNewline
        Set-Content -Path (Join-Path $moduleDirectory 'lib/x.dll') -Value 'binary' -NoNewline
    }

    It 'is stable and ignores package-manager metadata' {
        $before = Get-DirectoryContentDigest $moduleDirectory
        Set-Content -Path (Join-Path $moduleDirectory 'PSGetModuleInfo.xml') -Value '<xml/>'
        Set-Content -Path (Join-Path $moduleDirectory 'm.nuspec') -Value '<nuspec/>'
        New-Item -ItemType Directory -Path (Join-Path $moduleDirectory '_rels') | Out-Null
        Set-Content -Path (Join-Path $moduleDirectory '_rels/.rels') -Value 'rels'
        Get-DirectoryContentDigest $moduleDirectory | Should -Be $before
        $before | Should -Match '^[0-9a-f]{64}$'
    }

    It 'changes when content or file names change' {
        $before = Get-DirectoryContentDigest $moduleDirectory
        Set-Content -Path (Join-Path $moduleDirectory 'lib/x.dll') -Value 'patched' -NoNewline
        Get-DirectoryContentDigest $moduleDirectory | Should -Not -Be $before
        Rename-Item -Path (Join-Path $moduleDirectory 'm.psm1') -NewName 'n.psm1'
        Get-DirectoryContentDigest $moduleDirectory | Should -Not -Be $before
    }

    It 'matches the pinned digest of every installed pinned module' {
        $pins = Read-ToolPin -Path $pinsPath
        $checked = 0
        foreach ($pin in $pins.PowerShellModules) {
            $installed = Get-Module -ListAvailable -Name $pin.Name | Where-Object { $_.Version -eq [version]$pin.Version } | Select-Object -First 1
            if ($installed) {
                Get-DirectoryContentDigest $installed.ModuleBase | Should -Be $pin.ContentSha256 -Because "$($pin.Name) $($pin.Version) at $($installed.ModuleBase) must match pins.psd1"
                $checked++
            }
        }
        if ($checked -eq 0) { Set-ItResult -Skipped -Because 'no pinned module is installed on this machine' }
    }
}

Describe 'Tool pins (pins.psd1)' {
    It 'loads with valid digests and https URLs' {
        $pins = Read-ToolPin -Path $pinsPath
        @($pins.AzCliExtensions).Count | Should -BeGreaterThan 0
        @($pins.Tools).Name | Should -Be @('kubectl', 'kubelogin')
    }

    It 'pins versions that match their download URLs' {
        $pins = Read-ToolPin -Path $pinsPath
        foreach ($pin in @($pins.AzCliExtensions) + @($pins.Tools)) {
            $pin.Url | Should -BeLike "*$($pin.Version)*" -Because "$($pin.Name) URL must point at the pinned version"
        }
    }

    It 'rejects a pin with an invalid digest' {
        $bad = Join-Path $TestDrive 'bad-pins.psd1'
        (Get-Content -LiteralPath $pinsPath -Raw).Replace('716cbcb1880bca8f0e976b8917d06fcfe04de2c1e737eaaabbb26e2782330119', 'deadbeef') | Set-Content -LiteralPath $bad
        { Read-ToolPin -Path $bad } | Should -Throw '*invalid Sha256*'
    }
}

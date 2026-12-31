BeforeDiscovery {
    $targetFiles = Get-ChildItem -Path (Join-Path $PSScriptRoot '../config/targets') -Filter '*.json' -File | Where-Object { $_.Name -notlike '*.local.json' }
    $targets = @($targetFiles | ForEach-Object { @{ Name = $_.BaseName; Path = $_.FullName } })
}

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-AksRestoreTestModule
    $script:schemaPath = Join-Path $PSScriptRoot '../config/restore-target.schema.json'
}

Describe 'Restore target <Name>' -ForEach $targets {
    It 'matches the JSON schema' {
        Test-Json -Json (Get-Content -LiteralPath $Path -Raw) -SchemaFile $schemaPath | Should -BeTrue
    }

    It 'is named after its file' {
        (Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json).name | Should -Be $Name
    }

    It 'passes the cross-field rules' {
        $loaded = InModuleScope AksRestore -Parameters @{ Path = $Path; Schema = $schemaPath } {
            param($Path, $Schema)
            Read-AksRestoreConfiguration -Path $Path -SchemaPath $Schema
        }
        $loaded.Configuration.name | Should -Be $Name
        $loaded.Sha256 | Should -Match '^[0-9a-f]{64}$'
    }

    It 'has Azure DevOps settings in pipelines/variables/<Name>.yml' {
        Join-Path $PSScriptRoot "../pipelines/variables/$Name.yml" | Should -Exist
    }
}

Describe 'Restore target schema' {
    It 'rejects <Case>' -TestCases @(
        @{ Case = 'unknown properties'; DataStore = 'VaultStore'; Set = @{ unexpected = 1 } }
        @{ Case = 'VaultStore without staging'; DataStore = 'VaultStore'; Set = @{ staging = $null } }
        @{ Case = 'OperationalStore with staging'; DataStore = 'OperationalStore'; Set = @{ 'staging.resourceGroupId' = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg'; 'staging.storageAccountId' = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg/providers/Microsoft.Storage/storageAccounts/sa1' } }
        @{ Case = 'an invalid namespace'; DataStore = 'VaultStore'; Set = @{ 'restore.includedNamespaces' = @('Orders_1') } }
        @{ Case = 'no namespaces'; DataStore = 'VaultStore'; Set = @{ 'restore.includedNamespaces' = @() } }
        @{ Case = 'a non-GUID subscription'; DataStore = 'VaultStore'; Set = @{ 'backupVault.subscriptionId' = 'prod' } }
        @{ Case = 'an offset beyond n-50'; DataStore = 'VaultStore'; Set = @{ 'recoveryPoint.offset' = 51 } }
        @{ Case = 'a non-AKS target'; DataStore = 'VaultStore'; Set = @{ targetClusterResourceId = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg/providers/Microsoft.Compute/virtualMachines/vm' } }
        @{ Case = 'a restore timeout above 300 minutes'; DataStore = 'VaultStore'; Set = @{ 'restoreJob.timeoutMinutes' = 301 } }
        @{ Case = 'an unknown conflict policy'; DataStore = 'VaultStore'; Set = @{ 'restore.conflictPolicy' = 'Overwrite' } }
    ) {
        $json = New-TestConfigurationObject -DataStore $DataStore -Set $Set | ConvertTo-Json -Depth 10
        Test-Json -Json $json -SchemaFile $schemaPath -ErrorAction SilentlyContinue | Should -BeFalse
    }

    It 'accepts the test baseline for both tiers' {
        foreach ($dataStore in 'VaultStore', 'OperationalStore') {
            Test-Json -Json (New-TestConfigurationObject -DataStore $dataStore | ConvertTo-Json -Depth 10) -SchemaFile $schemaPath | Should -BeTrue
        }
    }
}

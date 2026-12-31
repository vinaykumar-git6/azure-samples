BeforeDiscovery {
    $pipelineFiles = @(Get-ChildItem -Path (Join-Path $PSScriptRoot '../pipelines') -Filter '*.yml' -Recurse -File | ForEach-Object { @{ Name = $_.Name; Path = $_.FullName } })
}

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-Module powershell-yaml -ErrorAction Stop
    $script:pipelineRoot = Join-Path $PSScriptRoot '../pipelines'

    function Read-Yaml([string] $Path) { ConvertFrom-Yaml -Yaml (Get-Content -LiteralPath $Path -Raw) -Ordered }

    function Find-YamlNode {
        # Depth-first search for mappings matching a predicate (descends into conditional-insertion keys too).
        param($Node, [scriptblock] $Predicate)
        if ($Node -is [System.Collections.IDictionary]) {
            if (& $Predicate $Node) { $Node }
            foreach ($value in $Node.Values) { Find-YamlNode $value $Predicate }
        }
        elseif ($Node -is [System.Collections.IList]) {
            foreach ($item in $Node) { Find-YamlNode $item $Predicate }
        }
    }

    function Get-StageName($StageList) {
        foreach ($item in $StageList) {
            if ($item.Contains('stage')) { $item['stage'] }
            else { foreach ($value in $item.Values) { Get-StageName $value } }
        }
    }

    $script:targetNames = @(Get-ChildItem (Join-Path $PSScriptRoot '../config/targets') -Filter '*.json' | Where-Object { $_.Name -notlike '*.local.json' } | ForEach-Object BaseName | Sort-Object)
    $script:main = Read-Yaml (Join-Path $pipelineRoot 'aks-restore.yml')
    $script:stagesTemplate = Read-Yaml (Join-Path $pipelineRoot 'templates/aks-restore.stages.yml')
    $script:ci = Read-Yaml (Join-Path $pipelineRoot 'aks-restore-ci.yml')
    $script:stageMap = @{}
    foreach ($stage in (Find-YamlNode $stagesTemplate.stages { param($n) $n.Contains('stage') })) { $stageMap[$stage['stage']] = $stage }
    $script:azureCliTasks = @(Find-YamlNode $stagesTemplate { param($n) $n.Contains('task') -and $n['task'] -eq 'AzureCLI@2' })
}

Describe 'Pipeline YAML files' {
    It '<Name> is valid YAML' -ForEach $pipelineFiles {
        { ConvertFrom-Yaml -Yaml (Get-Content -LiteralPath $Path -Raw) } | Should -Not -Throw
    }

    It '<Name> only references templates that exist' -ForEach $pipelineFiles {
        $directory = Split-Path -Path $Path -Parent
        foreach ($node in (Find-YamlNode (Read-Yaml $Path) { param($n) $n.Contains('template') })) {
            foreach ($target in $targetNames) {
                $reference = ([string]$node['template']).Replace('${{ parameters.target }}', $target)
                Join-Path $directory $reference | Should -Exist -Because "template '$($node['template'])' is referenced from $Path"
            }
        }
    }
}

Describe 'Scheduled restore pipeline (aks-restore.yml)' {
    It 'never runs because of a push or a pull request' {
        $main['trigger'] | Should -Be 'none'
        $main['pr'] | Should -Be 'none'
    }

    It 'runs on a daily schedule from main only, even without changes' {
        $schedule = @($main['schedules'])[0]
        @($schedule['branches']['include']) | Should -Be @('main')
        $schedule['always'] | Should -BeTrue
        @(($schedule['cron'] -split '\s+')).Count | Should -Be 5
    }

    It 'offers exactly the configured restore targets, defaulting to one of them' {
        $target = $main['parameters'] | Where-Object { $_['name'] -eq 'target' }
        @($target['values'] | Sort-Object) | Should -Be $targetNames
        $targetNames | Should -Contain $target['default']
        foreach ($name in $targetNames) { Join-Path $pipelineRoot "variables/$name.yml" | Should -Exist }
    }

    It 'restricts the recovery point choice to known positions' {
        $recoveryPoint = $main['parameters'] | Where-Object { $_['name'] -eq 'recoveryPoint' }
        @($recoveryPoint['values']) | Should -Be @('config', 'n', 'n-1', 'n-2', 'n-3')
        $recoveryPoint['default'] | Should -Be 'config'
    }

    It 'passes every parameter to the extends template' {
        $main['extends']['template'] | Should -Be 'templates/aks-restore.stages.yml'
        @($main['extends']['parameters'].Keys | Sort-Object) | Should -Be @($main['parameters'] | ForEach-Object { $_['name'] } | Sort-Object)
    }
}

Describe 'Stage template (aks-restore.stages.yml)' {
    It 'runs Plan, Approve (manual runs only), Restore and Verify in that order' {
        @(Get-StageName $stagesTemplate['stages']) | Should -Be @('Plan', 'Approve', 'Restore', 'Verify')
        $approveCondition = @($stagesTemplate['stages'] | ForEach-Object { $_.Keys } | Where-Object { $_ -like '*Approve*' -or $_ -like '*Build.Reason*' })
        $approveCondition | Should -Match "ne\(variables\['Build.Reason'\], 'Schedule'\)"
    }

    It 'requires an approver other than the requester for manual runs' {
        $validation = @(Find-YamlNode $stageMap['Approve'] { param($n) $n.Contains('task') -and $n['task'] -eq 'ManualValidation@1' })[0]
        $validation['inputs']['allowApproversToApproveTheirOwnRuns'] | Should -BeFalse
        $validation['inputs']['onTimeout'] | Should -Be 'reject'
        $validation['inputs']['approvers'] | Should -Be '${{ variables.manualRunApprovers }}'
    }

    It 'restores from a deployment job in the target environment with a sequential exclusive lock' {
        $restore = $stageMap['Restore']
        $restore['lockBehavior'] | Should -Be 'sequential'
        $deployment = @($restore['jobs'])[0]
        $deployment['deployment'] | Should -Be 'Restore'
        $deployment['environment'] | Should -Be '${{ variables.environmentName }}'
        $deployment['timeoutInMinutes'] | Should -BeGreaterThan 300 -Because 'restoreJob.timeoutMinutes is capped at 300 by the schema'
        @(Find-YamlNode $deployment { param($n) $n.Contains('download') })[0]['artifact'] | Should -Be 'restore-plan'
    }

    It 'publishes a restorable plan only when the Plan job succeeds' {
        $publish = @(Find-YamlNode $stageMap['Plan'] { param($n) $n.Contains('publish') })
        ($publish | Where-Object { $_['artifact'] -eq 'restore-plan' })['condition'] | Should -Be 'succeeded()'
        ($publish | Where-Object { $_['artifact'] -ne 'restore-plan' })['condition'] | Should -Be 'failed()'
    }

    It 'configures every Azure CLI task for workload identity federation and explicit exit-code handling' {
        $azureCliTasks.Count | Should -Be 3
        foreach ($task in $azureCliTasks) {
            $task['inputs']['azureSubscription'] | Should -Be '${{ variables.serviceConnection }}'
            $task['inputs']['keepAzSessionActive'] | Should -BeTrue
            $task['inputs']['powerShellIgnoreLASTEXITCODE'] | Should -BeTrue
            $task['inputs']['scriptLocation'] | Should -Be 'scriptPath'
            $task['inputs'].Contains('addSpnToEnvironment') | Should -BeFalse
        }
    }

    It 'runs every agent stage on the dedicated pool of the target' {
        foreach ($stage in 'Plan', 'Restore', 'Verify') { $stageMap[$stage]['pool']['name'] | Should -Be '${{ variables.agentPoolName }}' }
        foreach ($name in $targetNames) {
            $variables = (Read-Yaml (Join-Path $pipelineRoot "variables/$name.yml"))['variables']
            foreach ($required in 'agentPoolName', 'serviceConnection') {
                ($variables | Where-Object { $_['name'] -eq $required })['value'] | Should -Not -BeNullOrEmpty -Because "target $name needs $required"
            }
        }
    }

    It 'never interpolates user-controlled parameters into script arguments' {
        foreach ($task in @(Find-YamlNode $stagesTemplate { param($n) $n.Contains('task') })) {
            foreach ($input in 'arguments', 'inlineScript', 'scriptPath', 'filePath') {
                if ($task['inputs'] -and $task['inputs'].Contains($input)) {
                    [string]$task['inputs'][$input] | Should -Not -Match 'parameters\.recoveryPoint' -Because "$($task['task']) $input must not embed run-time input"
                }
            }
        }
        $plan = $azureCliTasks | Where-Object { $_['name'] -eq 'plan' }
        $plan['env']['AKSRESTORE_RECOVERY_POINT'] | Should -Be '${{ parameters.recoveryPoint }}'
        $plan['env']['AKSRESTORE_RECOVERY_POINT_ID'] | Should -Be '${{ parameters.recoveryPointId }}'
    }
}

Describe 'Validation pipeline (aks-restore-ci.yml)' {
    It 'uses no service connection' {
        $text = (Get-Content -LiteralPath (Join-Path $pipelineRoot 'aks-restore-ci.yml') -Raw) + (Get-Content -LiteralPath (Join-Path $pipelineRoot 'templates/steps/setup-azure-cli.yml') -Raw)
        $text | Should -Not -Match 'azureSubscription|connectedServiceName'
    }

    It 'never runs unreviewed code on the self-hosted pool' {
        $pools = @(Find-YamlNode $ci { param($n) $n.Contains('pool') } | ForEach-Object { $_['pool'] })
        $pools.Count | Should -BeGreaterThan 0
        foreach ($pool in $pools) { @($pool.Keys) | Should -Be @('vmImage') }
    }

    It 'publishes test results and coverage even when tests fail' {
        $tasks = @(Find-YamlNode $ci { param($n) $n.Contains('task') })
        ($tasks | Where-Object { $_['task'] -eq 'PublishTestResults@2' })['condition'] | Should -Be 'succeededOrFailed()'
        ($tasks | Where-Object { $_['task'] -eq 'PublishCodeCoverageResults@2' })['condition'] | Should -Be 'succeededOrFailed()'
    }
}

Describe 'Repository hygiene' {
    It 'contains no credentials' {
        $files = Get-ChildItem -Path (Join-Path $PSScriptRoot '..') -Recurse -File -Include '*.yml', '*.yaml', '*.json', '*.ps1', '*.psm1', '*.psd1', '*.md' |
            Where-Object { $_.FullName -notmatch '[\\/](out|TestResults)[\\/]' -and $_.Name -ne 'Pipeline.Tests.ps1' }
        $pattern = '(?i)(client_?secret\s*[:=]\s*\S|AccountKey=|SharedAccessSignature=|[?&]sig=[A-Za-z0-9%]{20,}|-----BEGIN [A-Z ]*PRIVATE KEY-----|password\s*[:=]\s*[''"][^''"]+[''"])'
        @($files | Select-String -Pattern $pattern) | Should -BeNullOrEmpty
    }
}

@{
    # CI fails on Error and Warning findings; Information findings are reported only.
    Severity     = @('Error', 'Warning', 'Information')

    ExcludeRules = @(
        # Azure Pipelines logging commands (##vso[...]) must be written to the host (stdout) stream.
        'PSAvoidUsingWriteHost'
    )

    Rules        = @{
        # The StrictMode-safe accessors are deliberately called positionally: Get-ObjectPropertyValue $obj 'a.b' 'default'.
        PSAvoidUsingPositionalParameters = @{
            CommandAllowList = @('Get-ObjectPropertyValue', 'Get-ObjectMemberValue')
        }
    }
}

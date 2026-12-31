@{
    RootModule           = 'AksRestore.psm1'
    ModuleVersion        = '1.0.0'
    GUID                 = '6f3c2a1e-8b7d-4c59-9e21-5d4b7a0c3f18'
    Author               = 'aks-restore maintainers'
    Description          = 'Scheduled AKS restore from an Azure Backup vault: n-1 recovery point selection, restore orchestration, post-restore verification and prerequisite bootstrap.'
    PowerShellVersion    = '7.4'
    CompatiblePSEditions = @('Core')

    FunctionsToExport    = @(
        # Workflows (pipeline stages and one-time bootstrap)
        'Invoke-AksRestorePlan'
        'Invoke-AksRestoreJob'
        'Test-AksRestoreHealth'
        'Initialize-AksRestorePrerequisite'

        # Pure decision logic
        'Get-ObjectPropertyValue'
        'Get-ObjectMemberValue'
        'ConvertTo-ObjectArray'
        'ConvertTo-UtcDateTimeOffset'
        'ConvertFrom-ArmResourceId'
        'Test-ArmResourceIdEqual'
        'New-AksRestoreIssue'
        'ConvertFrom-RecoveryPointSelection'
        'Resolve-PinnedRecoveryPointId'
        'Get-EligibleRecoveryPoint'
        'Select-AksRecoveryPoint'
        'ConvertTo-StringMap'
        'Resolve-AksRestoreConfiguration'
        'Test-AksRestoreConfiguration'
        'Get-AksRestoreTargetNamespace'
        'Get-ProtectedNamespace'
        'ConvertTo-AksRestoreCriterion'
        'Test-AksRestoreRequest'
        'Get-AksBackupExtensionStatus'
        'Test-TrustedAccessBinding'
        'Get-TrustedAccessBindingName'
        'Get-AksClusterIdentityPrincipalId'
        'Test-AksRestorePreflight'
        'Get-DataProtectionJobId'
        'Get-AksRestoreJobState'
        'Find-ActiveRestoreJob'
        'Get-NamespaceHealth'
        'Test-NamespaceOwnership'
        'Get-AksRestoreRoleAssignmentPlan'
        'Get-AksRestorePipelineRoleAssignmentPlan'
        'Test-RoleAssignmentPresent'
        'ConvertTo-AksRestoreRoleDefinition'
        'Test-RoleDefinitionCurrent'
        'Test-TransientAzError'
        'Test-AzNotFoundError'
        'Test-TransientKubectlError'
        'ConvertTo-AdoEscapedData'
        'ConvertTo-AdoEscapedProperty'
        'Format-AdoLoggingCommand'
        'Format-AksRestorePlanSummary'
        'Format-AksRestoreJobSummary'
        'Format-AksRestoreHealthSummary'

        # I/O helpers
        'Invoke-AzCli'
        'Invoke-Kubectl'
        'Connect-AksRestoreCluster'
        'Disconnect-AksRestoreCluster'
        'Write-AksRestoreLog'
        'Write-AdoOutputVariable'
        'Write-AdoSummary'
        'Write-AdoTaskResult'
        'Write-JsonFile'
        'Get-FileSha256'
    )
    CmdletsToExport      = @()
    VariablesToExport    = @()
    AliasesToExport      = @()

    PrivateData          = @{
        PSData = @{
            Tags = @('AKS', 'AzureBackup', 'DataProtection', 'Restore', 'AzurePipelines')
        }
    }
}

# Pure decision logic for aks-restore.
# Nothing in this file calls Azure, Kubernetes, the network or the file system: every function is
# deterministic and covered by fixture-based unit tests (tests/AksRestore.Core.Tests.ps1).

Set-StrictMode -Version Latest

$script:AksRestore = @{
    TerminalJobStatuses       = @('Completed', 'CompletedWithWarnings', 'Failed', 'Cancelled')
    TrustedAccessRole         = 'Microsoft.DataProtection/backupVaults/backup-operator'
    BackupExtensionName       = 'azure-aks-backup'
    BackupExtensionType       = 'microsoft.dataprotection.kubernetes'
    # Namespaces the pipeline must never delete, even if a config lists them.
    ProtectedNamespacePattern = '^(default|kube-.*|aks-.*|azure-.*|calico-system|tigera-operator|gatekeeper-system|dataprotection-microsoft|app-routing-system)$'
    TargetLabelKey            = 'aks-restore/target'
    NamespaceNamePattern      = '^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$'
    VaultTierCriteriaType     = 'KubernetesClusterVaultTierRestoreCriteria'
    OperationalCriteriaType   = 'KubernetesClusterRestoreCriteria'
}

#region Generic helpers

function Get-ObjectPropertyValue {
    <#
    .SYNOPSIS
        StrictMode-safe nested lookup ('a.b.c') over PSCustomObjects and dictionaries.
        Returns -Default when any segment is missing or $null. Wrap array results in @().
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)]
        [AllowNull()]
        [object] $InputObject,

        [Parameter(Mandatory, Position = 1)]
        [string] $Path,

        [Parameter(Position = 2)]
        [AllowNull()]
        [object] $Default = $null
    )

    # Missing values emit nothing (not $null) so that @(Get-ObjectPropertyValue ...) is an empty array.
    $current = $InputObject
    foreach ($segment in $Path.Split('.')) {
        $current = Get-ObjectMemberValue -InputObject $current -Name $segment
        if ($null -eq $current) {
            if ($null -ne $Default) { return $Default }
            return
        }
    }
    return $current
}

function Get-ObjectMemberValue {
    <#
    .SYNOPSIS
        StrictMode-safe single-level member lookup. Use for keys that contain dots
        (for example AKS extension configurationSettings).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)]
        [AllowNull()]
        [object] $InputObject,

        [Parameter(Mandatory, Position = 1)]
        [string] $Name,

        [Parameter(Position = 2)]
        [AllowNull()]
        [object] $Default = $null
    )

    $value = $null
    if ($InputObject -is [System.Collections.IDictionary]) {
        if ($InputObject.Contains($Name)) { $value = $InputObject[$Name] }
    }
    elseif ($null -ne $InputObject) {
        $property = $InputObject.PSObject.Properties[$Name]
        if ($null -ne $property) { $value = $property.Value }
    }
    if ($null -eq $value) { $value = $Default }
    # Emit nothing for $null so @(...) around the call yields an empty array instead of @($null).
    if ($null -ne $value) { return $value }
}

function ConvertTo-ObjectArray {
    <#
    .SYNOPSIS
        Emits the non-null elements of an enumerable (strings and dictionaries as single items). Wrap calls in @().
    #>
    [CmdletBinding()]
    param(
        [Parameter(Position = 0)]
        [AllowNull()]
        [object] $InputObject
    )

    if ($null -eq $InputObject) { return }
    if ($InputObject -is [string] -or $InputObject -is [System.Collections.IDictionary]) { return $InputObject }
    if ($InputObject -is [System.Collections.IEnumerable]) {
        $InputObject | Where-Object { $null -ne $_ }
        return
    }
    return $InputObject
}

function ConvertTo-UtcDateTimeOffset {
    <#
    .SYNOPSIS
        Normalises strings, DateTime (any Kind) and DateTimeOffset values to a UTC DateTimeOffset.
        ConvertFrom-Json already turns ISO-8601 strings into DateTime, so both shapes must be handled.
    #>
    [CmdletBinding()]
    [OutputType([System.DateTimeOffset])]
    param(
        [Parameter(Mandatory, Position = 0)]
        [AllowNull()]
        [AllowEmptyString()]
        [object] $Value
    )

    if ($null -eq $Value) { return $null }
    if ($Value -is [string] -and [string]::IsNullOrWhiteSpace($Value)) { return $null }
    if ($Value -is [System.DateTimeOffset]) { return $Value.ToUniversalTime() }
    if ($Value -is [datetime]) {
        if ($Value.Kind -eq [System.DateTimeKind]::Local) { return ([System.DateTimeOffset]$Value).ToUniversalTime() }
        return [System.DateTimeOffset]::new([datetime]::SpecifyKind($Value, [System.DateTimeKind]::Utc))
    }

    $styles = [System.Globalization.DateTimeStyles]::AssumeUniversal -bor [System.Globalization.DateTimeStyles]::AdjustToUniversal
    $parsed = [System.DateTimeOffset]::MinValue
    if ([System.DateTimeOffset]::TryParse([string]$Value, [System.Globalization.CultureInfo]::InvariantCulture, $styles, [ref] $parsed)) {
        return $parsed.ToUniversalTime()
    }
    throw [System.FormatException]::new("Cannot parse '$Value' as an ISO-8601 date/time.")
}

function ConvertFrom-ArmResourceId {
    <#
    .SYNOPSIS
        Parses an Azure Resource Manager ID into subscription, resource group, type and name.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory, Position = 0)]
        [AllowEmptyString()]
        [string] $ResourceId
    )

    $segments = @($ResourceId.Trim().Trim('/').Split('/'))
    $invalid = "'$ResourceId' is not a valid Azure resource ID (expected /subscriptions/<id>/resourceGroups/<rg>/providers/<namespace>/<type>/<name>)."
    if ($segments.Count -lt 2 -or $segments[0] -ne 'subscriptions' -or [string]::IsNullOrWhiteSpace($segments[1])) {
        throw [System.ArgumentException]::new($invalid)
    }

    $result = [ordered]@{
        Id             = '/' + ($segments -join '/')
        SubscriptionId = $segments[1]
        ResourceGroup  = $null
        ResourceType   = 'Microsoft.Resources/subscriptions'
        Name           = $segments[1]
    }

    if ($segments.Count -eq 2) { return [pscustomobject]$result }
    if ($segments.Count -lt 4 -or $segments[2] -ne 'resourceGroups') { throw [System.ArgumentException]::new($invalid) }

    $result.ResourceGroup = $segments[3]
    $result.ResourceType = 'Microsoft.Resources/resourceGroups'
    $result.Name = $segments[3]
    if ($segments.Count -eq 4) { return [pscustomobject]$result }

    if ($segments.Count -lt 8 -or ($segments.Count % 2) -ne 0 -or $segments[4] -ne 'providers') {
        throw [System.ArgumentException]::new($invalid)
    }
    $types = for ($i = 6; $i -lt $segments.Count; $i += 2) { $segments[$i] }
    $result.ResourceType = $segments[5] + '/' + (@($types) -join '/')
    $result.Name = $segments[$segments.Count - 1]
    return [pscustomobject]$result
}

function Test-ArmResourceIdEqual {
    <#
    .SYNOPSIS
        Case-insensitive ARM ID comparison (ARM returns mixed casing, e.g. resourcegroups vs resourceGroups).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Position = 0)][AllowNull()][AllowEmptyString()][string] $ReferenceId,
        [Parameter(Position = 1)][AllowNull()][AllowEmptyString()][string] $DifferenceId
    )

    if ([string]::IsNullOrWhiteSpace($ReferenceId) -or [string]::IsNullOrWhiteSpace($DifferenceId)) { return $false }
    return [string]::Equals($ReferenceId.Trim().TrimEnd('/'), $DifferenceId.Trim().TrimEnd('/'), [System.StringComparison]::OrdinalIgnoreCase)
}

function New-AksRestoreIssue {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Pure object constructor; changes no state.')]
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][ValidateSet('Error', 'Warning')][string] $Severity,
        [Parameter(Mandatory)][string] $Code,
        [Parameter(Mandatory)][string] $Message,
        [AllowEmptyString()][string] $Remediation = ''
    )

    [pscustomobject]@{
        PSTypeName  = 'AksRestore.Issue'
        Severity    = $Severity
        Code        = $Code
        Message     = $Message
        Remediation = $Remediation
    }
}

#endregion

#region Recovery point selection (n-1)

function ConvertFrom-RecoveryPointSelection {
    <#
    .SYNOPSIS
        Maps 'config' | 'n' | 'n-<k>' to an offset from the newest eligible recovery point ($null = use config).
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param([Parameter(Mandatory)][AllowEmptyString()][string] $Selection)

    $value = $Selection.Trim().ToLowerInvariant()
    if ($value -in @('', 'config')) { return $null }
    if ($value -eq 'n') { return 0 }
    if ($value -match '^n-(\d{1,2})$') { return [int]$Matches[1] }
    throw [System.ArgumentException]::new("Invalid recovery point selection '$Selection'. Use 'config', 'n' (latest) or 'n-<k>' (for example 'n-1').")
}

function Resolve-PinnedRecoveryPointId {
    <#
    .SYNOPSIS
        Returns $null for 'auto'/empty, otherwise a validated recovery point ID (defends against injection via pipeline parameters).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Position = 0)][AllowNull()][AllowEmptyString()][string] $Value)

    if ([string]::IsNullOrWhiteSpace($Value) -or $Value.Trim() -ieq 'auto') { return $null }
    $trimmed = $Value.Trim()
    if ($trimmed -notmatch '^[A-Za-z0-9][A-Za-z0-9_-]{0,127}$') {
        throw [System.ArgumentException]::new("Recovery point ID '$trimmed' is not valid. Expected the recovery point name (letters, digits, '-' or '_'), for example 70df127dc4c441c199fb02dd1dd59536.")
    }
    return $trimmed
}

function Get-EligibleRecoveryPoint {
    <#
    .SYNOPSIS
        Filters recovery points to those restorable from the requested tier and sorts them newest first.
        Eligible = the tier copy exists, is COMMITTED and visible, and the recovery point is Completed
        (Partial points are excluded unless -AllowPartial).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][AllowNull()][object[]] $RecoveryPoint,
        [Parameter(Mandatory)][ValidateSet('OperationalStore', 'VaultStore')][string] $DataStore,
        [switch] $AllowPartial
    )

    $eligible = foreach ($point in @(ConvertTo-ObjectArray $RecoveryPoint)) {
        $store = @(Get-ObjectPropertyValue $point 'properties.recoveryPointDataStoresDetails') |
            Where-Object { [string](Get-ObjectPropertyValue $_ 'type' '') -eq $DataStore } |
            Select-Object -First 1
        if ($null -eq $store) { continue }
        if (-not [bool](Get-ObjectPropertyValue $store 'visible' $true)) { continue }
        if ([string](Get-ObjectPropertyValue $store 'state' 'COMMITTED') -ne 'COMMITTED') { continue }

        $state = [string](Get-ObjectPropertyValue $point 'properties.recoveryPointState' 'Completed')
        if ($state -ne 'Completed' -and -not $AllowPartial) { continue }

        $time = ConvertTo-UtcDateTimeOffset (Get-ObjectPropertyValue $point 'properties.recoveryPointTime')
        if ($null -eq $time) { continue }

        [pscustomobject]@{
            PSTypeName          = 'AksRestore.RecoveryPoint'
            Id                  = [string](Get-ObjectPropertyValue $point 'name' (Get-ObjectPropertyValue $point 'properties.recoveryPointId' ''))
            Time                = $time
            State               = $state
            Type                = [string](Get-ObjectPropertyValue $point 'properties.recoveryPointType' '')
            DataStore           = $DataStore
            DataStoreExpiryTime = ConvertTo-UtcDateTimeOffset (Get-ObjectPropertyValue $store 'expiryTime')
            PolicyName          = [string](Get-ObjectPropertyValue $point 'properties.policyName' '')
        }
    }

    # Newest first; ties broken by ID so selection is deterministic.
    @($eligible) | Sort-Object -Property @{ Expression = { $_.Time }; Descending = $true }, @{ Expression = { $_.Id }; Descending = $false }
}

function Select-AksRecoveryPoint {
    <#
    .SYNOPSIS
        Selects the recovery point to restore: n-<Offset> of the eligible points (n = newest), or a pinned ID.
        Throws with an actionable message when the selection is impossible or the point is too old.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][AllowNull()][object[]] $RecoveryPoint,
        [Parameter(Mandatory)][ValidateSet('OperationalStore', 'VaultStore')][string] $DataStore,
        [ValidateRange(0, 50)][int] $Offset = 1,
        [AllowNull()][AllowEmptyString()][string] $PinnedRecoveryPointId,
        [switch] $AllowPartial,
        [AllowNull()][System.Nullable[int]] $MaxAgeHours,
        [System.DateTimeOffset] $Now = [System.DateTimeOffset]::UtcNow
    )

    $all = @(ConvertTo-ObjectArray $RecoveryPoint)
    $eligible = @(Get-EligibleRecoveryPoint -RecoveryPoint $all -DataStore $DataStore -AllowPartial:$AllowPartial)
    if ($eligible.Count -eq 0) {
        $partial = if ($AllowPartial) { '' } else { ' and the recovery point state is Completed' }
        throw [System.InvalidOperationException]::new("No eligible recovery points in '$DataStore' ($($all.Count) listed). A point is eligible when its $DataStore copy is COMMITTED and visible$partial.")
    }

    if (-not [string]::IsNullOrWhiteSpace($PinnedRecoveryPointId)) {
        $mode = 'pinned'
        $index = -1
        for ($i = 0; $i -lt $eligible.Count; $i++) {
            if ($eligible[$i].Id -ieq $PinnedRecoveryPointId) { $index = $i; break }
        }
        if ($index -lt 0) {
            throw [System.InvalidOperationException]::new("Pinned recovery point '$PinnedRecoveryPointId' is not an eligible recovery point in '$DataStore'. Run plan-only with selection 'n' to list eligible points.")
        }
    }
    else {
        $mode = 'offset'
        $index = $Offset
        if ($index -ge $eligible.Count) {
            throw [System.InvalidOperationException]::new("Requested recovery point n-$Offset but only $($eligible.Count) eligible recovery point(s) exist in '$DataStore'. n-$Offset needs at least $($Offset + 1).")
        }
    }

    $selected = $eligible[$index]
    $ageHours = [math]::Round(($Now - $selected.Time).TotalHours, 1)
    if ($null -ne $MaxAgeHours -and $ageHours -gt $MaxAgeHours) {
        throw [System.InvalidOperationException]::new("Selected recovery point '$($selected.Id)' ($($selected.Time.ToString('u'))) is $ageHours hours old, which exceeds maxAgeHours=$MaxAgeHours. Backups may have stopped - check the backup instance and backup jobs.")
    }

    $candidateCount = [math]::Min($eligible.Count, [math]::Max(5, $index + 1))
    $candidates = for ($i = 0; $i -lt $candidateCount; $i++) {
        [pscustomobject]@{
            Label    = if ($i -eq 0) { 'n' } else { "n-$i" }
            Id       = $eligible[$i].Id
            Time     = $eligible[$i].Time
            Selected = ($i -eq $index)
        }
    }

    [pscustomobject]@{
        PSTypeName    = 'AksRestore.RecoveryPointSelection'
        Mode          = $mode
        Offset        = $index
        Label         = if ($index -eq 0) { 'n' } else { "n-$index" }
        RecoveryPoint = $selected
        AgeHours      = $ageHours
        EligibleCount = $eligible.Count
        Candidates    = @($candidates)
    }
}

#endregion

#region Configuration

function ConvertTo-StringMap {
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param([Parameter(Position = 0)][AllowNull()][object] $InputObject)

    $map = [ordered]@{}
    if ($null -eq $InputObject) { return $map }
    if ($InputObject -is [System.Collections.IDictionary]) {
        foreach ($key in $InputObject.Keys) { $map[[string]$key] = [string]$InputObject[$key] }
    }
    else {
        foreach ($property in $InputObject.PSObject.Properties) { $map[$property.Name] = [string]$property.Value }
    }
    return $map
}

function ConvertTo-NamespacedReference {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Position = 0)][AllowNull()][object] $InputObject)

    if ($null -eq $InputObject) { return $null }
    [pscustomobject]@{
        name      = [string](Get-ObjectPropertyValue $InputObject 'name' '')
        namespace = [string](Get-ObjectPropertyValue $InputObject 'namespace' '')
    }
}

function Resolve-AksRestoreConfiguration {
    <#
    .SYNOPSIS
        Applies defaults to a parsed target configuration so downstream code never probes for optional fields.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory, Position = 0)][object] $Configuration)

    $c = $Configuration
    $restore = Get-ObjectPropertyValue $c 'restore'
    $maxAge = Get-ObjectPropertyValue $c 'recoveryPoint.maxAgeHours'
    $staging = Get-ObjectPropertyValue $c 'staging'
    $resourceModifier = Get-ObjectPropertyValue $restore 'resourceModifierReference'

    [pscustomobject]@{
        PSTypeName                  = 'AksRestore.Configuration'
        name                        = [string](Get-ObjectPropertyValue $c 'name' '')
        description                 = [string](Get-ObjectPropertyValue $c 'description' '')
        backupVault                 = [pscustomobject]@{
            subscriptionId = [string](Get-ObjectPropertyValue $c 'backupVault.subscriptionId' '')
            resourceGroup  = [string](Get-ObjectPropertyValue $c 'backupVault.resourceGroup' '')
            name           = [string](Get-ObjectPropertyValue $c 'backupVault.name' '')
        }
        backupInstanceName          = [string](Get-ObjectPropertyValue $c 'backupInstanceName' '')
        targetClusterResourceId     = [string](Get-ObjectPropertyValue $c 'targetClusterResourceId' '')
        sourceDataStore             = [string](Get-ObjectPropertyValue $c 'sourceDataStore' '')
        useSecondaryRegion          = [bool](Get-ObjectPropertyValue $c 'useSecondaryRegion' $false)
        allowRestoreToSourceCluster = [bool](Get-ObjectPropertyValue $c 'allowRestoreToSourceCluster' $false)
        staging                     = if ($null -eq $staging) { $null } else {
            [pscustomobject]@{
                resourceGroupId  = [string](Get-ObjectPropertyValue $staging 'resourceGroupId' '')
                storageAccountId = [string](Get-ObjectPropertyValue $staging 'storageAccountId' '')
            }
        }
        recoveryPoint               = [pscustomobject]@{
            offset       = [int](Get-ObjectPropertyValue $c 'recoveryPoint.offset' 1)
            maxAgeHours  = if ($null -eq $maxAge) { $null } else { [int]$maxAge }
            allowPartial = [bool](Get-ObjectPropertyValue $c 'recoveryPoint.allowPartial' $false)
        }
        restore                     = [pscustomobject]@{
            includedNamespaces           = @(@(Get-ObjectPropertyValue $restore 'includedNamespaces') | ForEach-Object { [string]$_ })
            excludedNamespaces           = @(@(Get-ObjectPropertyValue $restore 'excludedNamespaces') | ForEach-Object { [string]$_ })
            includedResourceTypes        = @(@(Get-ObjectPropertyValue $restore 'includedResourceTypes') | ForEach-Object { [string]$_ })
            excludedResourceTypes        = @(@(Get-ObjectPropertyValue $restore 'excludedResourceTypes') | ForEach-Object { [string]$_ })
            labelSelectors               = @(@(Get-ObjectPropertyValue $restore 'labelSelectors') | ForEach-Object { [string]$_ })
            namespaceMappings            = ConvertTo-StringMap (Get-ObjectPropertyValue $restore 'namespaceMappings')
            includeClusterScopeResources = [bool](Get-ObjectPropertyValue $restore 'includeClusterScopeResources' $true)
            conflictPolicy               = [string](Get-ObjectPropertyValue $restore 'conflictPolicy' 'Skip')
            persistentVolumeRestoreMode  = [string](Get-ObjectPropertyValue $restore 'persistentVolumeRestoreMode' 'RestoreWithVolumeData')
            restoreHookReferences        = @(@(Get-ObjectPropertyValue $restore 'restoreHookReferences') | ForEach-Object { ConvertTo-NamespacedReference $_ })
            resourceModifierReference    = ConvertTo-NamespacedReference $resourceModifier
        }
        kubernetes                  = [pscustomobject]@{
            enabled              = [bool](Get-ObjectPropertyValue $c 'kubernetes.enabled' $true)
            cleanupBeforeRestore = [bool](Get-ObjectPropertyValue $c 'kubernetes.cleanupBeforeRestore' $false)
            verification         = [pscustomobject]@{
                enabled         = [bool](Get-ObjectPropertyValue $c 'kubernetes.verification.enabled' $true)
                timeoutMinutes  = [int](Get-ObjectPropertyValue $c 'kubernetes.verification.timeoutMinutes' 20)
                requirePvcBound = [bool](Get-ObjectPropertyValue $c 'kubernetes.verification.requirePvcBound' $true)
            }
        }
        restoreJob                  = [pscustomobject]@{
            timeoutMinutes      = [int](Get-ObjectPropertyValue $c 'restoreJob.timeoutMinutes' 180)
            pollIntervalSeconds = [int](Get-ObjectPropertyValue $c 'restoreJob.pollIntervalSeconds' 30)
            failOnWarnings      = [bool](Get-ObjectPropertyValue $c 'restoreJob.failOnWarnings' $false)
        }
    }
}

function Get-AksRestoreTargetNamespace {
    <#
    .SYNOPSIS
        Namespace names as they will exist on the target cluster (includedNamespaces after namespaceMappings).
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param([Parameter(Mandatory, Position = 0)][object] $Restore)

    $mappings = ConvertTo-StringMap (Get-ObjectPropertyValue $Restore 'namespaceMappings')
    $result = foreach ($namespace in @(Get-ObjectPropertyValue $Restore 'includedNamespaces')) {
        if ($mappings.Contains([string]$namespace) -and -not [string]::IsNullOrWhiteSpace($mappings[[string]$namespace])) {
            $mappings[[string]$namespace]
        }
        else {
            [string]$namespace
        }
    }
    return $result
}

function Get-ProtectedNamespace {
    [CmdletBinding()]
    [OutputType([object[]])]
    param([Parameter(Position = 0)][AllowNull()][AllowEmptyCollection()][string[]] $Namespace)

    @($Namespace) | Where-Object { $_ -match $script:AksRestore.ProtectedNamespacePattern }
}

function Test-AksRestoreConfiguration {
    <#
    .SYNOPSIS
        Cross-field validation that JSON schema cannot express. Returns AksRestore.Issue objects.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param([Parameter(Mandatory, Position = 0)][pscustomobject] $Configuration)

    $c = $Configuration
    $issues = [System.Collections.Generic.List[object]]::new()
    $fail = { param($code, $message) $issues.Add((New-AksRestoreIssue -Severity Error -Code $code -Message $message)) }

    foreach ($field in 'name', 'backupInstanceName', 'targetClusterResourceId', 'sourceDataStore') {
        if ([string]::IsNullOrWhiteSpace([string]$c.$field)) { & $fail 'ConfigMissingField' "Configuration field '$field' is required." }
    }
    foreach ($field in 'subscriptionId', 'resourceGroup', 'name') {
        if ([string]::IsNullOrWhiteSpace([string]$c.backupVault.$field)) { & $fail 'ConfigMissingField' "Configuration field 'backupVault.$field' is required." }
    }

    if (-not [string]::IsNullOrWhiteSpace($c.targetClusterResourceId)) {
        try {
            $target = ConvertFrom-ArmResourceId $c.targetClusterResourceId
            if ($target.ResourceType -ne 'Microsoft.ContainerService/managedClusters') {
                & $fail 'ConfigInvalidTarget' "targetClusterResourceId must be a Microsoft.ContainerService/managedClusters ID (got '$($target.ResourceType)')."
            }
        }
        catch { & $fail 'ConfigInvalidTarget' $_.Exception.Message }
    }

    switch ($c.sourceDataStore) {
        'VaultStore' {
            if ($null -eq $c.staging -or [string]::IsNullOrWhiteSpace($c.staging.resourceGroupId) -or [string]::IsNullOrWhiteSpace($c.staging.storageAccountId)) {
                & $fail 'ConfigStagingRequired' 'VaultStore restores need staging.resourceGroupId and staging.storageAccountId (resources are hydrated there before restore).'
            }
            else {
                foreach ($pair in @(@('staging.resourceGroupId', $c.staging.resourceGroupId, 'Microsoft.Resources/resourceGroups'), @('staging.storageAccountId', $c.staging.storageAccountId, 'Microsoft.Storage/storageAccounts'))) {
                    try {
                        $parsed = ConvertFrom-ArmResourceId $pair[1]
                        if ($parsed.ResourceType -ne $pair[2]) { & $fail 'ConfigInvalidStaging' "$($pair[0]) must be a $($pair[2]) ID (got '$($parsed.ResourceType)')." }
                    }
                    catch { & $fail 'ConfigInvalidStaging' "$($pair[0]): $($_.Exception.Message)" }
                }
            }
        }
        'OperationalStore' {
            if ($null -ne $c.staging) { & $fail 'ConfigStagingNotAllowed' 'staging is only valid when sourceDataStore is VaultStore.' }
            if ($c.useSecondaryRegion) { & $fail 'ConfigSecondaryRegionNeedsVault' 'useSecondaryRegion (cross-region restore) requires sourceDataStore VaultStore.' }
        }
        default { & $fail 'ConfigInvalidDataStore' "sourceDataStore must be OperationalStore or VaultStore (got '$($c.sourceDataStore)')." }
    }

    $included = @($c.restore.includedNamespaces)
    $excluded = @($c.restore.excludedNamespaces)
    if ($included.Count -eq 0) {
        & $fail 'ConfigNoNamespaces' 'restore.includedNamespaces must list at least one namespace; restoring a whole cluster implicitly is not allowed.'
    }
    $mappingTargets = @($c.restore.namespaceMappings.Values)
    foreach ($namespace in @($included + $excluded + $mappingTargets + @($c.restore.namespaceMappings.Keys))) {
        if ([string]$namespace -cnotmatch $script:AksRestore.NamespaceNamePattern) {
            & $fail 'ConfigInvalidNamespace' "'$namespace' is not a valid Kubernetes namespace name (RFC 1123 label)."
        }
    }
    $duplicates = @($included | Group-Object | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name })
    if ($duplicates.Count -gt 0) { & $fail 'ConfigDuplicateNamespace' "restore.includedNamespaces contains duplicates: $($duplicates -join ', ')." }
    foreach ($key in @($c.restore.namespaceMappings.Keys)) {
        if ($included -notcontains $key) { & $fail 'ConfigMappingNotIncluded' "namespaceMappings source '$key' is not listed in restore.includedNamespaces." }
    }
    $overlap = @($included | Where-Object { $excluded -contains $_ })
    if ($overlap.Count -gt 0) { & $fail 'ConfigNamespaceOverlap' "Namespaces are both included and excluded: $($overlap -join ', ')." }

    $targets = @(Get-AksRestoreTargetNamespace $c.restore)
    $targetDuplicates = @($targets | Group-Object | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name })
    if ($targetDuplicates.Count -gt 0) { & $fail 'ConfigMappingCollision' "Several source namespaces map to the same target namespace: $($targetDuplicates -join ', ')." }

    if ($c.restore.conflictPolicy -notin @('Skip', 'Patch')) { & $fail 'ConfigInvalidConflictPolicy' "restore.conflictPolicy must be Skip or Patch (got '$($c.restore.conflictPolicy)')." }
    if ($c.restore.persistentVolumeRestoreMode -notin @('RestoreWithVolumeData', 'RestoreWithoutVolumeData')) {
        & $fail 'ConfigInvalidVolumeMode' "restore.persistentVolumeRestoreMode must be RestoreWithVolumeData or RestoreWithoutVolumeData (got '$($c.restore.persistentVolumeRestoreMode)')."
    }

    if ($c.recoveryPoint.offset -lt 0 -or $c.recoveryPoint.offset -gt 50) { & $fail 'ConfigInvalidOffset' 'recoveryPoint.offset must be between 0 (latest) and 50.' }
    if ($null -ne $c.recoveryPoint.maxAgeHours -and $c.recoveryPoint.maxAgeHours -lt 1) { & $fail 'ConfigInvalidMaxAge' 'recoveryPoint.maxAgeHours must be at least 1 when set.' }

    if ($c.kubernetes.cleanupBeforeRestore) {
        if (-not $c.kubernetes.enabled) { & $fail 'ConfigCleanupNeedsKubernetes' 'kubernetes.cleanupBeforeRestore requires kubernetes.enabled = true.' }
        if ($c.allowRestoreToSourceCluster) { & $fail 'ConfigCleanupOnSource' 'kubernetes.cleanupBeforeRestore cannot be combined with allowRestoreToSourceCluster.' }
        $protected = @(Get-ProtectedNamespace $targets)
        if ($protected.Count -gt 0) { & $fail 'ConfigCleanupProtectedNamespace' "Cleanup would delete protected namespaces: $($protected -join ', ')." }
    }

    if ($c.restoreJob.timeoutMinutes -lt 5 -or $c.restoreJob.timeoutMinutes -gt 300) { & $fail 'ConfigInvalidTimeout' 'restoreJob.timeoutMinutes must be between 5 and 300 (the Restore job itself times out after 360 minutes).' }
    if ($c.restoreJob.pollIntervalSeconds -lt 10 -or $c.restoreJob.pollIntervalSeconds -gt 600) { & $fail 'ConfigInvalidPollInterval' 'restoreJob.pollIntervalSeconds must be between 10 and 600.' }
    if ($c.kubernetes.verification.timeoutMinutes -lt 1 -or $c.kubernetes.verification.timeoutMinutes -gt 120) { & $fail 'ConfigInvalidTimeout' 'kubernetes.verification.timeoutMinutes must be between 1 and 120.' }

    return $issues.ToArray()
}

#endregion

#region Restore request

function ConvertTo-AksRestoreCriterion {
    <#
    .SYNOPSIS
        Applies the target configuration to the CLI-generated restore criteria template
        (az dataprotection backup-instance initialize-restoreconfig). Returns a new object; the template is not mutated.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][object] $Template,
        [Parameter(Mandatory)][pscustomobject] $Configuration
    )

    $criteria = $Template | ConvertTo-Json -Depth 20 | ConvertFrom-Json -Depth 20
    $restore = $Configuration.restore
    $listOrNull = { param($items) if (@($items).Count -eq 0) { $null } else { , @($items) } }
    $set = { param($name, $value) $criteria | Add-Member -NotePropertyName $name -NotePropertyValue $value -Force }

    $isVault = $Configuration.sourceDataStore -eq 'VaultStore'
    & $set 'object_type' $(if ($isVault) { $script:AksRestore.VaultTierCriteriaType } else { $script:AksRestore.OperationalCriteriaType })
    & $set 'staging_resource_group_id' $(if ($isVault) { $Configuration.staging.resourceGroupId } else { $null })
    & $set 'staging_storage_account_id' $(if ($isVault) { $Configuration.staging.storageAccountId } else { $null })
    & $set 'included_namespaces' (& $listOrNull $restore.includedNamespaces)
    & $set 'excluded_namespaces' (& $listOrNull $restore.excludedNamespaces)
    & $set 'included_resource_types' (& $listOrNull $restore.includedResourceTypes)
    & $set 'excluded_resource_types' (& $listOrNull $restore.excludedResourceTypes)
    & $set 'label_selectors' (& $listOrNull $restore.labelSelectors)
    & $set 'namespace_mappings' $(if ($restore.namespaceMappings.Count -eq 0) { $null } else { [pscustomobject]$restore.namespaceMappings })
    & $set 'include_cluster_scope_resources' ([bool]$restore.includeClusterScopeResources)
    & $set 'conflict_policy' $restore.conflictPolicy
    & $set 'persistent_volume_restore_mode' $restore.persistentVolumeRestoreMode
    & $set 'restore_hook_references' (& $listOrNull $restore.restoreHookReferences)
    & $set 'resource_modifier_reference' $restore.resourceModifierReference
    return $criteria
}

function Test-AksRestoreRequest {
    <#
    .SYNOPSIS
        Defensive consistency check of the CLI-built restore request before it is validated or triggered.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)][object] $Request,
        [Parameter(Mandatory)][string] $RecoveryPointId,
        [Parameter(Mandatory)][string] $RestoreLocation,
        [Parameter(Mandatory)][ValidateSet('OperationalStore', 'VaultStore')][string] $DataStore,
        [Parameter(Mandatory)][string] $TargetClusterId
    )

    $issues = [System.Collections.Generic.List[object]]::new()
    $fail = { param($message) $issues.Add((New-AksRestoreIssue -Severity Error -Code 'RequestMismatch' -Message $message)) }

    if ([string](Get-ObjectPropertyValue $Request 'object_type' '') -ne 'AzureBackupRecoveryPointBasedRestoreRequest') { & $fail 'Restore request object_type is not AzureBackupRecoveryPointBasedRestoreRequest.' }
    if ([string](Get-ObjectPropertyValue $Request 'recovery_point_id' '') -ne $RecoveryPointId) { & $fail "Restore request recovery_point_id does not match the selected recovery point '$RecoveryPointId'." }
    if ([string](Get-ObjectPropertyValue $Request 'source_data_store_type' '') -ne $DataStore) { & $fail "Restore request source_data_store_type is not '$DataStore'." }
    if ([string](Get-ObjectPropertyValue $Request 'restore_target_info.restore_location' '') -ne $RestoreLocation) { & $fail "Restore request restore_location is not the target cluster region '$RestoreLocation'." }
    if (-not (Test-ArmResourceIdEqual (Get-ObjectPropertyValue $Request 'restore_target_info.datasource_info.resource_id') $TargetClusterId)) { & $fail 'Restore request target resource_id is not the configured target cluster.' }

    $criteria = @(Get-ObjectPropertyValue $Request 'restore_target_info.restore_criteria')
    if ($criteria.Count -ne 1) {
        & $fail "Restore request must contain exactly one restore criteria entry (found $($criteria.Count))."
    }
    else {
        $expectedType = if ($DataStore -eq 'VaultStore') { $script:AksRestore.VaultTierCriteriaType } else { $script:AksRestore.OperationalCriteriaType }
        if ([string](Get-ObjectPropertyValue $criteria[0] 'object_type' '') -ne $expectedType) { & $fail "Restore criteria object_type must be '$expectedType' for $DataStore." }
        if ($DataStore -eq 'VaultStore' -and ([string]::IsNullOrWhiteSpace([string](Get-ObjectPropertyValue $criteria[0] 'staging_resource_group_id' '')) -or [string]::IsNullOrWhiteSpace([string](Get-ObjectPropertyValue $criteria[0] 'staging_storage_account_id' '')))) {
            & $fail 'Vault-tier restore criteria must carry staging_resource_group_id and staging_storage_account_id.'
        }
    }
    return $issues.ToArray()
}

#endregion

#region Target readiness (preflight)

function Get-AksBackupExtensionStatus {
    <#
    .SYNOPSIS
        Interprets the Microsoft.KubernetesConfiguration/extensions resource of the AKS backup extension.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Position = 0)][AllowNull()][object] $Extension)

    $status = [ordered]@{
        Installed         = $false
        Healthy           = $false
        ExtensionType     = $null
        ProvisioningState = $null
        PrincipalId       = $null
        StorageAccountId  = $null
        BlobContainer     = $null
    }
    if ($null -eq $Extension) { return [pscustomobject]$status }

    $settings = Get-ObjectPropertyValue $Extension 'properties.configurationSettings'
    $prefix = 'configuration.backupStorageLocation.'
    $subscription = [string](Get-ObjectMemberValue $settings ($prefix + 'config.subscriptionId') '')
    $resourceGroup = [string](Get-ObjectMemberValue $settings ($prefix + 'config.resourceGroup') '')
    $account = [string](Get-ObjectMemberValue $settings ($prefix + 'config.storageAccount') '')

    $status.Installed = $true
    $status.ExtensionType = [string](Get-ObjectPropertyValue $Extension 'properties.extensionType' '')
    $status.ProvisioningState = [string](Get-ObjectPropertyValue $Extension 'properties.provisioningState' '')
    $status.PrincipalId = [string](Get-ObjectPropertyValue $Extension 'properties.aksAssignedIdentity.principalId' '')
    $status.BlobContainer = [string](Get-ObjectMemberValue $settings ($prefix + 'bucket') '')
    if ($subscription -and $resourceGroup -and $account) {
        $status.StorageAccountId = "/subscriptions/$subscription/resourceGroups/$resourceGroup/providers/Microsoft.Storage/storageAccounts/$account"
    }
    $status.Healthy = ($status.ProvisioningState -eq 'Succeeded') -and ($status.ExtensionType -eq $script:AksRestore.BackupExtensionType)
    return [pscustomobject]$status
}

function Test-TrustedAccessBinding {
    <#
    .SYNOPSIS
        True when a trusted access role binding grants the vault the backup-operator role on the cluster.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Position = 0)][AllowNull()][AllowEmptyCollection()][object[]] $Binding,
        [Parameter(Mandatory, Position = 1)][string] $VaultId
    )

    foreach ($item in @(ConvertTo-ObjectArray $Binding)) {
        $source = [string](Get-ObjectPropertyValue $item 'sourceResourceId' (Get-ObjectPropertyValue $item 'properties.sourceResourceId' ''))
        $roles = @(Get-ObjectPropertyValue $item 'roles') + @(Get-ObjectPropertyValue $item 'properties.roles')
        if ((Test-ArmResourceIdEqual $source $VaultId) -and ($roles -contains $script:AksRestore.TrustedAccessRole)) { return $true }
    }
    return $false
}

function Get-TrustedAccessBindingName {
    <#
    .SYNOPSIS
        Deterministic trusted access binding name for a vault (idempotent bootstrap; max 24 characters).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory, Position = 0)][string] $VaultId)

    $bytes = [System.Text.Encoding]::UTF8.GetBytes($VaultId.Trim().TrimEnd('/').ToLowerInvariant())
    $hash = [System.Security.Cryptography.SHA256]::HashData($bytes)
    return 'aksrestore-' + ([System.Convert]::ToHexString($hash).Substring(0, 8).ToLowerInvariant())
}

function Get-AksClusterIdentityPrincipalId {
    <#
    .SYNOPSIS
        Principal ID of the AKS control-plane identity (system- or user-assigned).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory, Position = 0)][object] $Cluster)

    $type = [string](Get-ObjectPropertyValue $Cluster 'identity.type' '')
    if ($type -match 'UserAssigned') {
        $identities = Get-ObjectPropertyValue $Cluster 'identity.userAssignedIdentities'
        if ($null -ne $identities) {
            $entries = @(if ($identities -is [System.Collections.IDictionary]) { $identities.Values } else { $identities.PSObject.Properties | ForEach-Object { $_.Value } })
            if ($entries.Count -gt 0) { return [string](Get-ObjectPropertyValue $entries[0] 'principalId' '') }
        }
    }
    return [string](Get-ObjectPropertyValue $Cluster 'identity.principalId' '')
}

function Test-AksRestorePreflight {
    <#
    .SYNOPSIS
        Evaluates everything that must be true before a restore can succeed. Returns AksRestore.Issue objects.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)][pscustomobject] $Configuration,
        [Parameter(Mandatory)][string] $VaultId,
        [AllowNull()][object] $BackupInstance,
        [AllowNull()][object] $TargetCluster,
        [AllowNull()][object] $BackupExtension,
        [AllowNull()][AllowEmptyCollection()][object[]] $TrustedAccessBinding
    )

    $issues = [System.Collections.Generic.List[object]]::new()
    $add = { param($severity, $code, $message, $remediation) $issues.Add((New-AksRestoreIssue -Severity $severity -Code $code -Message $message -Remediation ([string]$remediation))) }
    $target = ConvertFrom-ArmResourceId $Configuration.targetClusterResourceId

    if ($null -eq $BackupInstance) {
        & $add Error 'BackupInstanceNotFound' "Backup instance '$($Configuration.backupInstanceName)' was not found in vault '$($Configuration.backupVault.name)'." 'Use the instance name (it contains a GUID), not the friendly name: az dataprotection backup-instance list -g <rg> --vault-name <vault> --query "[].name"'
    }
    else {
        $protectionState = [string](Get-ObjectPropertyValue $BackupInstance 'properties.currentProtectionState' '')
        if ($protectionState -and $protectionState -ne 'ProtectionConfigured') {
            & $add Warning 'ProtectionNotConfigured' "Backup instance protection state is '$protectionState': no new backups are being taken, so only retained recovery points can be restored." ''
        }
        $sourceId = [string](Get-ObjectPropertyValue $BackupInstance 'properties.dataSourceInfo.resourceID' '')
        if (Test-ArmResourceIdEqual $sourceId $Configuration.targetClusterResourceId) {
            if ($Configuration.kubernetes.cleanupBeforeRestore) {
                & $add Error 'CleanupOnSourceCluster' 'The target cluster is the protected source cluster; namespace cleanup is never allowed there.' 'Point targetClusterResourceId at a separate restore/DR cluster.'
            }
            elseif (-not $Configuration.allowRestoreToSourceCluster) {
                & $add Error 'TargetIsSourceCluster' 'The target cluster is the protected source cluster.' 'Use a separate restore cluster, or set allowRestoreToSourceCluster=true for a deliberate original-location restore.'
            }
            else {
                & $add Warning 'RestoreToSourceCluster' 'Restoring into the protected source cluster (allowRestoreToSourceCluster=true).' ''
            }
        }
    }

    if ($null -eq $TargetCluster) {
        & $add Error 'TargetClusterNotFound' "Target cluster '$($target.Name)' was not found or is not readable by the pipeline identity." 'Check targetClusterResourceId and the pipeline identity role assignment on the cluster.'
    }
    else {
        $provisioning = [string](Get-ObjectPropertyValue $TargetCluster 'provisioningState' '')
        $power = [string](Get-ObjectPropertyValue $TargetCluster 'powerState.code' '')
        if ($provisioning -ne 'Succeeded') {
            & $add Error 'TargetClusterNotReady' "Target cluster provisioning state is '$provisioning' (expected Succeeded)." 'Wait for the in-flight cluster operation to finish, then rerun.'
        }
        if ($power -ne 'Running') {
            & $add Error 'TargetClusterNotRunning' "Target cluster power state is '$power' (expected Running)." "Start it: az aks start -g $($target.ResourceGroup) -n $($target.Name)"
        }
        if ($Configuration.kubernetes.enabled -and [bool](Get-ObjectPropertyValue $TargetCluster 'apiServerAccessProfile.enablePrivateCluster' $false)) {
            & $add Warning 'PrivateCluster' 'Target cluster has a private API server: kubectl-based cleanup/verification needs an agent pool with network line of sight (self-hosted or Managed DevOps Pool).' ''
        }
    }

    $extension = Get-AksBackupExtensionStatus $BackupExtension
    if (-not $extension.Installed) {
        & $add Error 'BackupExtensionMissing' "The Azure Backup extension ($($script:AksRestore.BackupExtensionName)) is not installed on the target cluster." "az k8s-extension create --name $($script:AksRestore.BackupExtensionName) --extension-type $($script:AksRestore.BackupExtensionType) --scope cluster --cluster-type managedClusters --cluster-name $($target.Name) --resource-group $($target.ResourceGroup) --release-train stable --configuration-settings blobContainer=<container> storageAccount=<account> storageAccountResourceGroup=<rg> storageAccountSubscriptionId=<subscription>"
    }
    elseif (-not $extension.Healthy) {
        & $add Error 'BackupExtensionUnhealthy' "The backup extension provisioning state is '$($extension.ProvisioningState)' (type '$($extension.ExtensionType)')." 'Inspect the extension in the portal or with az k8s-extension show, fix it, then rerun.'
    }

    if (-not (Test-TrustedAccessBinding -Binding $TrustedAccessBinding -VaultId $VaultId)) {
        & $add Error 'TrustedAccessMissing' 'Trusted access between the Backup vault and the target cluster is not configured.' "az aks trustedaccess rolebinding create -g $($target.ResourceGroup) --cluster-name $($target.Name) -n $(Get-TrustedAccessBindingName $VaultId) --source-resource-id $VaultId --roles $($script:AksRestore.TrustedAccessRole)"
    }

    return $issues.ToArray()
}

#endregion

#region Restore job tracking

function Get-DataProtectionJobId {
    <#
    .SYNOPSIS
        Extracts the job GUID from a restore trigger response (OperationJobExtendedInfo.jobId may be a GUID or an ARM ID).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Position = 0)][AllowNull()][object] $TriggerResponse)

    $jobId = [string](Get-ObjectPropertyValue $TriggerResponse 'jobId' (Get-ObjectPropertyValue $TriggerResponse 'properties.jobId' ''))
    if ([string]::IsNullOrWhiteSpace($jobId)) { return $null }
    $segments = @($jobId.Trim().TrimEnd('/').Split('/'))
    $last = $segments[$segments.Count - 1]
    if ($last -notmatch '^[0-9a-fA-F-]{8,64}$') {
        throw [System.FormatException]::new("Unexpected restore job id '$jobId' in the trigger response.")
    }
    return $last
}

function Get-AksRestoreJobState {
    <#
    .SYNOPSIS
        Maps a Data Protection job to an outcome: Running, Succeeded, SucceededWithIssues or Failed.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory, Position = 0)][object] $Job)

    $status = [string](Get-ObjectPropertyValue $Job 'properties.status' 'Unknown')
    $outcome = switch -Exact ($status) {
        'Completed' { 'Succeeded' }
        'CompletedWithWarnings' { 'SucceededWithIssues' }
        'Failed' { 'Failed' }
        'Cancelled' { 'Failed' }
        default { 'Running' }
    }

    $errors = foreach ($detail in @(Get-ObjectPropertyValue $Job 'properties.errorDetails')) {
        $parts = @(
            [string](Get-ObjectPropertyValue $detail 'code' '')
            [string](Get-ObjectPropertyValue $detail 'message' '')
            (@(Get-ObjectPropertyValue $detail 'recommendedAction') -join ' ')
        ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
        $parts -join ' - '
    }
    $warnings = foreach ($detail in @(Get-ObjectPropertyValue $Job 'properties.extendedInfo.warningDetails')) {
        $resource = [string](Get-ObjectPropertyValue $detail 'resourceName' '')
        $text = @([string](Get-ObjectPropertyValue $detail 'warning.code' ''), [string](Get-ObjectPropertyValue $detail 'warning.message' '')) | Where-Object { $_ }
        if ($resource) { "${resource}: $($text -join ' - ')" } else { $text -join ' - ' }
    }
    $subTasks = foreach ($task in @(Get-ObjectPropertyValue $Job 'properties.extendedInfo.subTasks')) {
        '{0}: {1}' -f [string](Get-ObjectPropertyValue $task 'taskName' '?'), [string](Get-ObjectPropertyValue $task 'taskStatus' '?')
    }

    [pscustomobject]@{
        PSTypeName = 'AksRestore.JobState'
        JobId      = [string](Get-ObjectPropertyValue $Job 'name' '')
        Status     = $status
        Outcome    = $outcome
        IsTerminal = $outcome -ne 'Running'
        StartTime  = ConvertTo-UtcDateTimeOffset (Get-ObjectPropertyValue $Job 'properties.startTime')
        EndTime    = ConvertTo-UtcDateTimeOffset (Get-ObjectPropertyValue $Job 'properties.endTime')
        Duration   = [string](Get-ObjectPropertyValue $Job 'properties.duration' '')
        Errors     = @($errors | Where-Object { $_ })
        Warnings   = @($warnings | Where-Object { $_ })
        SubTasks   = @($subTasks)
    }
}

function Find-ActiveRestoreJob {
    <#
    .SYNOPSIS
        Restore jobs that are still running for a backup instance (prevents overlapping restores).
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Position = 0)][AllowNull()][AllowEmptyCollection()][object[]] $Job,
        [Parameter(Mandatory)][string] $BackupInstanceName
    )

    $suffix = '/backupInstances/' + $BackupInstanceName
    $active = @(ConvertTo-ObjectArray $Job) | Where-Object {
        ([string](Get-ObjectPropertyValue $_ 'properties.operationCategory' '') -eq 'Restore') -and
        ([string](Get-ObjectPropertyValue $_ 'properties.backupInstanceId' '')).EndsWith($suffix, [System.StringComparison]::OrdinalIgnoreCase) -and
        ((Get-AksRestoreJobState $_).Outcome -eq 'Running')
    }
    return $active
}

#endregion

#region Kubernetes verification and cleanup safety

function Get-NamespaceHealth {
    <#
    .SYNOPSIS
        Evaluates a restored namespace: it must be Active, Deployments/StatefulSets must reach their desired
        replicas and (optionally) PVCs must be Bound.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string] $Namespace,
        [AllowNull()][object] $NamespaceObject,
        [AllowNull()][object] $ResourceList,
        [bool] $RequirePvcBound = $true
    )

    $phase = [string](Get-ObjectPropertyValue $NamespaceObject 'status.phase' '')
    $workloads = foreach ($item in @(Get-ObjectPropertyValue $ResourceList 'items')) {
        $kind = [string](Get-ObjectPropertyValue $item 'kind' '')
        $name = [string](Get-ObjectPropertyValue $item 'metadata.name' '')
        if ($kind -in @('Deployment', 'StatefulSet')) {
            $desired = [int](Get-ObjectPropertyValue $item 'spec.replicas' 1)
            $readyField = if ($kind -eq 'Deployment') { 'status.availableReplicas' } else { 'status.readyReplicas' }
            $ready = [int](Get-ObjectPropertyValue $item $readyField 0)
            [pscustomobject]@{ Kind = $kind; Name = $name; Healthy = ($ready -ge $desired); Detail = "$ready/$desired ready" }
        }
        elseif ($kind -eq 'PersistentVolumeClaim') {
            $pvcPhase = [string](Get-ObjectPropertyValue $item 'status.phase' 'Unknown')
            [pscustomobject]@{ Kind = $kind; Name = $name; Healthy = (($pvcPhase -eq 'Bound') -or -not $RequirePvcBound); Detail = $pvcPhase }
        }
    }
    $workloads = @($workloads)
    $unhealthy = @($workloads | Where-Object { -not $_.Healthy })

    [pscustomobject]@{
        PSTypeName   = 'AksRestore.NamespaceHealth'
        Namespace    = $Namespace
        Exists       = $null -ne $NamespaceObject
        Phase        = $phase
        HasWorkloads = @($workloads | Where-Object { $_.Kind -in @('Deployment', 'StatefulSet') }).Count -gt 0
        Healthy      = ($null -ne $NamespaceObject) -and ($phase -eq 'Active') -and ($unhealthy.Count -eq 0)
        Workloads    = $workloads
        Unhealthy    = $unhealthy
    }
}

function Test-NamespaceOwnership {
    <#
    .SYNOPSIS
        True only when a namespace carries the aks-restore/target=<target> label written by a previous run.
        Cleanup deletes nothing it cannot prove it created.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Position = 0)][AllowNull()][object] $NamespaceObject,
        [Parameter(Mandatory)][string] $TargetName
    )

    $labels = Get-ObjectPropertyValue $NamespaceObject 'metadata.labels'
    $value = [string](Get-ObjectMemberValue $labels $script:AksRestore.TargetLabelKey '')
    return $value -ceq $TargetName
}

#endregion

#region RBAC planning (bootstrap)

function Get-AksRestoreRoleAssignmentPlan {
    <#
    .SYNOPSIS
        Role assignments Azure Backup needs for an alternate-cluster restore (per the AKS backup documentation).
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)][ValidateSet('OperationalStore', 'VaultStore')][string] $DataStore,
        [Parameter(Mandatory)][string] $VaultPrincipalId,
        [Parameter(Mandatory)][string] $ClusterPrincipalId,
        [Parameter(Mandatory)][string] $ExtensionPrincipalId,
        [Parameter(Mandatory)][string] $TargetClusterId,
        [AllowEmptyString()][string] $SnapshotResourceGroupId = '',
        [AllowEmptyString()][string] $BackupStorageAccountId = '',
        [AllowEmptyString()][string] $StagingResourceGroupId = '',
        [AllowEmptyString()][string] $StagingStorageAccountId = ''
    )

    $plan = [System.Collections.Generic.List[object]]::new()
    $add = {
        param($principal, $principalId, $role, $scope, $reason)
        $plan.Add([pscustomobject]@{ PSTypeName = 'AksRestore.RoleAssignment'; Principal = $principal; PrincipalId = $principalId; Role = $role; Scope = $scope; Reason = $reason })
    }

    & $add 'Backup vault identity' $VaultPrincipalId 'Reader' $TargetClusterId 'Read the target cluster during restore'
    if ($DataStore -eq 'OperationalStore') {
        if (-not $SnapshotResourceGroupId -or -not $BackupStorageAccountId) {
            throw [System.ArgumentException]::new('OperationalStore restores need SnapshotResourceGroupId and BackupStorageAccountId.')
        }
        & $add 'Backup vault identity' $VaultPrincipalId 'Reader' $SnapshotResourceGroupId 'Read disk snapshots in the snapshot resource group'
        & $add 'Target cluster identity' $ClusterPrincipalId 'Contributor' $SnapshotResourceGroupId 'Create volumes from snapshots in the snapshot resource group'
        & $add 'Target backup extension identity' $ExtensionPrincipalId 'Storage Blob Data Contributor' $BackupStorageAccountId 'Read backed-up cluster state from the backup storage account'
    }
    else {
        if (-not $StagingResourceGroupId -or -not $StagingStorageAccountId) {
            throw [System.ArgumentException]::new('VaultStore restores need StagingResourceGroupId and StagingStorageAccountId.')
        }
        & $add 'Backup vault identity' $VaultPrincipalId 'Contributor' $StagingResourceGroupId 'Hydrate vault-tier disks into the staging resource group'
        & $add 'Backup vault identity' $VaultPrincipalId 'Storage Account Contributor' $StagingStorageAccountId 'Hydrate vault-tier backups into the staging storage account'
        & $add 'Backup vault identity' $VaultPrincipalId 'Storage Blob Data Owner' $StagingStorageAccountId 'Copy cluster state into the staging blob container'
        & $add 'Target cluster identity' $ClusterPrincipalId 'Contributor' $StagingResourceGroupId 'Create volumes from hydrated disks in the staging resource group'
        & $add 'Target backup extension identity' $ExtensionPrincipalId 'Storage Blob Data Contributor' $StagingStorageAccountId 'Read hydrated cluster state from the staging storage account'
    }
    return $plan.ToArray()
}

function Get-AksRestorePipelineRoleAssignmentPlan {
    <#
    .SYNOPSIS
        Least-privilege role assignments for the pipeline (service connection) identity.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)][string] $PipelinePrincipalId,
        [Parameter(Mandatory)][string] $VaultId,
        [Parameter(Mandatory)][string] $TargetClusterId,
        [bool] $UseSecondaryRegion = $false,
        [bool] $KubernetesEnabled = $true,
        [ValidateSet('AzureRBAC', 'KubernetesRBAC', 'None')][string] $KubernetesAuthorization = 'AzureRBAC',
        [string] $ControlPlaneRoleName = 'AKS Restore Operator',
        [string] $DataPlaneRoleName = 'AKS Restore Kubernetes Operator'
    )

    $vault = ConvertFrom-ArmResourceId $VaultId
    # Cross-region restore actions are resource-group scoped (.../resourceGroups/<rg>/providers/Microsoft.DataProtection/locations/...).
    $vaultScope = if ($UseSecondaryRegion) { "/subscriptions/$($vault.SubscriptionId)/resourceGroups/$($vault.ResourceGroup)" } else { $vault.Id }
    $plan = [System.Collections.Generic.List[object]]::new()
    $plan.Add([pscustomobject]@{ PSTypeName = 'AksRestore.RoleAssignment'; Principal = 'Pipeline identity'; PrincipalId = $PipelinePrincipalId; Role = $ControlPlaneRoleName; Scope = $vaultScope; Reason = 'List recovery points, validate and trigger restores, track restore jobs' })
    $plan.Add([pscustomobject]@{ PSTypeName = 'AksRestore.RoleAssignment'; Principal = 'Pipeline identity'; PrincipalId = $PipelinePrincipalId; Role = $ControlPlaneRoleName; Scope = $TargetClusterId; Reason = 'Read cluster, backup extension and trusted access; fetch user kubeconfig' })
    if ($KubernetesEnabled -and $KubernetesAuthorization -eq 'AzureRBAC') {
        $plan.Add([pscustomobject]@{ PSTypeName = 'AksRestore.RoleAssignment'; Principal = 'Pipeline identity'; PrincipalId = $PipelinePrincipalId; Role = $DataPlaneRoleName; Scope = $TargetClusterId; Reason = 'Read restored workloads; label and clean up restored namespaces' })
    }
    return $plan.ToArray()
}

function Test-RoleAssignmentPresent {
    <#
    .SYNOPSIS
        True when the principal already holds the role at the scope or an ancestor scope.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Position = 0)][AllowNull()][AllowEmptyCollection()][object[]] $Assignment,
        [Parameter(Mandatory)][string] $PrincipalId,
        [Parameter(Mandatory)][string] $Role,
        [Parameter(Mandatory)][string] $Scope
    )

    $wanted = $Scope.Trim().TrimEnd('/')
    foreach ($item in @(ConvertTo-ObjectArray $Assignment)) {
        if ([string](Get-ObjectPropertyValue $item 'principalId' '') -ne $PrincipalId) { continue }
        if ([string](Get-ObjectPropertyValue $item 'roleDefinitionName' '') -ne $Role) { continue }
        $assigned = ([string](Get-ObjectPropertyValue $item 'scope' '')).Trim().TrimEnd('/')
        if (-not $assigned) { continue }
        if ($wanted.Equals($assigned, [System.StringComparison]::OrdinalIgnoreCase) -or
            $wanted.StartsWith($assigned + '/', [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
    }
    return $false
}

function ConvertTo-AksRestoreRoleDefinition {
    <#
    .SYNOPSIS
        Renders a custom role template (infra/rbac/*.role.json) with concrete assignable scopes.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][object] $Template,
        [Parameter(Mandatory)][string[]] $SubscriptionId
    )

    $definition = $Template | ConvertTo-Json -Depth 10 | ConvertFrom-Json -Depth 10
    $scopes = @($SubscriptionId | Where-Object { $_ } | ForEach-Object { $_.ToLowerInvariant() } | Sort-Object -Unique | ForEach-Object { "/subscriptions/$_" })
    $definition | Add-Member -NotePropertyName 'AssignableScopes' -NotePropertyValue $scopes -Force
    return $definition
}

function Test-RoleDefinitionCurrent {
    <#
    .SYNOPSIS
        True when an existing role definition (az role definition list shape) already matches the desired permissions and scopes.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][object] $Existing,
        [Parameter(Mandatory)][object] $Desired
    )

    $normalize = { param($values) @(@($values) | Where-Object { $_ } | ForEach-Object { ([string]$_).ToLowerInvariant() } | Sort-Object -Unique) -join '|' }
    $permissions = @(Get-ObjectPropertyValue $Existing 'permissions')
    $existingPermission = if ($permissions.Count -gt 0) { $permissions[0] } else { $null }

    foreach ($pair in @(@('actions', 'Actions'), @('notActions', 'NotActions'), @('dataActions', 'DataActions'), @('notDataActions', 'NotDataActions'))) {
        $current = & $normalize (Get-ObjectPropertyValue $existingPermission $pair[0])
        $wanted = & $normalize (Get-ObjectPropertyValue $Desired $pair[1])
        if ($current -ne $wanted) { return $false }
    }
    $existingScopes = @(@(Get-ObjectPropertyValue $Existing 'assignableScopes') | ForEach-Object { ([string]$_).TrimEnd('/').ToLowerInvariant() })
    foreach ($scope in @(Get-ObjectPropertyValue $Desired 'AssignableScopes')) {
        if ($existingScopes -notcontains ([string]$scope).TrimEnd('/').ToLowerInvariant()) { return $false }
    }
    return $true
}

#endregion

#region Error classification

function Test-TransientAzError {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Position = 0)][AllowNull()][AllowEmptyString()][string] $Message,
        [AllowEmptyCollection()][string[]] $AdditionalPattern = @()
    )

    if ([string]::IsNullOrWhiteSpace($Message)) { return $false }
    $patterns = @(
        '\((429|500|502|503|504)\)', 'TooManyRequests', 'Too Many Requests', 'InternalServerError', 'ServiceUnavailable',
        'GatewayTimeout', 'BadGateway', 'timed out', 'Connection aborted', 'Connection reset', 'RemoteDisconnected',
        'temporarily unavailable', 'Max retries exceeded'
    ) + $AdditionalPattern
    foreach ($pattern in $patterns) {
        if ($Message -match $pattern) { return $true }
    }
    return $false
}

function Test-AzNotFoundError {
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Position = 0)][AllowNull()][AllowEmptyString()][string] $Message)

    if ([string]::IsNullOrWhiteSpace($Message)) { return $false }
    return $Message -match '(ResourceNotFound|\(NotFound\)|Code: NotFound|\(404\)|was not found|could not be found)'
}

function Test-TransientKubectlError {
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Position = 0)][AllowNull()][AllowEmptyString()][string] $Message)

    if ([string]::IsNullOrWhiteSpace($Message)) { return $false }
    return $Message -match '(connection refused|i/o timeout|TLS handshake timeout|Unable to connect to the server|ServiceUnavailable|etcdserver: request timed out|the server is currently unable|context deadline exceeded|Client.Timeout exceeded)'
}

#endregion

#region Azure Pipelines formatting and summaries

function ConvertTo-AdoEscapedData {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Position = 0)][AllowNull()][AllowEmptyString()][string] $Value)

    if ($null -eq $Value) { return '' }
    return $Value.Replace('%', '%AZP25').Replace("`r", '%0D').Replace("`n", '%0A')
}

function ConvertTo-AdoEscapedProperty {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Position = 0)][AllowNull()][AllowEmptyString()][string] $Value)

    return (ConvertTo-AdoEscapedData $Value).Replace(';', '%3B').Replace(']', '%5D')
}

function Format-AdoLoggingCommand {
    <#
    .SYNOPSIS
        Builds an escaped ##vso[area.action k=v;...]message logging command.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][ValidatePattern('^[a-z]+\.[a-z]+$')][string] $Command,
        [System.Collections.IDictionary] $Property = @{},
        [AllowEmptyString()][string] $Message = ''
    )

    $pairs = foreach ($key in @($Property.Keys | Sort-Object)) { '{0}={1}' -f $key, (ConvertTo-AdoEscapedProperty ([string]$Property[$key])) }
    $properties = @($pairs) -join ';'
    if ($properties) { return "##vso[$Command $properties]$(ConvertTo-AdoEscapedData $Message)" }
    return "##vso[$Command]$(ConvertTo-AdoEscapedData $Message)"
}

function ConvertTo-MarkdownCell {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Position = 0)][AllowNull()][object] $Value)

    if ($null -eq $Value) { return '-' }
    $text = if ($Value -is [System.DateTimeOffset] -or $Value -is [datetime]) {
        (ConvertTo-UtcDateTimeOffset $Value).ToString('yyyy-MM-dd HH:mm:ss', [System.Globalization.CultureInfo]::InvariantCulture) + ' UTC'
    }
    else { [string]$Value }
    if ([string]::IsNullOrWhiteSpace($text)) { return '-' }
    return $text.Replace('|', '\|').Replace("`r", ' ').Replace("`n", ' ')
}

function Format-IssueTable {
    [CmdletBinding()]
    [OutputType([string], [string[]])]
    param([Parameter(Position = 0)][AllowNull()][AllowEmptyCollection()][object[]] $Issue)

    $items = @(ConvertTo-ObjectArray $Issue)
    if ($items.Count -eq 0) { return 'No issues found.' }
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add('| Severity | Code | Message | Remediation |')
    $lines.Add('| --- | --- | --- | --- |')
    foreach ($item in $items) {
        $lines.Add(('| {0} | {1} | {2} | {3} |' -f (ConvertTo-MarkdownCell $item.Severity), (ConvertTo-MarkdownCell $item.Code), (ConvertTo-MarkdownCell $item.Message), (ConvertTo-MarkdownCell $item.Remediation)))
    }
    return $lines.ToArray()
}

function Format-AksRestorePlanSummary {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory, Position = 0)][object] $Plan)

    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add("## AKS restore plan - $(ConvertTo-MarkdownCell $Plan.target)")
    $lines.Add('')
    $lines.Add("**Status:** $($Plan.status)")
    $lines.Add('')
    $lines.Add('| Item | Value |')
    $lines.Add('| --- | --- |')
    $selection = $Plan.selection
    $rows = [ordered]@{
        'Backup vault'         = $Plan.vault.name
        'Backup instance'      = $Plan.backupInstance.name
        'Source cluster'       = $Plan.backupInstance.sourceClusterName
        'Target cluster'       = $Plan.targetCluster.name
        'Restore location'     = $Plan.restoreLocation
        'Data store'           = $Plan.dataStore
        'Recovery point'       = if ($null -ne $selection) { "$($selection.label) - $($selection.recoveryPoint.id)" } else { $null }
        'Recovery point time'  = if ($null -ne $selection) { $selection.recoveryPoint.time } else { $null }
        'Recovery point age'   = if ($null -ne $selection) { "$($selection.ageHours) h" } else { $null }
        'Target namespaces'    = @($Plan.targetNamespaces) -join ', '
        'Validation'           = $Plan.validation.message
    }
    foreach ($key in $rows.Keys) { $lines.Add(('| {0} | {1} |' -f $key, (ConvertTo-MarkdownCell $rows[$key]))) }

    if ($null -ne $selection -and @($selection.candidates).Count -gt 0) {
        $lines.Add('')
        $lines.Add("### Eligible recovery points (newest first, $($selection.eligibleCount) total)")
        $lines.Add('')
        $lines.Add('| Position | Recovery point | Time | Selected |')
        $lines.Add('| --- | --- | --- | --- |')
        foreach ($candidate in @($selection.candidates)) {
            $lines.Add(('| {0} | {1} | {2} | {3} |' -f $candidate.label, $candidate.id, (ConvertTo-MarkdownCell $candidate.time), $(if ($candidate.selected) { 'yes' } else { '' })))
        }
    }

    $lines.Add('')
    $lines.Add('### Issues')
    $lines.Add('')
    foreach ($line in (Format-IssueTable @($Plan.issues))) { $lines.Add($line) }
    return ($lines -join "`n") + "`n"
}

function Format-AksRestoreJobSummary {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory, Position = 0)][object] $Result)

    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add("## AKS restore job - $(ConvertTo-MarkdownCell $Result.target)")
    $lines.Add('')
    $lines.Add('| Item | Value |')
    $lines.Add('| --- | --- |')
    $rows = [ordered]@{
        'Outcome'        = $Result.outcome
        'Job ID'         = $Result.jobId
        'Job status'     = $Result.status
        'Recovery point' = $Result.recoveryPointId
        'Target cluster' = $Result.targetClusterName
        'Started (UTC)'  = $Result.startTime
        'Ended (UTC)'    = $Result.endTime
        'Duration'       = $Result.duration
        'Cleanup'        = $Result.cleanup
    }
    foreach ($key in $rows.Keys) { $lines.Add(('| {0} | {1} |' -f $key, (ConvertTo-MarkdownCell $rows[$key]))) }
    foreach ($section in @(@('Errors', $Result.errors), @('Warnings', $Result.warnings))) {
        $items = @($section[1])
        if ($items.Count -gt 0) {
            $lines.Add('')
            $lines.Add("### $($section[0])")
            $lines.Add('')
            foreach ($item in $items) { $lines.Add("- $(ConvertTo-MarkdownCell $item)") }
        }
    }
    return ($lines -join "`n") + "`n"
}

function Format-AksRestoreHealthSummary {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory, Position = 0)][object] $Report)

    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add("## AKS restore verification - $(ConvertTo-MarkdownCell $Report.target)")
    $lines.Add('')
    $lines.Add("**Result:** $($Report.status) after $($Report.attempts) check(s)")
    $lines.Add('')
    $lines.Add('| Namespace | Exists | Healthy | Workloads | Not ready |')
    $lines.Add('| --- | --- | --- | --- | --- |')
    foreach ($namespace in @($Report.namespaces)) {
        $notReady = @($namespace.Unhealthy | ForEach-Object { "$($_.Kind)/$($_.Name) ($($_.Detail))" }) -join '; '
        $lines.Add(('| {0} | {1} | {2} | {3} | {4} |' -f $namespace.Namespace, $namespace.Exists, $namespace.Healthy, @($namespace.Workloads).Count, (ConvertTo-MarkdownCell $notReady)))
    }
    return ($lines -join "`n") + "`n"
}

#endregion

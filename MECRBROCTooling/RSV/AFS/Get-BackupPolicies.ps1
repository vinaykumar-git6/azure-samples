param(
    [Parameter(Mandatory=$true)] [string]$SubscriptionId,
    [Parameter(Mandatory=$true)] [string]$ResourceGroup,
    [Parameter(Mandatory=$true)] [string]$VaultName
)

$uri = "https://management.azure.com/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroup/providers/Microsoft.RecoveryServices/vaults/$VaultName/backupPolicies?api-version=2025-08-01&`$filter=backupManagementType eq 'AzureStorage'"

$policiesResponse = az rest --method GET --url $uri -o json | ConvertFrom-Json

Write-Host "Total policies in response: $($policiesResponse.value.Count)" -ForegroundColor Cyan

# ---- Replicate the BUGGY filter (as in the original script) ----
Write-Host ""
Write-Host "---- [BUGGY] After Where-Object filter on properties.backupManagementType ----" -ForegroundColor Red
$buggyFiltered = $policiesResponse.value | Where-Object {
    $_.properties.backupManagementType -eq "AzureStorage"
}
Write-Host "  Policies remaining after filter: $($buggyFiltered.Count)" -ForegroundColor Red
$buggyFiltered | ForEach-Object {
    Write-Host "  Name: $($_.name)  |  backupManagementType: '$($_.properties.backupManagementType)'" -ForegroundColor Red
}

# ---- Fixed: use all returned values directly ----
Write-Host ""
Write-Host "---- [FIXED] All policies returned by API (no client-side filter) ----" -ForegroundColor Green
$fileSharePolicies = $policiesResponse.value

if ($fileSharePolicies -and $fileSharePolicies.Count -gt 0) {
    Write-Host "  Found $($fileSharePolicies.Count) backup policy/policies for Azure File Shares" -ForegroundColor Green
    Write-Host ""
    Write-Host "Available Backup Policies:" -ForegroundColor Cyan

    $policyIndex = 1
    foreach ($policy in $fileSharePolicies) {
        $schedulePolicy  = $policy.properties.schedulePolicy
        $retentionPolicy = $policy.properties.retentionPolicy

        Write-Host "  [$policyIndex] $($policy.name)" -ForegroundColor White

        if ($schedulePolicy) {
            Write-Host "      Schedule: $($schedulePolicy.scheduleRunFrequency)" -ForegroundColor Gray
            if ($schedulePolicy.scheduleRunTimes) {
                Write-Host "      Time: $($schedulePolicy.scheduleRunTimes[0])" -ForegroundColor Gray
            }
        }
        if ($retentionPolicy -and $retentionPolicy.dailySchedule) {
            Write-Host "      Retention: $($retentionPolicy.dailySchedule.retentionDuration.count) days" -ForegroundColor Gray
        }
        Write-Host ""
        $policyIndex++
    }
} else {
    Write-Host "  ERROR: No backup policies found for Azure File Shares." -ForegroundColor Red
}

Write-Host ""
Write-Host "---- Full JSON Response ----" -ForegroundColor Cyan
$policiesResponse | ConvertTo-Json -Depth 20

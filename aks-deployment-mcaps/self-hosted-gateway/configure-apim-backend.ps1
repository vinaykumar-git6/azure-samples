<#
.SYNOPSIS
    Points an APIM API at an in-cluster backend and publishes it on the
    self-hosted gateway.

.DESCRIPTION
    Automates the four portal steps documented in README.md:

      1. Associate the API with the self-hosted gateway resource.
         Without this the gateway returns 404 regardless of backend config.
      2. Set the API's backend (serviceUrl) to the cluster-internal FQDN.
      3. Apply an inbound policy that redirects ONLY the self-hosted gateway,
         so the managed gateway is not broken by a cluster-internal DNS name.
      4. Print the command to test against the self-hosted gateway.

    Step 3 replaces the API-level policy. The existing policy is backed up to
    a timestamped file first, and the script refuses to overwrite a policy that
    already contains set-backend-service unless -Force is passed.

    REST contracts used (api-version 2024-05-01):
      PUT .../service/{apim}/gateways/{gatewayId}/apis/{apiId}
      PATCH .../service/{apim}/apis/{apiId}
      PUT .../service/{apim}/apis/{apiId}/policies/policy

.PARAMETER ApimName
    Name of the API Management instance.

.PARAMETER ResourceGroup
    Resource group containing the APIM instance.

.PARAMETER ApiId
    API identifier (the name in the ARM resource, not the display name).
    Find it with: az apim api list -g <rg> -n <apim> --query "[].name" -o tsv

.PARAMETER BackendUrl
    Cluster-internal backend. Defaults to the customer-api Service in
    the iib-modernization namespace.

.PARAMETER GatewayId
    Self-hosted gateway resource name in APIM. Defaults to aks-selfhosted-gw.

.PARAMETER SubscriptionId
    Optional. Defaults to the current az CLI subscription.

.PARAMETER SkipPolicy
    Skip step 3. Use when the API is served ONLY by the self-hosted gateway,
    so the serviceUrl from step 2 is sufficient.

.PARAMETER Force
    Overwrite an existing policy that already contains set-backend-service.

.EXAMPLE
    .\configure-apim-backend.ps1 -ApimName apim-self-host-0603 `
        -ResourceGroup my-rg -ApiId customer-api

.EXAMPLE
    .\configure-apim-backend.ps1 -ApimName apim-self-host-0603 `
        -ResourceGroup my-rg -ApiId customer-api -WhatIf
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$ApimName,
    [Parameter(Mandatory)][string]$ResourceGroup,
    [Parameter(Mandatory)][string]$ApiId,

    [string]$BackendUrl = 'http://customer-api.iib-modernization.svc.cluster.local',
    [string]$GatewayId  = 'aks-selfhosted-gw',
    [string]$SubscriptionId,
    [switch]$SkipPolicy,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$apiVersion = '2024-05-01'

function Invoke-Az {
    param([string[]]$Args, [string]$What)
    $out = & az @Args 2>&1
    if ($LASTEXITCODE -ne 0) { throw "$What failed:`n$($out -join "`n")" }
    return $out
}

if (-not (Get-Command az -ErrorAction SilentlyContinue)) {
    throw "Azure CLI not found on PATH."
}

if (-not $SubscriptionId) {
    $SubscriptionId = (Invoke-Az @('account','show','--query','id','-o','tsv') 'az account show').Trim()
}
Write-Host "Subscription : $SubscriptionId"
Write-Host "APIM         : $ApimName ($ResourceGroup)"
Write-Host "API          : $ApiId"
Write-Host "Gateway      : $GatewayId"
Write-Host "Backend      : $BackendUrl"
Write-Host ""

$base = "https://management.azure.com/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroup" +
        "/providers/Microsoft.ApiManagement/service/$ApimName"

# --- Step 1: associate the API with the self-hosted gateway ----------------
# This is the step whose absence produces 404 with an otherwise-correct config.
$gwApiUrl = "$base/gateways/$GatewayId/apis/$ApiId`?api-version=$apiVersion"

if ($PSCmdlet.ShouldProcess("$GatewayId/$ApiId", "Associate API with gateway")) {
    Invoke-Az @('rest','--method','PUT','--url',$gwApiUrl,'--body','{}') 'Gateway-API association' | Out-Null
    Write-Host "[1/4] API associated with gateway '$GatewayId'."
}
else { Write-Host "[1/4] (WhatIf) PUT $gwApiUrl" }

# --- Step 2: point the API at the in-cluster backend -----------------------
# PATCH on the API entity requires If-Match.
$apiUrl  = "$base/apis/$ApiId`?api-version=$apiVersion"
$apiBody = @{ properties = @{ serviceUrl = $BackendUrl } } | ConvertTo-Json -Compress

if ($PSCmdlet.ShouldProcess($ApiId, "Set serviceUrl to $BackendUrl")) {
    Invoke-Az @('rest','--method','PATCH','--url',$apiUrl,
                '--headers','If-Match=*','Content-Type=application/json',
                '--body',$apiBody) 'Set serviceUrl' | Out-Null
    Write-Host "[2/4] serviceUrl set to $BackendUrl"
}
else { Write-Host "[2/4] (WhatIf) PATCH $apiUrl  body=$apiBody" }

# --- Step 3: scope the redirect to the self-hosted gateway only ------------
if ($SkipPolicy) {
    Write-Host "[3/4] Skipped (-SkipPolicy)."
}
else {
    $policyUrl = "$base/apis/$ApiId/policies/policy`?api-version=$apiVersion"

    # Back up whatever is there now — this PUT replaces the whole API policy.
    $existing = & az rest --method GET --url "$policyUrl&format=rawxml" 2>$null
    if ($LASTEXITCODE -eq 0 -and $existing) {
        $backup = "policy-backup-$ApiId-$(Get-Date -Format yyyyMMdd-HHmmss).json"
        $existing | Set-Content -Path $backup -Encoding utf8
        Write-Host "      Existing policy backed up to $backup"

        if (($existing -match 'set-backend-service') -and -not $Force) {
            throw "The API policy already contains set-backend-service. " +
                  "Review $backup and merge by hand, or re-run with -Force to replace it."
        }
    }

    $policyXml = @"
<policies>
  <inbound>
    <base />
    <choose>
      <when condition="@(context.Deployment.Gateway.IsManaged == false)">
        <set-backend-service base-url="$BackendUrl" />
      </when>
    </choose>
  </inbound>
  <backend><forward-request /></backend>
  <outbound><base /></outbound>
  <on-error><base /></on-error>
</policies>
"@

    $policyBody = @{ properties = @{ format = 'rawxml'; value = $policyXml } } | ConvertTo-Json -Depth 5

    if ($PSCmdlet.ShouldProcess($ApiId, "Apply gateway-scoped backend policy")) {
        $tmp = New-TemporaryFile
        try {
            Set-Content -Path $tmp -Value $policyBody -Encoding utf8
            Invoke-Az @('rest','--method','PUT','--url',$policyUrl,
                        '--headers','If-Match=*','Content-Type=application/json',
                        '--body',"@$tmp") 'Apply API policy' | Out-Null
        }
        finally { Remove-Item $tmp -Force -ErrorAction SilentlyContinue }
        Write-Host "[3/4] Policy applied — only the self-hosted gateway is redirected in-cluster."
    }
    else { Write-Host "[3/4] (WhatIf) PUT $policyUrl" }
}

# --- Step 4: how to test ---------------------------------------------------
# The portal Test tab always routes through the MANAGED gateway, so it cannot
# validate this path. Testing must target the self-hosted gateway's LB IP.
Write-Host ""
Write-Host "[4/4] Test against the SELF-HOSTED gateway (not the portal Test tab):"
Write-Host ""

$ip = & kubectl -n self-hosted-gw get svc aks-selfhosted-gw-live-traffic `
        -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>$null
if ($LASTEXITCODE -ne 0 -or -not $ip) { $ip = '<gateway-external-ip>' }

$suffix = & az apim api show -g $ResourceGroup -n $ApimName --api-id $ApiId `
            --query path -o tsv 2>$null
if ($LASTEXITCODE -ne 0 -or -not $suffix) { $suffix = '<api-url-suffix>' }

Write-Host "  curl `"http://$ip/$suffix/customers`" -H `"Ocp-Apim-Subscription-Key: <key>`""
Write-Host ""
Write-Host "  Subscription key: az apim subscription list -g $ResourceGroup -n $ApimName"

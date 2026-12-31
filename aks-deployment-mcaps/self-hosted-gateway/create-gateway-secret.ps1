<#
.SYNOPSIS
    Creates the APIM self-hosted gateway token Secret in the target namespace.

.DESCRIPTION
    The Deployment in aks-selfhosted-gw.yml consumes a Secret named
    'aks-selfhosted-gw-token' via secretKeyRef. That Secret is NOT part of the
    manifest because it holds a credential and must never be committed.

    Secrets are namespace-scoped, so the Secret has to exist in the same
    namespace as the Deployment. Without it the pod is stuck in
    CreateContainerConfigError.

    Use -FromNamespace to copy an existing Secret across namespaces, or
    -Token to create it from a token issued by the Azure portal.

.PARAMETER Namespace
    Namespace the gateway is deployed into. Defaults to self-hosted-gw.

.PARAMETER Token
    Gateway token from Azure portal -> APIM -> Gateways -> <gateway> -> Deployment.
    The 'GatewayKey ' prefix is added automatically when missing.

.PARAMETER FromNamespace
    Copy the Secret from this namespace instead of supplying a token.

.EXAMPLE
    .\create-gateway-secret.ps1 -FromNamespace default

.EXAMPLE
    .\create-gateway-secret.ps1 -Token 'aks-selfhosted-gw&2026...&abc123=='
#>
[CmdletBinding(DefaultParameterSetName = 'Token')]
param(
    [string]$Namespace = 'self-hosted-gw',

    [Parameter(Mandatory, ParameterSetName = 'Token')]
    [string]$Token,

    [Parameter(Mandatory, ParameterSetName = 'Copy')]
    [string]$FromNamespace,

    [string]$SecretName = 'aks-selfhosted-gw-token'
)

$ErrorActionPreference = 'Stop'

if (-not (Get-Command kubectl -ErrorAction SilentlyContinue)) {
    throw "kubectl not found on PATH."
}

# Namespace must exist before a namespaced Secret can be created.
if (-not (kubectl get namespace $Namespace --ignore-not-found)) {
    Write-Host "Creating namespace '$Namespace'..."
    kubectl create namespace $Namespace | Out-Null
}

if ($PSCmdlet.ParameterSetName -eq 'Copy') {
    Write-Host "Copying secret '$SecretName' from '$FromNamespace' to '$Namespace'..."

    $json = kubectl get secret $SecretName -n $FromNamespace -o json
    if ($LASTEXITCODE -ne 0) {
        throw "Secret '$SecretName' not found in namespace '$FromNamespace'."
    }

    $source = $json | ConvertFrom-Json

    # Rebuild from scratch so no server-assigned metadata (uid, resourceVersion,
    # creationTimestamp, managedFields) leaks into the new namespace.
    $payload = [ordered]@{
        apiVersion = 'v1'
        kind       = 'Secret'
        type       = $source.type
        metadata   = [ordered]@{ name = $SecretName; namespace = $Namespace }
        data       = $source.data
    }

    $payload | ConvertTo-Json -Depth 10 | kubectl apply -f -
}
else {
    $value = if ($Token.StartsWith('GatewayKey ')) { $Token } else { "GatewayKey $Token" }

    Write-Host "Creating secret '$SecretName' in '$Namespace'..."

    # Recreate idempotently: dry-run render piped through apply avoids
    # AlreadyExists on re-runs and refreshes an expired token in place.
    kubectl create secret generic $SecretName `
        --namespace $Namespace `
        --from-literal=value=$value `
        --dry-run=client -o yaml | kubectl apply -f -
}

if ($LASTEXITCODE -ne 0) { throw "Failed to create secret '$SecretName'." }

Write-Host ""
Write-Host "Secret is in place. Waiting for the gateway to roll out..."
kubectl -n $Namespace rollout status deploy/aks-selfhosted-gw --timeout=120s
kubectl -n $Namespace get pods -l app=aks-selfhosted-gw

#requires -Version 7.2
[CmdletBinding()]
param(
    [ValidateNotNullOrEmpty()][string]$Context = 'aks-vk-with-cilium',
    [ValidatePattern('\A[a-zA-Z0-9](?:[a-zA-Z0-9.-]*[a-zA-Z0-9])?\z')][string]$ServerName = 'mtls.demo.test',
    [string]$CertificateDirectory = (Join-Path $env:LOCALAPPDATA 'AksFrontendMtls\aks-vk-with-cilium\customer-api-gateway'),
    [ValidateRange(1, 90)][int]$CertificateDays = 30,
    [string]$OpenSslPath
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
. (Join-Path $PSScriptRoot 'Mtls.Common.ps1')
if (-not [OperatingSystem]::IsWindows()) { throw 'This setup uses Windows NTFS ACLs. Run it with PowerShell 7 on Windows.' }
if ([Uri]::CheckHostName($ServerName) -ne 'Dns') { throw 'ServerName must be a DNS name for the certificate SAN and HTTPS listener.' }
$kubectl = Get-MtlsTool -Name kubectl
$openssl = Get-MtlsTool -Name openssl -Path $OpenSslPath
$git = Get-MtlsTool -Name git
$az = Get-MtlsTool -Name az
$version = (Invoke-MtlsProcess $openssl @('version')).StdOut
if ($version -notmatch 'OpenSSL 3\.') { throw 'OpenSSL 3.x is required.' }
$namespace = 'gateway-customer-api'
$gatewayName = 'customer-api-gateway'
$secretName = 'frontend-mtls-credential'
$manager = 'frontend-mtls-demo'

function Get-KubeObject {
    param([string]$Kind, [string]$Name, [string]$Namespace)
    $output = Invoke-MtlsProcess $kubectl @('--context', $Context, 'get', $Kind, $Name, '-n', $Namespace, '-o', 'json', '--request-timeout=30s')
    return $output.StdOut | ConvertFrom-Json
}

function Set-KubeObject {
    param($Object, [switch]$Secret)
    $arguments = @('--context', $Context, 'apply', '-f', '-', '-o', 'name', '--request-timeout=120s')
    if ($Secret) { $arguments += @('--server-side', "--field-manager=$manager") }
    $result = Invoke-MtlsProcess $kubectl $arguments -InputText ($Object | ConvertTo-Json -Depth 60 -Compress)
    Write-Host $result.StdOut.Trim()
}

function Assert-DemoOwnership {
    param([string]$Kind, [string]$Name, [string]$Namespace)
    $arguments = @('--context', $Context, 'get', $Kind, $Name, '-n', $Namespace, '--ignore-not-found', '--request-timeout=30s')
    $uid = (Invoke-MtlsProcess $kubectl ($arguments + @('-o', 'jsonpath={.metadata.uid}'))).StdOut
    if ($uid) {
        $labels = (Invoke-MtlsProcess $kubectl ($arguments + @('-o', 'jsonpath={.metadata.labels}'))).StdOut | ConvertFrom-Json
        if ($labels.'app.kubernetes.io/managed-by' -ne $manager) { throw "Refusing to overwrite unowned $Kind $Namespace/$Name." }
    }
}

function New-DemoCa {
    param([string]$Prefix, [string]$CommonName)
    $null = Invoke-MtlsProcess $openssl @(
        'req', '-x509', '-newkey', 'rsa:3072', '-noenc', '-sha256', '-days', '365',
        '-subj', "/CN=$CommonName", '-keyout', (Join-Path $directory "$Prefix.key"),
        '-out', (Join-Path $directory "$Prefix.crt"),
        '-addext', 'basicConstraints=critical,CA:TRUE,pathlen:0',
        '-addext', 'keyUsage=critical,keyCertSign,cRLSign'
    )
}

function New-DemoLeaf {
    param([string]$Prefix, [string]$Ca, [string]$CommonName, [string]$Purpose, [string]$San)
    $null = Invoke-MtlsProcess $openssl @(
        'req', '-new', '-newkey', 'rsa:2048', '-noenc', '-sha256',
        '-subj', "/CN=$CommonName", '-keyout', (Join-Path $directory "$Prefix.key"),
        '-out', (Join-Path $directory "$Prefix.csr")
    )
    $extensions = "basicConstraints=critical,CA:FALSE`nkeyUsage=critical,digitalSignature,keyEncipherment`nextendedKeyUsage=$Purpose`n"
    if ($San) { $extensions += "subjectAltName=DNS:$San`n" }
    $extensionPath = Join-Path $directory "$Prefix.ext"
    [IO.File]::WriteAllText($extensionPath, $extensions, [Text.Encoding]::ASCII)
    $serial = (Invoke-MtlsProcess $openssl @('rand', '-hex', '16')).StdOut.Trim()
    $null = Invoke-MtlsProcess $openssl @(
        'x509', '-req', '-sha256', '-days', "$CertificateDays",
        '-in', (Join-Path $directory "$Prefix.csr"), '-CA', (Join-Path $directory "$Ca.crt"),
        '-CAkey', (Join-Path $directory "$Ca.key"), '-set_serial', "0x$serial",
        '-extfile', $extensionPath, '-out', (Join-Path $directory "$Prefix.crt")
    )
}

$clusterJson = & $az aks show --subscription 7d1e8453-2920-4f6d-9a6e-bc7005c10a22 -g azure-vk-rg -n aks-vk-with-cilium --only-show-errors -o json
if ($LASTEXITCODE -ne 0) { throw 'Cannot verify the target AKS cluster.' }
$cluster = $clusterJson | ConvertFrom-Json
$server = (Invoke-MtlsProcess $kubectl @('--context', $Context, 'config', 'view', '--minify', '-o', 'jsonpath={.clusters[0].cluster.server}')).StdOut
if (([Uri]$server).Scheme -ne 'https' -or ([Uri]$server).Host -ne $cluster.fqdn -or $cluster.serviceMeshProfile.mode -ne 'Istio') {
    throw 'The context must match aks-vk-with-cilium with its managed Istio mesh enabled.'
}
$gateway = Get-KubeObject 'gateways.gateway.networking.k8s.io' $gatewayName $namespace
if ($gateway.spec.gatewayClassName -ne 'istio' -or @($gateway.spec.listeners | Where-Object { $_.name -notin @('http', 'https-mtls') }).Count -gt 0) {
    throw 'Unexpected dedicated gateway configuration; refusing to replace unrelated listeners.'
}
$gatewayUid = $gateway.metadata.uid
$originalAddress = $gateway.status.addresses[0].value
$routes = (Invoke-MtlsProcess $kubectl @('--context', $Context, 'get', 'httproutes', '-n', 'dpworld', '-o', 'json', '--request-timeout=30s')).StdOut | ConvertFrom-Json

$repository = (Invoke-MtlsProcess $git @('-C', $PSScriptRoot, 'rev-parse', '--show-toplevel')).StdOut.Trim()
$repository = [IO.Path]::GetFullPath($repository).TrimEnd('\') + '\'
$directory = [IO.Path]::GetFullPath($CertificateDirectory).TrimEnd('\')
if (($directory + '\').StartsWith($repository, [StringComparison]::OrdinalIgnoreCase) -or $directory.StartsWith('\\')) {
    throw 'CertificateDirectory must be a local directory outside the Git repository.'
}
$null = New-Item -ItemType Directory -Path $directory -Force
$ancestor = Get-Item -LiteralPath $directory
while ($ancestor) {
    if ($ancestor.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Certificate directory must not traverse junctions or symbolic links.' }
    $ancestor = $ancestor.Parent
}
$userSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$allowedSids = @($userSid, 'S-1-5-18')
$acl = Get-Acl -LiteralPath $directory
$rules = @($acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]))
$unexpected = @($rules | Where-Object { $_.AccessControlType -eq 'Allow' -and $_.IdentityReference.Value -notin $allowedSids })
if (-not $acl.AreAccessRulesProtected -or $unexpected.Count -gt 0) {
    if (Get-ChildItem -LiteralPath $directory -Filter '*.key' -File) {
        throw 'Existing private keys have an unsafe directory ACL. Use a new certificate directory instead of reusing exposed keys.'
    }
    # Modify only the DACL, not the audit/owner sections that require extra privileges.
    $acl.SetSecurityDescriptorSddlForm("D:P(A;OICI;FA;;;$userSid)(A;OICI;FA;;;SY)", [Security.AccessControl.AccessControlSections]::Access)
    Set-Acl -LiteralPath $directory -AclObject $acl
}
$pkiPath = Join-Path $directory 'pki.json'
if (Test-Path -LiteralPath $pkiPath) {
    $pki = Get-Content -LiteralPath $pkiPath -Raw | ConvertFrom-Json
    if ($pki.serverName -ne $ServerName -or $pki.cluster -ne 'aks-vk-with-cilium') { throw 'Existing certificates belong to a different server/cluster. Choose a new certificate directory.' }
    Write-Host 'Reusing the existing demo PKI; CA keys and client identity are not rotated.'
}
else {
    if (Get-ChildItem -LiteralPath $directory -File | Where-Object { $_.Extension -in @('.key', '.crt', '.csr') }) {
        throw 'Partial or unrelated credentials exist in this directory. Choose a new empty certificate directory.'
    }
    New-DemoCa 'server-ca' 'AKS frontend demo server CA'
    New-DemoCa 'client-ca' 'AKS frontend demo client CA'
    New-DemoCa 'untrusted-ca' 'Untrusted frontend test CA'
    New-DemoLeaf 'server' 'server-ca' $ServerName 'serverAuth' $ServerName
    New-DemoLeaf 'client' 'client-ca' 'frontend-demo-client' 'clientAuth' ''
    New-DemoLeaf 'untrusted-client' 'untrusted-ca' 'untrusted-demo-client' 'clientAuth' ''
    @{ cluster = 'aks-vk-with-cilium'; serverName = $ServerName } | ConvertTo-Json | Set-Content -LiteralPath $pkiPath
}
foreach ($keyFile in Get-ChildItem -LiteralPath $directory -Filter '*.key' -File) {
    $keyAcl = Get-Acl -LiteralPath $keyFile.FullName
    $unsafeRules = @($keyAcl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) | Where-Object {
        $_.AccessControlType -eq 'Allow' -and $_.IdentityReference.Value -notin $allowedSids
    })
    if ($unsafeRules.Count -gt 0) { throw "Unsafe private-key ACL: $($keyFile.Name)" }
}
foreach ($leaf in @(@{name='server';ca='server-ca';purpose='sslserver'}, @{name='client';ca='client-ca';purpose='sslclient'}, @{name='untrusted-client';ca='untrusted-ca';purpose='sslclient'})) {
    $certificate = Join-Path $directory "$($leaf.name).crt"
    $key = Join-Path $directory "$($leaf.name).key"
    $null = Invoke-MtlsProcess $openssl @('x509', '-checkend', '300', '-noout', '-in', $certificate)
    $null = Invoke-MtlsProcess $openssl @('verify', '-purpose', $leaf.purpose, '-CAfile', (Join-Path $directory "$($leaf.ca).crt"), $certificate)
    $publicCertificate = (Invoke-MtlsProcess $openssl @('x509', '-pubkey', '-noout', '-in', $certificate)).StdOut.Trim()
    $publicKey = (Invoke-MtlsProcess $openssl @('pkey', '-pubout', '-in', $key)).StdOut.Trim()
    if ($publicCertificate -ne $publicKey) { throw "Certificate/key mismatch: $($leaf.name)" }
}
$null = Invoke-MtlsProcess $openssl @('x509', '-checkhost', $ServerName, '-noout', '-in', (Join-Path $directory 'server.crt'))
foreach ($backup in @(@{name='gateway-before.json';value=$gateway}, @{name='routes-before.json';value=$routes})) {
    $path = Join-Path $directory $backup.name
    if (-not (Test-Path -LiteralPath $path)) { $backup.value | ConvertTo-Json -Depth 60 | Set-Content -LiteralPath $path }
}

Assert-DemoOwnership 'secret' $secretName $namespace
$secret = (Invoke-MtlsProcess $kubectl @(
    '--context', $Context, 'create', 'secret', 'generic', $secretName, '-n', $namespace,
    '--type=kubernetes.io/tls', "--from-file=tls.crt=$(Join-Path $directory 'server.crt')",
    "--from-file=tls.key=$(Join-Path $directory 'server.key')", "--from-file=ca.crt=$(Join-Path $directory 'client-ca.crt')",
    '--dry-run=client', '-o', 'json'
)).StdOut | ConvertFrom-Json
$secret.metadata | Add-Member -NotePropertyName labels -NotePropertyValue @{'app.kubernetes.io/managed-by'=$manager} -Force
Set-KubeObject $secret -Secret

$gatewayFile = Join-Path $PSScriptRoot '..\11-gateway-customer-api.yaml'
$desired = (Invoke-MtlsProcess $kubectl @('--context', $Context, 'create', '--dry-run=client', '-f', $gatewayFile, '-o', 'json')).StdOut | ConvertFrom-Json
($desired.spec.listeners | Where-Object name -eq 'https-mtls').hostname = $ServerName
Set-KubeObject $desired
$generation = (Get-KubeObject 'gateways.gateway.networking.k8s.io' $gatewayName $namespace).metadata.generation
$ack = "jsonpath={.status.conditions[?(@.type=='Programmed')].observedGeneration}=$generation"
$null = Invoke-MtlsProcess $kubectl @('--context', $Context, 'wait', "gateway/$gatewayName", '-n', $namespace, "--for=$ack", '--timeout=300s') -TimeoutSeconds 330
$null = Invoke-MtlsProcess $kubectl @('--context', $Context, 'wait', "gateway/$gatewayName", '-n', $namespace, '--for=condition=Programmed', '--timeout=300s') -TimeoutSeconds 330

foreach ($route in $routes.items) {
    $changed = $false
    foreach ($parent in $route.spec.parentRefs) {
        if ($parent.name -eq $gatewayName -and $parent.namespace -eq $namespace) {
            $parent | Add-Member -NotePropertyName sectionName -NotePropertyValue 'https-mtls' -Force
            if ($parent.PSObject.Properties['port']) { $parent.port = 443 }
            $changed = $true
        }
    }
    if ($changed) {
        $patch = @(
            @{ op='test'; path='/metadata/uid'; value=$route.metadata.uid },
            @{ op='replace'; path='/spec/parentRefs'; value=@($route.spec.parentRefs) }
        )
        $patchPath = Join-Path $directory "$($route.metadata.name)-parents.patch.json"
        $patch | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $patchPath
        $result = Invoke-MtlsProcess $kubectl @('--context', $Context, 'patch', 'httproute', $route.metadata.name, '-n', 'dpworld', '--type=json', '--patch-file', $patchPath, '--request-timeout=30s')
        Write-Host $result.StdOut.Trim()
    }
}
$documents = (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'sample-app.yaml') -Raw) -split '(?m)^---[ \t]*\r?$'
foreach ($document in $documents | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }) {
    $item = (Invoke-MtlsProcess $kubectl @('--context', $Context, 'create', '--dry-run=client', '-f', '-', '-o', 'json') -InputText $document).StdOut | ConvertFrom-Json
    Assert-DemoOwnership $item.kind $item.metadata.name $item.metadata.namespace
    if (-not $item.metadata.labels) { $item.metadata | Add-Member -NotePropertyName labels -NotePropertyValue ([pscustomobject]@{}) -Force }
    $item.metadata.labels | Add-Member -NotePropertyName 'app.kubernetes.io/managed-by' -NotePropertyValue $manager -Force
    if ($item.metadata.name -eq 'frontend-mtls-redirect') { $item.spec.rules[0].filters[0].requestRedirect.hostname = $ServerName }
    Set-KubeObject $item
}
$null = Invoke-MtlsProcess $kubectl @('--context', $Context, 'rollout', 'status', 'deployment/frontend-mtls-sample', '-n', 'dpworld', '--timeout=300s') -TimeoutSeconds 330
$current = Get-KubeObject 'gateways.gateway.networking.k8s.io' $gatewayName $namespace
if ($current.metadata.uid -ne $gatewayUid -or $current.status.addresses[0].value -ne $originalAddress) { throw 'The gateway identity or public IP changed.' }
@{
    serverName = $ServerName; ingressAddress = $originalAddress
    context = $Context; gateway = "$namespace/$gatewayName"; samplePath = '/mtls/get'
} | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $directory 'connection.json')
Write-Host "Configured frontend mTLS at https://$ServerName/mtls/get on $originalAddress."
Write-Host "Local CA/client credentials (outside Git): $directory"
& (Join-Path $PSScriptRoot 'Test-FrontendMtls.ps1') -CertificateDirectory $directory -OpenSslPath $openssl

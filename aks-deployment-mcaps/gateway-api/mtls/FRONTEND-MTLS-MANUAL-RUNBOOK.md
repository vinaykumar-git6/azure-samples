# Frontend mTLS: implementation report and command-by-command runbook

**Platform:** AKS managed Istio service mesh, Kubernetes Gateway API  
**Operator environment:** Windows, PowerShell 7.2+, OpenSSL 3.x  
**Target:** `aks-vk-with-cilium`  
**Report date:** 14 October 2026

This is a standalone manual procedure. Run each command yourself, inspect its
result, and continue only when its stated acceptance criteria are met. There
are no helper-program invocations, custom functions, or run-all commands.
All configuration manifests are included below.

> **The target cluster is already configured and tested.** To inspect or test
> the existing deployment, use **Path A** below. Do not regenerate its CAs or
> replace its Secret merely to follow this document. Doing that changes which
> client certificates the live gateway trusts.

## Contents

1. [Implementation report](#1-implementation-report)
2. [Understand the security boundary](#2-understand-the-security-boundary)
3. [Choose your path and initialize your terminal](#3-choose-your-path-and-initialize-your-terminal)
4. [Create a protected working directory](#4-create-a-protected-working-directory)
5. [Verify Azure, Kubernetes and Istio](#5-verify-azure-kubernetes-and-istio)
6. [Capture the pre-change configuration](#6-capture-the-pre-change-configuration)
7. [Path A: use the existing certificates](#7-path-a-use-the-existing-certificates)
8. [Path B: create new lab certificate authorities](#8-path-b-create-new-lab-certificate-authorities)
9. [Issue and verify the leaf certificates](#9-issue-and-verify-the-leaf-certificates)
10. [Create the ingress credential Secret](#10-create-the-ingress-credential-secret)
11. [Configure the dedicated Gateway](#11-configure-the-dedicated-gateway)
12. [Move existing dedicated routes to HTTPS](#12-move-existing-dedicated-routes-to-https)
13. [Deploy the sample application](#13-deploy-the-sample-application)
14. [Create the sample route and HTTP redirect](#14-create-the-sample-route-and-http-redirect)
15. [Check readiness and discover the endpoint](#15-check-readiness-and-discover-the-endpoint)
16. [Run each client test manually](#16-run-each-client-test-manually)
17. [Inspect actual Envoy client-authentication enforcement](#17-inspect-actual-envoy-client-authentication-enforcement)
18. [Record evidence and check key handling](#18-record-evidence-and-check-key-handling)
19. [Troubleshooting](#19-troubleshooting)
20. [Rollback and cleanup](#20-rollback-and-cleanup)
21. [Certificate lifecycle and production considerations](#21-certificate-lifecycle-and-production-considerations)
22. [References](#22-references)

---

## 1. Implementation report

### 1.1 Recorded configuration

| Item | Verified value |
|---|---|
| Subscription | `7d1e8453-2920-4f6d-9a6e-bc7005c10a22` |
| Resource group | `azure-vk-rg` |
| AKS cluster | `aks-vk-with-cilium` |
| Region | `uaenorth` |
| Managed mesh revision | `asm-1-30` |
| GatewayClass | `istio` |
| Dedicated Gateway | `gateway-customer-api/customer-api-gateway` |
| Existing ingress Service | `customer-api-gateway-approuting-istio` |
| Dedicated public IP | `20.233.162.206` |
| HTTPS hostname / SNI | `mtls.demo.test` |
| TLS credential Secret | `gateway-customer-api/frontend-mtls-credential` |
| HTTPS listener | `https-mtls`, port `443`, mandatory client certificate |
| HTTP listener | `http`, port `80`, redirect only |
| Sample Deployment / Service | `dpworld/frontend-mtls-sample` |
| Sample request | HTTPS `/mtls/get`, rewritten to backend `/get` |
| Shared ingress, deliberately unchanged | `gateway-infra/shared-gateway`, `4.161.90.188` |

The historical `-approuting-istio` Service name is preserved by the Gateway's
`gateway.istio.io/name-override` annotation. It does **not** mean the disabled
App Routing Istio implementation is still running.

### 1.2 Verified outcome

The deployed sample has **2/2 Ready replicas**. The dedicated Gateway retained
its UID and public IP. Both Envoy replicas were inspected and have
`require_client_certificate=true` with the expected client-CA SDS reference.
All six cluster nodes and all six Cilium agents were healthy during validation.

| Named acceptance check | Recorded result |
|---|---|
| Trusted client, trusted server CA, correct server hostname | HTTP 200 from sample |
| Untrusted server CA | Certificate verification rejected the server |
| Wrong server hostname | Hostname verification rejected the server |
| Missing client certificate | TLS rejected before HTTP |
| Client certificate issued by an untrusted CA | TLS rejected before HTTP |
| HTTP `/mtls/get` | HTTP 301 to canonical HTTPS |
| HTTP `/portal` | HTTP 301 to canonical HTTPS |
| HTTP `/` | HTTP 301 to canonical HTTPS |

**Recorded verdict: 8 passed, 0 failed; test-command exit code 0.** Rejected
OpenSSL client commands correctly returned nonzero; that is an expected test
outcome, not the exit code of the overall successful validation.

A successful trusted TLS 1.2 connection was also required before interpreting
the TLS 1.2 rejection tests. Positive/server-identity checks used TLS 1.3.
Repeated configuration preserved the existing server/client certificates and
client CA rather than silently rotating them.

The recorded server and client leaf certificates are valid from **14 October
2026 through 13 November 2026**. Inspect the files yourself for their exact
validity period; future certificates will have different dates.

### 1.3 What was not changed

- No cluster recreation, NAP change or Cluster Autoscaler change.
- No change to the shared gateway or the independent NGINX App Routing feature.
- No cluster-wide sidecar injection or `PeerAuthentication` change.
- No attempt to repair pre-existing application startup failures.
- No installation of the demo CA into the Windows trust store.

## 2. Understand the security boundary

```text
Client
  |
  | HTTPS 443: server authentication AND client-certificate authentication
  v
Dedicated Istio ingress gateway
  |
  | HTTP inside the cluster, allowed by the sample's NetworkPolicy
  v
ClusterIP Service -> two httpbin sample pods
```

The client trusts `server-ca.crt`. The gateway presents `server.crt` and proves
possession of `server.key`. Independently, the gateway trusts `client-ca.crt`;
the client presents `client.crt` and proves possession of `client.key`.

| File | Purpose | Where it belongs |
|---|---|---|
| `server-ca.key` | Signs server certificates | Protected local/offline storage only |
| `server-ca.crt` | Allows clients to verify the server | Clients |
| `server.key`, `server.crt` | Gateway server identity | Protected local storage and gateway Secret |
| `client-ca.key` | Signs authorized client certificates | Protected local/offline storage only |
| `client-ca.crt` | Allows the gateway to verify clients | Gateway Secret as `ca.crt` |
| `client.key`, `client.crt` | Authorized test-client identity | Client only |
| `untrusted-ca.*`, `untrusted-client.*` | Valid but unauthorized test identity | Local negative-test fixture |

**Important limitations**

- This is frontend/client-to-gateway mTLS, not gateway-to-backend mTLS.
- The shared gateway is a separate access path. Applications also exposed
  through it have **not** become globally certificate-protected.
- A certificate signed by the trusted client CA establishes authentication;
  per-user/application authorization is a separate decision.
- Self-signed lab CAs and unencrypted local demo key files are not a production
  PKI, certificate revocation or automatic rotation solution.

## 3. Choose your path and initialize your terminal

Open **PowerShell 7**, not an old Windows PowerShell console.

```powershell
$PSVersionTable.PSVersion
Get-Command az, kubectl, git, curl.exe
$OpenSsl = 'C:\Program Files\Git\usr\bin\openssl.exe'
& $OpenSsl version
```

Expected: PowerShell 7.2 or later, the required command locations, and OpenSSL
3.x. If OpenSSL is installed elsewhere, change only `$OpenSsl` to its executable
path. Do not continue with a missing tool.

Initialize the shared values:

```powershell
$SubscriptionId = '7d1e8453-2920-4f6d-9a6e-bc7005c10a22'
$ResourceGroup = 'azure-vk-rg'
$ClusterName = 'aks-vk-with-cilium'
$Context = 'aks-vk-with-cilium'
$GatewayNamespace = 'gateway-customer-api'
$GatewayName = 'customer-api-gateway'
$GatewayService = 'customer-api-gateway-approuting-istio'
$AppNamespace = 'dpworld'
$SecretName = 'frontend-mtls-credential'
$ServerName = 'mtls.demo.test'
$WorkDir = Join-Path $env:LOCALAPPDATA 'AksFrontendMtlsManual\customer-api-gateway-20261014'
$PSNativeCommandUseErrorActionPreference = $false
```

`$PSNativeCommandUseErrorActionPreference` is disabled because some tests
intentionally produce native-command failures. You must still inspect the
captured exit code and expected error after **every** command.

Choose **one** certificate-directory assignment:

**Path A - inspect/test the deployment already running:**

```powershell
$CertDir = Join-Path $env:LOCALAPPDATA 'AksFrontendMtls\aks-vk-with-cilium\customer-api-gateway'
```

**Path B - reproduce provisioning with a newly generated lab PKI:**

```powershell
$CertDir = Join-Path $WorkDir 'certificates'
```

| Path | Sections to follow |
|---|---|
| A: existing deployment | 3-7, then 15-19; do not run certificate-generation or deployment commands |
| B: new/approved reprovisioning | All provisioning and verification sections in order |

**Path B changes live client trust if used against an already configured
gateway.** On this actual cluster, Path A is the safe default. Generating new
keys in a different folder does not make replacing the live Secret harmless.

## 4. Create a protected working directory

The working directory contains configuration backups and test transcripts.
It is deliberately outside the repository and OneDrive.

```powershell
Test-Path -LiteralPath $WorkDir
```

For a new walkthrough, expect `False`. If it is `True`, choose a new working
directory name rather than overwriting an earlier run's evidence.

```powershell
New-Item -ItemType Directory -Path $WorkDir
$UserSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$Acl = Get-Acl -LiteralPath $WorkDir
$Acl.SetSecurityDescriptorSddlForm("D:P(A;OICI;FA;;;$UserSid)(A;OICI;FA;;;SY)", [Security.AccessControl.AccessControlSections]::Access)
Set-Acl -LiteralPath $WorkDir -AclObject $Acl
Get-Acl -LiteralPath $WorkDir | Format-List Owner, AreAccessRulesProtected, AccessToString
```

Expected: inheritance is protected, and only the current Windows identity and
SYSTEM have access. This changes only the DACL, not auditing/owner sections
that can require `SeSecurityPrivilege`.

**Path B only:**

```powershell
New-Item -ItemType Directory -Path $CertDir
Get-Acl -LiteralPath $CertDir | Format-List Owner, AccessToString
```

The certificate directory inherits the protected working-directory permissions.
Do not put keys in the repository, a synchronized folder or a shared directory.
Do not use a junction/symlink that redirects the directory into such a location.

## 5. Verify Azure, Kubernetes and Istio

### 5.1 Verify the Azure login and target

```powershell
az account show --query '{subscription:name,tenant:tenantId}' -o table
az aks show --subscription $SubscriptionId -g $ResourceGroup -n $ClusterName --query '{name:name,state:provisioningState,version:kubernetesVersion,fqdn:fqdn,mesh:serviceMeshProfile,gatewayApi:ingressProfile.gatewayApi}' -o json
```

If you are not signed in, authenticate interactively and rerun these checks:

```powershell
az login --tenant 16b3c013-d300-468d-ac64-7eda0820b6d3
```

Expected: target cluster, provisioning state `Succeeded`, mesh mode `Istio`,
revision `asm-1-30`, and managed Gateway API installation `Standard`.

### 5.2 Verify the Kubernetes context

```powershell
kubectl config get-contexts
kubectl --context $Context config view --minify -o jsonpath='{.clusters[0].cluster.server}'
$ExpectedFqdn = az aks show --subscription $SubscriptionId -g $ResourceGroup -n $ClusterName --query fqdn -o tsv
$ApiServer = kubectl --context $Context config view --minify -o jsonpath='{.clusters[0].cluster.server}'
([Uri]$ApiServer).Host -eq $ExpectedFqdn
```

The comparison must return `True`. **Stop** if it does not.

If the context is missing, use an **isolated** kubeconfig instead of overwriting
an existing entry:

```powershell
$KubeConfig = Join-Path $WorkDir 'isolated-kubeconfig'
az aks get-credentials --subscription $SubscriptionId -g $ResourceGroup -n $ClusterName --file $KubeConfig --context $Context
$env:KUBECONFIG = $KubeConfig
kubectl --context $Context get nodes --request-timeout=120s
```

Do not use `--admin` or `--overwrite-existing`. The environment variable above
applies only to this terminal session.

### 5.3 Verify prerequisites and permissions

```powershell
kubectl --context $Context get nodes --request-timeout=120s
kubectl --context $Context get gatewayclass istio -o wide --request-timeout=120s
kubectl --context $Context get deployment istiod-asm-1-30 -n aks-istio-system --request-timeout=120s
kubectl --context $Context get namespace $GatewayNamespace $AppNamespace --request-timeout=120s
kubectl --context $Context auth can-i create secrets -n $GatewayNamespace
kubectl --context $Context auth can-i patch gateways.gateway.networking.k8s.io -n $GatewayNamespace
kubectl --context $Context auth can-i create deployments -n $AppNamespace
kubectl --context $Context auth can-i create networkpolicies.networking.k8s.io -n $AppNamespace
kubectl --context $Context auth can-i create httproutes.gateway.networking.k8s.io -n $AppNamespace
kubectl --context $Context auth can-i create httproutes.gateway.networking.k8s.io -n $GatewayNamespace
```

Expect Ready nodes, GatewayClass `istio` accepted by
`istio.io/gateway-controller`, a healthy revisioned Istio Deployment, and `yes`
for the required permissions. You also need update/patch permissions to rerun
configuration and pod exec permission for the optional Envoy inspection.

The namespaces and mesh already exist in this environment. **Do not reinstall
Istio, replace managed CRDs with experimental CRDs, or repeat the earlier
App Routing/NAP migrations as part of this runbook.** Missing prerequisites
require a separate provisioning/change decision.

## 6. Capture the pre-change configuration

These commands are read-only to the cluster and write local backups:

```powershell
kubectl --context $Context get gateway $GatewayName -n $GatewayNamespace -o json --request-timeout=120s | Set-Content -LiteralPath "$WorkDir\gateway-before.json"
kubectl --context $Context get service $GatewayService -n $GatewayNamespace -o json --request-timeout=120s | Set-Content -LiteralPath "$WorkDir\service-before.json"
kubectl --context $Context get httproute customer-api-dedicated -n $AppNamespace -o json --request-timeout=120s | Set-Content -LiteralPath "$WorkDir\customer-api-route-before.json"
kubectl --context $Context get httproute customer-frontend-dedicated -n $AppNamespace -o json --request-timeout=120s | Set-Content -LiteralPath "$WorkDir\frontend-route-before.json"
$OriginalGatewayUid = kubectl --context $Context get gateway $GatewayName -n $GatewayNamespace -o jsonpath='{.metadata.uid}'
$OriginalServiceUid = kubectl --context $Context get service $GatewayService -n $GatewayNamespace -o jsonpath='{.metadata.uid}'
$OriginalIngressIP = kubectl --context $Context get service $GatewayService -n $GatewayNamespace -o jsonpath='{.status.loadBalancer.ingress[0].ip}'
$OriginalIngressIP
```

Recorded IP: `20.233.162.206`. Do not delete/recreate the Gateway or its managed
Service. The name override in section 11 is what preserves the Service name.

Inspect the current listener and credential state:

```powershell
kubectl --context $Context get gateway $GatewayName -n $GatewayNamespace -o yaml --request-timeout=120s
kubectl --context $Context get secret $SecretName -n $GatewayNamespace --ignore-not-found -o jsonpath='{.metadata.uid}' --request-timeout=120s
```

A Gateway manifest contains references, not the Secret's private key. Do not
export the Secret itself to YAML/JSON on disk.

**Stop the Path B provisioning sequence if the current gateway already uses
the working mTLS Secret.** Use Path A, or explicitly plan an approved trust
rotation. Do not delete the Secret or force an apply conflict to continue.

## 7. Path A: use the existing certificates

Skip this section for a genuinely new Path B deployment.

```powershell
Get-Item -LiteralPath "$CertDir\server-ca.crt", "$CertDir\client.crt", "$CertDir\client.key", "$CertDir\untrusted-ca.crt", "$CertDir\untrusted-client.crt", "$CertDir\untrusted-client.key"
& $OpenSsl x509 -in "$CertDir\server.crt" -noout -subject -issuer -dates -ext subjectAltName
& $OpenSsl x509 -in "$CertDir\client.crt" -noout -subject -issuer -dates -ext extendedKeyUsage
Get-Acl -LiteralPath "$CertDir\client.key" | Format-List Owner, AccessToString
```

Do not display a `.key` file. Confirm the server SAN is `mtls.demo.test`, the
client has TLS client-authentication usage, the certificates have not expired,
and the key is restricted to the expected user and SYSTEM.

**Continue directly at section 15.** Sections 8-14 are provisioning operations,
not requirements for testing the existing endpoint.

## 8. Path B: create new lab certificate authorities

**New/approved provisioning only.** Run these once in an empty certificate
directory. Do not overwrite an existing `.key` or `.crt`.

```powershell
Get-ChildItem -LiteralPath $CertDir
```

Expect an empty directory. These CA keys are unencrypted demo files protected
by the NTFS ACL. None of these CA private keys is uploaded to Kubernetes.

### 8.1 Server CA

```powershell
& $OpenSsl req -x509 -newkey rsa:3072 -noenc -sha256 -days 365 -subj '/CN=AKS frontend demo server CA' -keyout "$CertDir\server-ca.key" -out "$CertDir\server-ca.crt" -addext 'basicConstraints=critical,CA:TRUE,pathlen:0' -addext 'keyUsage=critical,keyCertSign,cRLSign'
$LASTEXITCODE
```

### 8.2 Trusted client CA

```powershell
& $OpenSsl req -x509 -newkey rsa:3072 -noenc -sha256 -days 365 -subj '/CN=AKS frontend demo client CA' -keyout "$CertDir\client-ca.key" -out "$CertDir\client-ca.crt" -addext 'basicConstraints=critical,CA:TRUE,pathlen:0' -addext 'keyUsage=critical,keyCertSign,cRLSign'
$LASTEXITCODE
```

### 8.3 Untrusted test CA

```powershell
& $OpenSsl req -x509 -newkey rsa:3072 -noenc -sha256 -days 365 -subj '/CN=Untrusted frontend test CA' -keyout "$CertDir\untrusted-ca.key" -out "$CertDir\untrusted-ca.crt" -addext 'basicConstraints=critical,CA:TRUE,pathlen:0' -addext 'keyUsage=critical,keyCertSign,cRLSign'
$LASTEXITCODE
```

Each exit code must be `0`. The untrusted CA is deliberately **not** installed
in the gateway's client trust bundle.

## 9. Issue and verify the leaf certificates

### 9.1 Server certificate

Create a CSR and server private key:

```powershell
& $OpenSsl req -new -newkey rsa:2048 -noenc -sha256 -subj "/CN=$ServerName" -keyout "$CertDir\server.key" -out "$CertDir\server.csr"
$LASTEXITCODE
notepad "$CertDir\server.ext"
```

Paste and save this complete extension file:

```ini
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=DNS:mtls.demo.test
```

The SAN must match `$ServerName` if you change the default hostname.

```powershell
& $OpenSsl x509 -req -sha256 -days 30 -in "$CertDir\server.csr" -CA "$CertDir\server-ca.crt" -CAkey "$CertDir\server-ca.key" -set_serial 0x1001 -extfile "$CertDir\server.ext" -out "$CertDir\server.crt"
$LASTEXITCODE
```

### 9.2 Authorized client certificate

```powershell
& $OpenSsl req -new -newkey rsa:2048 -noenc -sha256 -subj '/CN=frontend-demo-client' -keyout "$CertDir\client.key" -out "$CertDir\client.csr"
$LASTEXITCODE
notepad "$CertDir\client.ext"
```

Paste and save:

```ini
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=clientAuth
```

```powershell
& $OpenSsl x509 -req -sha256 -days 30 -in "$CertDir\client.csr" -CA "$CertDir\client-ca.crt" -CAkey "$CertDir\client-ca.key" -set_serial 0x2001 -extfile "$CertDir\client.ext" -out "$CertDir\client.crt"
$LASTEXITCODE
```

### 9.3 Valid but unauthorized client certificate

```powershell
& $OpenSsl req -new -newkey rsa:2048 -noenc -sha256 -subj '/CN=untrusted-demo-client' -keyout "$CertDir\untrusted-client.key" -out "$CertDir\untrusted-client.csr"
$LASTEXITCODE
& $OpenSsl x509 -req -sha256 -days 30 -in "$CertDir\untrusted-client.csr" -CA "$CertDir\untrusted-ca.crt" -CAkey "$CertDir\untrusted-ca.key" -set_serial 0x3001 -extfile "$CertDir\client.ext" -out "$CertDir\untrusted-client.crt"
$LASTEXITCODE
```

The fixed serials above are for **one leaf per fresh demo CA**. Do not reuse
them to issue additional certificates from the same CA.

### 9.4 Verify chains, usage, hostname and expiry

```powershell
& $OpenSsl verify -purpose sslserver -CAfile "$CertDir\server-ca.crt" "$CertDir\server.crt"
& $OpenSsl verify -purpose sslclient -CAfile "$CertDir\client-ca.crt" "$CertDir\client.crt"
& $OpenSsl verify -purpose sslclient -CAfile "$CertDir\untrusted-ca.crt" "$CertDir\untrusted-client.crt"
& $OpenSsl x509 -in "$CertDir\server.crt" -noout -checkhost $ServerName
& $OpenSsl x509 -in "$CertDir\server.crt" -noout -checkend 300
& $OpenSsl x509 -in "$CertDir\client.crt" -noout -checkend 300
```

Each command must succeed; chain verification prints `OK`. Check the exit code
after each command, not only after the last command.

Confirm that the negative fixture is not trusted by the client CA:

```powershell
& $OpenSsl verify -purpose sslclient -CAfile "$CertDir\client-ca.crt" "$CertDir\untrusted-client.crt"
$LASTEXITCODE
```

Expected: nonzero exit and issuer/chain verification failure. The certificate
is well-formed and valid under its own CA, but unauthorized under the trusted CA.

### 9.5 Check key pairing without displaying private keys

```powershell
& $OpenSsl x509 -in "$CertDir\server.crt" -pubkey -noout -out "$CertDir\server-cert-public.pem"
& $OpenSsl pkey -in "$CertDir\server.key" -pubout -out "$CertDir\server-key-public.pem"
Get-FileHash -LiteralPath "$CertDir\server-cert-public.pem", "$CertDir\server-key-public.pem" -Algorithm SHA256
& $OpenSsl x509 -in "$CertDir\client.crt" -pubkey -noout -out "$CertDir\client-cert-public.pem"
& $OpenSsl pkey -in "$CertDir\client.key" -pubout -out "$CertDir\client-key-public.pem"
Get-FileHash -LiteralPath "$CertDir\client-cert-public.pem", "$CertDir\client-key-public.pem" -Algorithm SHA256
& $OpenSsl x509 -in "$CertDir\untrusted-client.crt" -pubkey -noout -out "$CertDir\untrusted-cert-public.pem"
& $OpenSsl pkey -in "$CertDir\untrusted-client.key" -pubout -out "$CertDir\untrusted-key-public.pem"
Get-FileHash -LiteralPath "$CertDir\untrusted-cert-public.pem", "$CertDir\untrusted-key-public.pem" -Algorithm SHA256
```

Both hashes in each pair must match. Stop on a failed OpenSSL command or mismatch.
These temporary PEM files contain **public** keys only, but remain in the
protected directory.

## 10. Create the ingress credential Secret

**Cluster write.** Only proceed for approved provisioning, or an intentional
reapply using the exact existing certificates. Do not delete the working Secret.

The mapping is critical:

```text
tls.crt <- server.crt
tls.key <- server.key
ca.crt  <- client-ca.crt       NOT server-ca.crt
```

Capture the generated Secret JSON in memory; do not display the variable or
redirect it to a file:

```powershell
$SecretJson = kubectl --context $Context create secret generic $SecretName -n $GatewayNamespace --type=kubernetes.io/tls --from-file="tls.crt=$CertDir\server.crt" --from-file="tls.key=$CertDir\server.key" --from-file="ca.crt=$CertDir\client-ca.crt" --dry-run=client -o json
$LASTEXITCODE
$SecretJson | kubectl --context $Context apply --server-side --field-manager=frontend-mtls-demo -f - -o name --request-timeout=120s
$LASTEXITCODE
Remove-Variable SecretJson
```

Expected: exit `0` and `secret/frontend-mtls-credential`. If server-side apply
reports an ownership conflict, **stop**; do not use `--force-conflicts`.

For a newly created, operator-owned demo Secret, label it:

```powershell
kubectl --context $Context label secret $SecretName -n $GatewayNamespace app.kubernetes.io/managed-by=frontend-mtls-demo
kubectl --context $Context describe secret $SecretName -n $GatewayNamespace
```

Expected: type `kubernetes.io/tls`, with `ca.crt`, `tls.crt`, `tls.key` and their
sizes, not their contents. Existing matching labels need not be reapplied.
Do not label an unrelated pre-existing Secret as yours.

Verify that no client-side last-applied annotation duplicates the private key:

```powershell
$LastApplied = kubectl --context $Context get secret $SecretName -n $GatewayNamespace -o 'jsonpath={.metadata.annotations.kubectl\.kubernetes\.io/last-applied-configuration}' --request-timeout=120s
$LastApplied.Length
Remove-Variable LastApplied
```

Expected length: `0`. Do not print the annotation if it exists; investigate how
the Secret was applied and handle the duplicated credential securely.

## 11. Configure the dedicated Gateway

**Cluster write and client-access behavior change.** Save the following complete
manifest as `gateway-mtls.yaml` in the protected working directory:

```powershell
notepad "$WorkDir\gateway-mtls.yaml"
```

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata:
  name: customer-api-gateway
  namespace: gateway-customer-api
  labels:
    app.kubernetes.io/name: customer-api-gateway
    app.kubernetes.io/part-of: gateway-api
  annotations:
    gateway.istio.io/name-override: customer-api-gateway-approuting-istio
spec:
  gatewayClassName: istio
  listeners:
    - name: http
      protocol: HTTP
      port: 80
      allowedRoutes:
        kinds:
          - kind: HTTPRoute
        namespaces:
          from: Same
    - name: https-mtls
      hostname: mtls.demo.test
      protocol: HTTPS
      port: 443
      tls:
        mode: Terminate
        certificateRefs:
          - kind: Secret
            name: frontend-mtls-credential
        options:
          gateway.istio.io/tls-terminate-mode: MUTUAL
      allowedRoutes:
        kinds:
          - kind: HTTPRoute
        namespaces:
          from: Selector
          selector:
            matchLabels:
              kubernetes.io/metadata.name: dpworld
```

Why these settings matter:

- Standard Gateway API `tls.mode` is `Terminate`, **not** `MUTUAL`.
- Mandatory client authentication is the Istio TLS **option** `MUTUAL`.
- `Terminate` alone is ordinary HTTPS and does not require a client certificate.
- The Secret is in the Gateway namespace, so no cross-namespace Secret grant is needed.
- HTTP admits only routes from its own namespace. The `dpworld` application
  routes cannot attach to port 80 and bypass authentication.
- HTTPS permits routes from the specific application namespace.
- The listener hostname and server certificate SAN must match.

Validate, review, then apply without deleting the Gateway:

```powershell
kubectl --context $Context apply --dry-run=server -f "$WorkDir\gateway-mtls.yaml" -o name --request-timeout=120s
$LASTEXITCODE
kubectl --context $Context apply -f "$WorkDir\gateway-mtls.yaml" --request-timeout=120s
$LASTEXITCODE
kubectl --context $Context wait --for=condition=Programmed gateway/$GatewayName -n $GatewayNamespace --timeout=300s
```

There can be an interruption while listeners/routes reconfigure. A True condition
from an older generation is not enough:

```powershell
$GatewayState = kubectl --context $Context get gateway $GatewayName -n $GatewayNamespace -o json --request-timeout=120s | ConvertFrom-Json
$GatewayState.metadata.generation
$GatewayState.status.conditions | Format-Table type, status, observedGeneration, reason
$GatewayState.status.listeners | Format-List
```

Require `Accepted=True`, `Programmed=True`, matching `observedGeneration`, and
resolved certificate references on `https-mtls` before continuing.

## 12. Move existing dedicated routes to HTTPS

This step preserves backend rules and changes only the parent listener.
Inspect both routes first:

```powershell
kubectl --context $Context get httproute customer-api-dedicated -n $AppNamespace -o yaml --request-timeout=120s
kubectl --context $Context get httproute customer-frontend-dedicated -n $AppNamespace -o yaml --request-timeout=120s
notepad "$WorkDir\dedicated-https-parents.json"
```

For the recorded environment, each route has exactly one dedicated parent.
Save this complete merge patch:

```json
{
  "spec": {
    "parentRefs": [
      {
        "group": "gateway.networking.k8s.io",
        "kind": "Gateway",
        "name": "customer-api-gateway",
        "namespace": "gateway-customer-api",
        "sectionName": "https-mtls"
      }
    ]
  }
}
```

**Stop and adapt the patch if additional parents exist.** A merge patch replaces
the `parentRefs` array; it must not accidentally remove unrelated attachments.

```powershell
kubectl --context $Context patch httproute customer-api-dedicated -n $AppNamespace --type=merge --patch-file "$WorkDir\dedicated-https-parents.json" --request-timeout=120s
kubectl --context $Context patch httproute customer-frontend-dedicated -n $AppNamespace --type=merge --patch-file "$WorkDir\dedicated-https-parents.json" --request-timeout=120s
```

Do not apply a partial HTTPRoute manifest that omits `rules`; a client-side apply
could remove previously managed fields. Do not change the separate shared routes.

## 13. Deploy the sample application

Save the following three resources as `sample-app.yaml`:

```powershell
notepad "$WorkDir\sample-app.yaml"
```

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: frontend-mtls-sample
  namespace: dpworld
  labels:
    app: frontend-mtls-sample
    app.kubernetes.io/managed-by: frontend-mtls-demo
spec:
  replicas: 2
  selector:
    matchLabels:
      app: frontend-mtls-sample
  template:
    metadata:
      labels:
        app: frontend-mtls-sample
    spec:
      automountServiceAccountToken: false
      securityContext:
        runAsNonRoot: true
        runAsUser: 10001
        seccompProfile:
          type: RuntimeDefault
      containers:
        - name: httpbin
          image: docker.io/mccutchen/go-httpbin:v2.15.0
          ports:
            - name: http
              containerPort: 8080
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities:
              drop: ["ALL"]
          resources:
            requests:
              cpu: 20m
              memory: 32Mi
            limits:
              cpu: 200m
              memory: 128Mi
          readinessProbe:
            httpGet:
              path: /status/200
              port: http
          livenessProbe:
            httpGet:
              path: /status/200
              port: http
            initialDelaySeconds: 10
---
apiVersion: v1
kind: Service
metadata:
  name: frontend-mtls-sample
  namespace: dpworld
  labels:
    app.kubernetes.io/managed-by: frontend-mtls-demo
spec:
  type: ClusterIP
  selector:
    app: frontend-mtls-sample
  ports:
    - name: http
      port: 8080
      targetPort: http
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: frontend-mtls-sample
  namespace: dpworld
  labels:
    app.kubernetes.io/managed-by: frontend-mtls-demo
spec:
  podSelector:
    matchLabels:
      app: frontend-mtls-sample
  policyTypes: [Ingress]
  ingress:
    - from:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: gateway-customer-api
      ports:
        - protocol: TCP
          port: 8080
```

The image version matches the healthy httpbin fixture already used on this
cluster. It is a demo pin, not a statement that this image is approved forever.
Review image provenance/vulnerabilities for production.

Before applying, inspect any existing object with the same name and stop if it
belongs to someone else:

```powershell
kubectl --context $Context get deployment,service,networkpolicy frontend-mtls-sample -n $AppNamespace --ignore-not-found --request-timeout=120s
kubectl --context $Context apply --dry-run=server -f "$WorkDir\sample-app.yaml" -o name --request-timeout=120s
kubectl --context $Context apply -f "$WorkDir\sample-app.yaml" --request-timeout=120s
kubectl --context $Context rollout status deployment/frontend-mtls-sample -n $AppNamespace --timeout=300s
kubectl --context $Context get pods -n $AppNamespace -l app=frontend-mtls-sample -o wide --request-timeout=120s
```

Expect two Ready pods. This Service does not allocate another public IP.

## 14. Create the sample route and HTTP redirect

```powershell
notepad "$WorkDir\sample-routes.yaml"
```

Save both complete resources:

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: frontend-mtls-sample
  namespace: dpworld
  labels:
    app.kubernetes.io/managed-by: frontend-mtls-demo
spec:
  parentRefs:
    - name: customer-api-gateway
      namespace: gateway-customer-api
      sectionName: https-mtls
  rules:
    - matches:
        - path:
            type: PathPrefix
            value: /mtls
      filters:
        - type: URLRewrite
          urlRewrite:
            path:
              type: ReplacePrefixMatch
              replacePrefixMatch: /
      backendRefs:
        - name: frontend-mtls-sample
          port: 8080
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: frontend-mtls-redirect
  namespace: gateway-customer-api
  labels:
    app.kubernetes.io/managed-by: frontend-mtls-demo
spec:
  parentRefs:
    - name: customer-api-gateway
      sectionName: http
  rules:
    - filters:
        - type: RequestRedirect
          requestRedirect:
            scheme: https
            hostname: mtls.demo.test
            port: 443
            statusCode: 301
```

The sample is attached **only to HTTPS**. `/mtls/get` becomes `/get` at httpbin.
The redirect is in the Gateway namespace, which the HTTP listener admits.
Its fixed hostname prevents an arbitrary Host header from selecting a different
redirect destination. Change it alongside the certificate SAN if needed.

```powershell
kubectl --context $Context apply --dry-run=server -f "$WorkDir\sample-routes.yaml" -o name --request-timeout=120s
kubectl --context $Context apply -f "$WorkDir\sample-routes.yaml" --request-timeout=120s
```

## 15. Check readiness and discover the endpoint

Path A rejoins the procedure here.

```powershell
kubectl --context $Context get gateway $GatewayName -n $GatewayNamespace -o wide --request-timeout=120s
kubectl --context $Context describe gateway $GatewayName -n $GatewayNamespace
kubectl --context $Context describe httproute frontend-mtls-sample -n $AppNamespace
kubectl --context $Context describe httproute frontend-mtls-redirect -n $GatewayNamespace
kubectl --context $Context get deployment $GatewayService -n $GatewayNamespace --request-timeout=120s
kubectl --context $Context get deployment frontend-mtls-sample -n $AppNamespace --request-timeout=120s
kubectl --context $Context get service $GatewayService -n $GatewayNamespace -o wide --request-timeout=120s
$IngressIP = kubectl --context $Context get service $GatewayService -n $GatewayNamespace -o jsonpath='{.status.loadBalancer.ingress[0].ip}'
$IngressIP
```

Require:

- Gateway `Accepted=True` and `Programmed=True` at the latest generation.
- HTTPS listener `ResolvedRefs=True`.
- Both routes accepted with resolved references by `istio.io/gateway-controller`.
- Two Ready ingress replicas and two Ready sample replicas.
- Ingress Service exposes port 443 as well as port 80.
- Original public IP, Service UID and Gateway UID are preserved.

```powershell
$CurrentGatewayUid = kubectl --context $Context get gateway $GatewayName -n $GatewayNamespace -o jsonpath='{.metadata.uid}'
$CurrentServiceUid = kubectl --context $Context get service $GatewayService -n $GatewayNamespace -o jsonpath='{.metadata.uid}'
$CurrentGatewayUid -eq $OriginalGatewayUid
$CurrentServiceUid -eq $OriginalServiceUid
$IngressIP -eq $OriginalIngressIP
```

Expect three `True` results. Do not use an older hardcoded IP if testing another
environment. No public DNS or hosts-file edit is needed for the following tests.

## 16. Run each client test manually

### 16.1 Prepare one HTTP request

Create an ASCII request with CRLF line endings and `Connection: close`:

```powershell
[IO.File]::WriteAllText("$WorkDir\request.txt", "GET /mtls/get HTTP/1.1`r`nHost: $ServerName`r`nAccept-Encoding: identity`r`nConnection: close`r`n`r`n", [Text.Encoding]::ASCII)
```

`-connect` selects the actual IP; `-servername` supplies TLS SNI;
`-verify_hostname` checks the certificate SAN; the HTTP Host header selects
the application route. These are distinct parts of the exchange.

Each command below is entered directly in PowerShell. Capture `$LASTEXITCODE`
immediately. If a connection hangs or times out, stop it with Ctrl+C and mark
the test **inconclusive/failed**, never "client certificate rejected."

### 16.2 Test 1: trusted client, TLS 1.3, expected HTTP 200

```powershell
Get-Content -LiteralPath "$WorkDir\request.txt" -Raw | & $OpenSsl s_client -quiet -tls1_3 -verify_return_error -verify_hostname $ServerName -CAfile "$CertDir\server-ca.crt" -cert "$CertDir\client.crt" -key "$CertDir\client.key" -connect "${IngressIP}:443" -servername $ServerName -alpn http/1.1 1> "$WorkDir\trusted.out.txt" 2> "$WorkDir\trusted.err.txt"
$TrustedExit = $LASTEXITCODE
$TrustedExit
Get-Content -LiteralPath "$WorkDir\trusted.err.txt"
Get-Content -LiteralPath "$WorkDir\trusted.out.txt"
```

Pass criteria: exit `0`, verified server chain, HTTP `200`, and a httpbin JSON
response whose `url` ends in `/get`. This proves the request reached the
backend through the authenticated TLS listener, not just that a socket opened.

### 16.3 Positive TLS 1.2 control before rejection tests

```powershell
Get-Content -LiteralPath "$WorkDir\request.txt" -Raw | & $OpenSsl s_client -quiet -tls1_2 -verify_return_error -verify_hostname $ServerName -CAfile "$CertDir\server-ca.crt" -cert "$CertDir\client.crt" -key "$CertDir\client.key" -connect "${IngressIP}:443" -servername $ServerName -alpn http/1.1 1> "$WorkDir\tls12-control.out.txt" 2> "$WorkDir\tls12-control.err.txt"
$ControlExit = $LASTEXITCODE
$ControlExit
Select-String -LiteralPath "$WorkDir\tls12-control.out.txt" -Pattern '^HTTP/1\.[01] 200'
Get-Content -LiteralPath "$WorkDir\tls12-control.err.txt"
```

Require exit `0` and HTTP `200`. Otherwise, a protocol/cipher outage might look
like successful client rejection. Do not proceed to interpret the rejection
tests until this control passes.

### 16.4 Test 2: no client certificate

Notice the deliberate absence of `-cert` and `-key`:

```powershell
Get-Content -LiteralPath "$WorkDir\request.txt" -Raw | & $OpenSsl s_client -quiet -tls1_2 -verify_return_error -verify_hostname $ServerName -CAfile "$CertDir\server-ca.crt" -connect "${IngressIP}:443" -servername $ServerName -alpn http/1.1 1> "$WorkDir\missing-client.out.txt" 2> "$WorkDir\missing-client.err.txt"
$MissingClientExit = $LASTEXITCODE
$MissingClientExit
Get-Content -LiteralPath "$WorkDir\missing-client.err.txt"
Select-String -LiteralPath "$WorkDir\missing-client.out.txt" -Pattern '^HTTP/1\.'
```

Pass criteria: nonzero exit, an explicit TLS fatal error such as
`handshake failure` / `certificate required`, and **no HTTP response**.
An HTTP 401/403 is not the expected boundary: TLS should reject before HTTP.

### 16.5 Test 3: certificate from an untrusted client CA

```powershell
Get-Content -LiteralPath "$WorkDir\request.txt" -Raw | & $OpenSsl s_client -quiet -tls1_2 -verify_return_error -verify_hostname $ServerName -CAfile "$CertDir\server-ca.crt" -cert "$CertDir\untrusted-client.crt" -key "$CertDir\untrusted-client.key" -connect "${IngressIP}:443" -servername $ServerName -alpn http/1.1 1> "$WorkDir\untrusted-client.out.txt" 2> "$WorkDir\untrusted-client.err.txt"
$UntrustedClientExit = $LASTEXITCODE
$UntrustedClientExit
Get-Content -LiteralPath "$WorkDir\untrusted-client.err.txt"
Select-String -LiteralPath "$WorkDir\untrusted-client.out.txt" -Pattern '^HTTP/1\.'
```

Pass criteria: nonzero exit, a certificate-specific TLS rejection such as
`alert unknown ca`, and no HTTP response. The server CA file is deliberately
unchanged: this tests the **gateway's client trust**, not the client's server trust.

### 16.6 Test 4: client does not trust the server CA

Keep the authorized client identity but deliberately change `-CAfile`:

```powershell
Get-Content -LiteralPath "$WorkDir\request.txt" -Raw | & $OpenSsl s_client -quiet -tls1_3 -verify_return_error -verify_hostname $ServerName -CAfile "$CertDir\untrusted-ca.crt" -cert "$CertDir\client.crt" -key "$CertDir\client.key" -connect "${IngressIP}:443" -servername $ServerName -alpn http/1.1 1> "$WorkDir\wrong-server-ca.out.txt" 2> "$WorkDir\wrong-server-ca.err.txt"
$WrongCaExit = $LASTEXITCODE
$WrongCaExit
Get-Content -LiteralPath "$WorkDir\wrong-server-ca.err.txt"
Select-String -LiteralPath "$WorkDir\wrong-server-ca.out.txt" -Pattern '^HTTP/1\.'
```

Pass criteria: certificate verification fails, usually with an issuer/chain
error; nonzero exit; no HTTP response. Never bypass this failure with insecure mode.

### 16.7 Test 5: wrong server hostname

The connection and SNI still select the real listener. Only the identity that
the client expects from the server is wrong:

```powershell
Get-Content -LiteralPath "$WorkDir\request.txt" -Raw | & $OpenSsl s_client -quiet -tls1_3 -verify_return_error -verify_hostname "wrong.$ServerName" -CAfile "$CertDir\server-ca.crt" -cert "$CertDir\client.crt" -key "$CertDir\client.key" -connect "${IngressIP}:443" -servername $ServerName -alpn http/1.1 1> "$WorkDir\wrong-hostname.out.txt" 2> "$WorkDir\wrong-hostname.err.txt"
$WrongHostnameExit = $LASTEXITCODE
$WrongHostnameExit
Get-Content -LiteralPath "$WorkDir\wrong-hostname.err.txt"
Select-String -LiteralPath "$WorkDir\wrong-hostname.out.txt" -Pattern '^HTTP/1\.'
```

Expect a hostname mismatch, nonzero exit, and no HTTP response.

### 16.8 Tests 6-8: HTTP must redirect, not serve application data

Windows curl is used here for **plain HTTP only**. Do not add `--location`:
you need to inspect the redirect itself.

```powershell
curl.exe --silent --show-error --noproxy '*' --connect-timeout 5 --max-time 20 --resolve "${ServerName}:80:${IngressIP}" --dump-header "$WorkDir\http-sample.headers.txt" --output NUL --write-out '%{http_code}' "http://$ServerName/mtls/get"
$LASTEXITCODE
Get-Content -LiteralPath "$WorkDir\http-sample.headers.txt"
```

```powershell
curl.exe --silent --show-error --noproxy '*' --connect-timeout 5 --max-time 20 --resolve "${ServerName}:80:${IngressIP}" --dump-header "$WorkDir\http-portal.headers.txt" --output NUL --write-out '%{http_code}' "http://$ServerName/portal"
$LASTEXITCODE
Get-Content -LiteralPath "$WorkDir\http-portal.headers.txt"
```

```powershell
curl.exe --silent --show-error --noproxy '*' --connect-timeout 5 --max-time 20 --resolve "${ServerName}:80:${IngressIP}" --dump-header "$WorkDir\http-root.headers.txt" --output NUL --write-out '%{http_code}' "http://$ServerName/"
$LASTEXITCODE
Get-Content -LiteralPath "$WorkDir\http-root.headers.txt"
```

Each should return HTTP `301`, curl exit `0`, and a `Location` pointing to the
same path on `https://mtls.demo.test` (an explicit `:443` is also valid).
An HTTP 200 containing application data is a bypass and fails this test.

### 16.9 Windows/OpenSSL interpretation

The Windows curl builds inspected on this machine use **Schannel**, so PEM
client-key handling differs from OpenSSL-backed curl. The HTTPS commands above
use OpenSSL directly and keep server trust and hostname verification enabled.

On this OpenSSL build, TLS 1.3 rejected-client exchanges can terminate with
`read:errno=113` rather than a readable fatal alert. A socket reset alone is
not conclusive proof of client authentication. That is why this procedure uses
TLS 1.2 fatal alerts, a successful TLS 1.2 control and the independent Envoy
inspection below. TLS 1.3 remains enabled and is tested on the success path.

## 17. Inspect actual Envoy client-authentication enforcement

This is a read-only operational check requiring permission to exec into the
gateway pods. Check **both** replicas, not just the YAML declaration.

```powershell
kubectl --context $Context get pods -n $GatewayNamespace -l gateway.networking.k8s.io/gateway-name=customer-api-gateway -o wide --request-timeout=120s
$Proxy1 = kubectl --context $Context get pods -n $GatewayNamespace -l gateway.networking.k8s.io/gateway-name=customer-api-gateway -o jsonpath='{.items[0].metadata.name}'
$Proxy2 = kubectl --context $Context get pods -n $GatewayNamespace -l gateway.networking.k8s.io/gateway-name=customer-api-gateway -o jsonpath='{.items[1].metadata.name}'
```

Retrieve only the dynamic listener configuration, not the complete secret dump:

```powershell
kubectl --context $Context exec -n $GatewayNamespace $Proxy1 -c istio-proxy --request-timeout=120s -- pilot-agent request GET 'config_dump?resource=dynamic_listeners' > "$WorkDir\proxy1-listeners.json"
$LASTEXITCODE
kubectl --context $Context exec -n $GatewayNamespace $Proxy2 -c istio-proxy --request-timeout=120s -- pilot-agent request GET 'config_dump?resource=dynamic_listeners' > "$WorkDir\proxy2-listeners.json"
$LASTEXITCODE
```

Inspect the downstream TLS contexts:

```powershell
$Dump1 = Get-Content -LiteralPath "$WorkDir\proxy1-listeners.json" -Raw | ConvertFrom-Json
$Tls1 = $Dump1.configs.active_state.listener.filter_chains.transport_socket.typed_config | Where-Object -Property '@type' -EQ 'type.googleapis.com/envoy.extensions.transport_sockets.tls.v3.DownstreamTlsContext'
$Tls1.require_client_certificate
$Tls1.common_tls_context.combined_validation_context.validation_context_sds_secret_config.name
$Dump2 = Get-Content -LiteralPath "$WorkDir\proxy2-listeners.json" -Raw | ConvertFrom-Json
$Tls2 = $Dump2.configs.active_state.listener.filter_chains.transport_socket.typed_config | Where-Object -Property '@type' -EQ 'type.googleapis.com/envoy.extensions.transport_sockets.tls.v3.DownstreamTlsContext'
$Tls2.require_client_certificate
$Tls2.common_tls_context.combined_validation_context.validation_context_sds_secret_config.name
```

Expected on both replicas:

```text
True
kubernetes-gateway://gateway-customer-api/frontend-mtls-credential-cacert
```

This verifies the actual downstream client-certificate requirement and CA SDS
reference. It is stronger than treating `Programmed=True` as sufficient proof.

## 18. Record evidence and check key handling

Use this manual sign-off table:

| Check | Required evidence |
|---|---|
| Target/context | API server FQDN matches intended AKS cluster |
| Gateway | Current generation accepted/programmed; original UID/IP preserved |
| Sample | Two Ready replicas; accepted/resolved HTTPS route |
| Server identity | Correct SAN/CA accepted; wrong CA and hostname rejected |
| Client identity | Trusted succeeds; missing/untrusted rejected before HTTP |
| HTTP bypass | All three HTTP paths redirect to canonical HTTPS |
| Runtime | Both Envoy replicas require client certificates |
| Keys | Restricted local ACL; no CA/client private keys uploaded |
| Scope | Shared ingress and other applications deliberately unchanged |

Retain the transcripts and configuration backups in `$WorkDir`. They contain
test/configuration evidence, not private-key files. Do not publish the entire
certificate directory or a raw Secret export as part of your report.

```powershell
Get-Acl -LiteralPath "$CertDir\server-ca.key", "$CertDir\client-ca.key", "$CertDir\client.key", "$CertDir\server.key" | Format-List Path, Owner, AccessToString
kubectl --context $Context get deployment frontend-mtls-sample -n $AppNamespace --request-timeout=120s
kubectl --context $Context get gateway shared-gateway -n gateway-infra -o wide --request-timeout=120s
kubectl --context $Context get nodes --request-timeout=120s
kubectl --context $Context get daemonset cilium -n kube-system --request-timeout=120s
```

The shared IP should still be `4.161.90.188`. Existing application failures
outside the sample must be reported separately, not hidden by a successful
sample request.

## 19. Troubleshooting

| Symptom | Interpretation and next action |
|---|---|
| `MUTUAL` rejected as a `tls.mode` value | Keep standard mode `Terminate`; put `MUTUAL` under the Istio TLS option. |
| `ResolvedRefs=False` | Check Secret name, namespace, type, keys and listener conditions. |
| Trusted client gets `unknown ca` | Check that Secret `ca.crt` is the trusted **client** CA, not the server CA. |
| Client reports issuer verification failure | Use the server CA in `-CAfile`; do not disable verification. |
| Hostname mismatch | Make SAN, HTTPS listener hostname, SNI and expected hostname consistent. |
| No-certificate request returns HTTP 200 | mTLS is not enforced on that endpoint; stop and inspect Envoy/listener selection. |
| Negative tests fail but the trusted TLS 1.2 control also fails | Results are inconclusive; fix protocol/cipher/network configuration first. |
| TLS 1.3 gives only a reset / errno 113 | Do not count it as proof. Use explicit TLS 1.2 alerts and inspect actual Envoy configuration. |
| Good TLS but HTTP 503 | Investigate sample readiness, Service endpoints, route port/path and NetworkPolicy. This is not automatically a certificate problem. |
| Gateway conditions look True but configuration did not change | Check `observedGeneration`, native route parent status and proxy configuration. |
| API read/apply times out | Use the documented bounded 120-second request timeout; inspect control-plane/network health and retry an idempotent command only after checking state. |
| `SeSecurityPrivilege` during ACL changes | Modify only Access/DACL on an existing ACL object, as in section 4; do not replace audit/owner sections unnecessarily. |
| IP changes | Check Gateway/Service recreation and the name override; do not delete managed Services to force reconciliation. |
| Windows curl cannot use the PEM client key | Use the direct OpenSSL HTTPS commands, not an insecure workaround. |

Useful bounded diagnostics:

```powershell
kubectl --context $Context get endpointslices -n $AppNamespace -l kubernetes.io/service-name=frontend-mtls-sample --request-timeout=120s
kubectl --context $Context describe deployment frontend-mtls-sample -n $AppNamespace
kubectl --context $Context get networkpolicy frontend-mtls-sample -n $AppNamespace -o yaml
kubectl --context $Context logs deployment/frontend-mtls-sample -n $AppNamespace --tail=50 --request-timeout=120s
kubectl --context $Context describe gateway $GatewayName -n $GatewayNamespace
```

Do not dump private keys, the full Kubernetes Secret, authorization headers or
an unrestricted Envoy secret configuration when collecting support evidence.

## 20. Rollback and cleanup

### 20.1 Remove only the sample, while keeping mTLS

This does not undo the dedicated gateway's security configuration:

```powershell
kubectl --context $Context delete httproute frontend-mtls-sample -n $AppNamespace
kubectl --context $Context delete deployment frontend-mtls-sample -n $AppNamespace
kubectl --context $Context delete service frontend-mtls-sample -n $AppNamespace
kubectl --context $Context delete networkpolicy frontend-mtls-sample -n $AppNamespace
```

Keep the redirect route and TLS Secret if the existing dedicated applications
must remain protected. **Never delete the namespaces or Gateway to clean up the
sample**: they contain/own unrelated workloads and the existing public IP.

### 20.2 Explicitly revert the dedicated gateway to plaintext HTTP

> **Security downgrade: not a normal cleanup step.** Run only with an approved
> decision to remove frontend client-certificate authentication. The following
> commands restore the recorded original HTTP behavior, not a production
> recommendation. Expect a cutover interruption.

Inspect your backups first. A backup taken after hardening already contains
mTLS and is not an original plaintext configuration.

Create `rollback-listeners.json`:

```powershell
notepad "$WorkDir\rollback-listeners.json"
```

```json
{
  "spec": {
    "listeners": [
      {
        "name": "http",
        "protocol": "HTTP",
        "port": 80,
        "allowedRoutes": {
          "kinds": [{"group": "gateway.networking.k8s.io", "kind": "HTTPRoute"}],
          "namespaces": {
            "from": "Selector",
            "selector": {
              "matchLabels": {"kubernetes.io/metadata.name": "dpworld"}
            }
          }
        }
      }
    ]
  }
}
```

Create `rollback-parents.json`:

```powershell
notepad "$WorkDir\rollback-parents.json"
```

```json
{
  "spec": {
    "parentRefs": [
      {
        "group": "gateway.networking.k8s.io",
        "kind": "Gateway",
        "name": "customer-api-gateway",
        "namespace": "gateway-customer-api",
        "sectionName": "http"
      }
    ]
  }
}
```

Only use this parent-array replacement after confirming the two routes still
have the recorded single dedicated parent.

```powershell
kubectl --context $Context delete httproute frontend-mtls-redirect -n $GatewayNamespace
kubectl --context $Context patch gateway $GatewayName -n $GatewayNamespace --type=merge --patch-file "$WorkDir\rollback-listeners.json" --request-timeout=120s
kubectl --context $Context patch httproute customer-api-dedicated -n $AppNamespace --type=merge --patch-file "$WorkDir\rollback-parents.json" --request-timeout=120s
kubectl --context $Context patch httproute customer-frontend-dedicated -n $AppNamespace --type=merge --patch-file "$WorkDir\rollback-parents.json" --request-timeout=120s
kubectl --context $Context get gateway $GatewayName -n $GatewayNamespace -o wide
kubectl --context $Context describe httproute customer-api-dedicated -n $AppNamespace
kubectl --context $Context describe httproute customer-frontend-dedicated -n $AppNamespace
```

Remove the sample as in section 20.1 if it is still deployed. The TLS Secret
can remain unused for rollback/audit purposes. If you intentionally remove it,
first verify that **no listener on any Gateway still references it**:

```powershell
kubectl --context $Context get gateways -A -o yaml --request-timeout=120s
```

Only after confirming there are no references:

```powershell
kubectl --context $Context delete secret $SecretName -n $GatewayNamespace
```

Preserve local CA/client credentials and original backups according to your
retention policy. There is deliberately no recursive local-directory deletion
command in this runbook.

## 21. Certificate lifecycle and production considerations

- Leaf certificates in this lab last 30 days. Monitor expiry before clients fail:

```powershell
& $OpenSsl x509 -in "$CertDir\server.crt" -noout -enddate
& $OpenSsl x509 -in "$CertDir\client.crt" -noout -enddate
& $OpenSsl x509 -in "$CertDir\server.crt" -noout -checkend 604800
$LASTEXITCODE
```

The last command returns nonzero if the certificate expires within seven days.

- Do not regenerate CAs during routine verification. A new client CA invalidates
  old client identities unless a deliberate overlap is configured.
- Client-CA rotation normally requires a temporary old+new CA bundle, distribution
  of new client identities, verification, then removal of the old CA.
- Server-CA rotation separately requires updating client trust before switching
  the server certificate.
- Use approved PKI/Key Vault/secret management, appropriate RBAC, revocation,
  audit and lifecycle controls for production; do not put CA signing keys in the
  ingress namespace.
- If every access path must require certificates, separately review and secure
  the shared gateway and any other public/private ingress. This runbook does not
  claim that an application is globally protected merely because one gateway is.
- Decide whether gateway-to-backend traffic also needs mesh mTLS. That is a
  separate workload-enrollment and policy design, not a side effect of this setup.

## 22. References

- [AKS Istio Gateway API ingress](https://learn.microsoft.com/azure/aks/istio-gateway-api)
- [AKS secure Istio ingress, credentials and mutual TLS](https://learn.microsoft.com/azure/aks/istio-secure-gateway)
- [Istio secure ingress](https://istio.io/latest/docs/tasks/traffic-management/ingress/secure-ingress/)
- [Istio 1.30 Gateway API TLS conversion](https://github.com/istio/istio/blob/release-1.30/pilot/pkg/config/kube/gateway/conversion.go)
- [Kubernetes Gateway API TLS guidance](https://gateway-api.sigs.k8s.io/guides/tls/)

The Microsoft classic-Istio-Gateway examples and the standard Kubernetes
Gateway API have different TLS schemas. This document uses the actual managed
Gateway API configuration verified on this cluster, including Istio's supported
TLS option, rather than copying the classic `networking.istio.io` schema.

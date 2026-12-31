# Frontend mTLS on the dedicated Istio gateway

This demo configures **client-to-ingress-gateway** mutual TLS on
`gateway-customer-api/customer-api-gateway` in `aks-vk-with-cilium`.
It keeps the gateway's existing Service name and public IP.

For a comprehensive report and every command entered manually, use the
[manual runbook](./FRONTEND-MTLS-MANUAL-RUNBOOK.md). It does not invoke helper
programs and separates safe verification from fresh PKI provisioning.

## Security boundary

- HTTPS **443** requires a certificate signed by the demo **client CA**.
- The HTTPS hostname is `mtls.demo.test`; no public DNS registration is needed.
- HTTP **80** only redirects to the canonical HTTPS hostname. Application routes
  cannot attach to its listener: it admits only the gateway's own namespace.
- Existing dedicated customer-api/frontend routes move to `https-mtls`.
- The shared gateway is **not changed**. Existing applications also exposed
  there remain reachable through that separate ingress path.
- The new sample has no public Service of its own. Its NetworkPolicy admits
  backend HTTP only from `gateway-customer-api`.
- This is not gateway-to-backend mTLS. The sample uses HTTP internally; no
  cluster-wide `PeerAuthentication`, namespace injection or pod restarts are applied.

## Prerequisites

Run on Windows with **PowerShell 7.2+**, `az`, `kubectl`, `git`, and **OpenSSL
3.x**. The scripts discover Git for Windows' bundled OpenSSL if it is not on PATH.
Use an Azure login and Kubernetes context authorized for this cluster.

The standard managed Gateway API and managed Istio mesh must already be enabled.
The installed Istio `asm-1-30` supports the implementation-specific listener
option `gateway.istio.io/tls-terminate-mode: MUTUAL`. This does not require
replacing AKS-managed CRDs with experimental upstream CRDs.

## Configure and run the tests

From the repository's `aks-deployment-mcaps` directory:

```powershell
pwsh -File .\gateway-api\mtls\Enable-FrontendMtls.ps1
```

The setup script:

1. Verifies the context's API endpoint matches the intended AKS cluster.
2. Generates separate self-signed server/client CAs and an untrusted test CA.
3. Issues server-auth and client-auth leaf certificates, valid for 30 days by
   default; the server has a DNS SAN. Valid existing credentials are reused.
4. Creates an in-memory Secret manifest and uploads only the server certificate,
   server private key and public client CA (`tls.crt`, `tls.key`, `ca.crt`).
   It does not store Secret data in a file or a last-applied annotation.
5. Configures the HTTPS/redirect listeners, preserves existing route rules while
   changing only dedicated parent references, and deploys a two-replica httpbin
   sample at **`https://mtls.demo.test/mtls/get`**.
6. Runs the test suite. A failed check terminates the script with an error.

Repeat the tests independently:

```powershell
pwsh -File .\gateway-api\mtls\Test-FrontendMtls.ps1
```

The scripts deliberately use OpenSSL for HTTPS tests: the Windows `curl.exe`
builds on this machine use Schannel, whose PEM client-key handling differs from
OpenSSL-backed curl. Tests validate the server CA and hostname and never use
`--insecure` / `-k` or install a root into the Windows trust store.

Optional setup parameters:

```powershell
pwsh -File .\gateway-api\mtls\Enable-FrontendMtls.ps1 `
  -ServerName mtls.demo.test -CertificateDays 30 `
  -CertificateDirectory "$env:LOCALAPPDATA\AksFrontendMtls\aks-vk-with-cilium\customer-api-gateway"
```

If using a different hostname, keep that hostname in the Gateway manifest when
reapplying it separately. Tests read the deployed address/hostname from the
protected `connection.json`, so there is no hosts-file change.

## Certificate handling

The default directory is:

```text
%LOCALAPPDATA%\AksFrontendMtls\aks-vk-with-cilium\customer-api-gateway
```

It is outside Git and OneDrive. The setup protects its NTFS ACL so only the
current Windows identity and SYSTEM receive access. Private keys are unencrypted
demo files within this protected directory; do not email or commit them.

- `server-ca.crt`: public CA to trust when validating this demo server.
- `client.crt`, `client.key`: valid test-client identity.
- `untrusted-client.crt`, `untrusted-client.key`: negative-test identity.
- `*-ca.key`: CA private keys, kept local and **never uploaded**.
- `connection.json`, `test-results.json`: connection metadata and latest results.
- `gateway-before.json`, `routes-before.json`: original configuration backups.

Choosing a new certificate directory creates a new PKI and changes trusted client
identities. Expired, partial or mismatched credentials cause an explicit error,
not an automatic rotation. Re-running with the same valid directory is intended
to be idempotent. The script refuses to overwrite an unrelated Secret or sample.

These self-signed certificates and locally held CA keys are **for a lab**, not
a production PKI/rotation/revocation system. For production, use your approved
CA and secret lifecycle, and review every alternate ingress path.

## Testing strategy and acceptance criteria

Primary stack: actual AKS deployment plus PowerShell/OpenSSL TLS exchanges.
No local Docker infrastructure, database or browser rendering is involved.
Existing tests for this TLS boundary: none. The sample image is the same version
already used by the cluster's healthy httpbin deployment.

| Test file | Assertions |
|---|---|
| `Test-TrustedClient.ps1` | Trusted client returns sample HTTP 200; wrong server CA and wrong server hostname are rejected. |
| `Test-RejectedClients.ps1` | Missing certificate and a correctly formed certificate from an untrusted client CA are rejected during TLS, before HTTP. |
| `Test-HttpRedirect.ps1` | `/mtls/get`, `/portal`, and `/` return HTTP 301 to HTTPS, not application data. |

`Test-FrontendMtls.ps1` requires **8/8** checks to pass and writes JSON evidence.
The runner exits zero only on success; `ClientExitCode=1` is expected for
rejected TLS handshakes, not a failed test. It removes stale result evidence
before each run, so a failed run cannot leave an old PASS report in place.
Connection timeouts/refusals are **not** accepted as proof of client rejection.
The positive/server-identity checks use TLS 1.3. Client-rejection checks use
TLS 1.2 so OpenSSL reports explicit fatal alerts (`handshake failure`, `unknown
CA`); this Windows build reports only a socket reset for TLS 1.3 rejection.
The rejection suite first requires a trusted TLS 1.2 client to return HTTP 200,
so a protocol/cipher outage cannot masquerade as successful client rejection.
Operational validation also checks the gateway's actual Envoy
`require_client_certificate` setting; it is not inferred from YAML alone.
The positive case validates the backend's `/get` response, not just a TLS socket.
The setup additionally checks certificate expiry, usage, SAN/key pairing, and the
Gateway UID/public IP. Repeat setup/test runs verify persisted configuration and
credential reuse without depending on the other applications' health.

The sample and its network policy stay deployed for repeatable tests. Removing
the sample does not remove mTLS from the dedicated gateway. Do not delete the TLS
Secret while the HTTPS listener references it.

## Sources

- [AKS managed Istio Gateway API ingress](https://learn.microsoft.com/azure/aks/istio-gateway-api)
- [AKS secure Istio ingress and mutual TLS credentials](https://learn.microsoft.com/azure/aks/istio-secure-gateway)
- [Istio secure ingress](https://istio.io/latest/docs/tasks/traffic-management/ingress/secure-ingress/)
- [Istio 1.30 Gateway API TLS converter](https://github.com/istio/istio/blob/release-1.30/pilot/pkg/config/kube/gateway/conversion.go)

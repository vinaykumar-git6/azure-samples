# APIM self-hosted gateway on AKS

Deploys the Azure API Management self-hosted gateway into the **`self-hosted-gw`** namespace.

| File | Purpose | Committable |
|---|---|---|
| [`aks-selfhosted-gw.yml`](./aks-selfhosted-gw.yml) | Namespace, ConfigMap, Deployment, both Services | ✅ yes |
| `gateway-secret.local.yml` | The gateway token Secret | 🚫 **gitignored** |
| [`create-gateway-secret.ps1`](./create-gateway-secret.ps1) | Create/rotate the token Secret with no file on disk | ✅ yes |
| [`configure-apim-backend.ps1`](./configure-apim-backend.ps1) | Point an APIM API at an in-cluster backend and publish it on this gateway | ✅ yes |

## The gateway token Secret

The Deployment consumes a Secret via `secretKeyRef`:

```yaml
env:
- name: config.service.auth
  valueFrom:
    secretKeyRef:
      name: aks-selfhosted-gw-token
      key: value
```

That Secret is **deliberately not in `aks-selfhosted-gw.yml`**, for two reasons:

1. **The manifest is committable.** A live token in it lands in git history.
2. **Re-applying would clobber the live Secret.** If the manifest carried a placeholder, every `kubectl apply` would silently break the running gateway.

Instead it lives in `gateway-secret.local.yml`, which [`.gitignore`](./.gitignore) excludes via `*.local.yml`.

> ⚠️ **Never commit a real token.** Verify with `git check-ignore -v gateway-secret.local.yml` before staging anything in this folder.

Secrets are namespace-scoped, so it must live in the **same namespace as the Deployment**.

Get the token from **Azure portal → APIM → Deployment and infrastructure → Gateways → `aks-selfhosted-gw` → Deployment**.

## Deploy

### Option A — both files together

```powershell
kubectl apply -f .
```

`kubectl apply -f <dir>` applies every manifest in the folder, so the workload and its Secret land in one command. `gateway-secret.local.yml` must exist first — create it from the template in this README, or use Option B.

### Option B — manifest first, Secret separately

```powershell
kubectl apply -f .\aks-selfhosted-gw.yml

# then either create from a token...
.\create-gateway-secret.ps1 -Token '<paste-token-here>'

# ...or copy an existing Secret from another namespace
.\create-gateway-secret.ps1 -FromNamespace default
```

The helper script writes nothing to disk and doubles as the rotation path.

## Verify

```powershell
kubectl -n self-hosted-gw get pods
kubectl -n self-hosted-gw logs -l app=aks-selfhosted-gw --tail=50
kubectl -n self-hosted-gw get svc aks-selfhosted-gw-live-traffic   # EXTERNAL-IP
```

A healthy gateway reports `1/1 Running` and passes the `/status-0123456789abcdef` readiness probe.

## Routing to in-cluster backends

Because the gateway runs inside the cluster, it can call backend Services directly over cluster DNS — no public hop, no second TLS termination, and the ingress/Gateway is bypassed entirely.

Namespaces do not isolate traffic on their own; only a `NetworkPolicy` does. So a Service in any namespace is reachable at:

```
http://<service>.<namespace>.svc.cluster.local:<service-port>
```

Example — the customer API in `iib-modernization`:

```
http://customer-api.iib-modernization.svc.cluster.local/customerapi/v1/customers
```

> ⚠️ **Use the FQDN, not the short name.** The gateway pod's DNS search path resolves a bare `customer-api` against its own namespace (`self-hosted-gw`) first, which does not exist there.

### Where this is configured

This is an **APIM-side setting — the manifest needs no change.** The gateway pulls its API definitions from the APIM control plane.

#### Scripted (does all four steps below)

```powershell
# Preview without changing anything
.\configure-apim-backend.ps1 -ApimName apim-self-host-0603 `
    -ResourceGroup <rg> -ApiId <api-id> -WhatIf

# Apply
.\configure-apim-backend.ps1 -ApimName apim-self-host-0603 `
    -ResourceGroup <rg> -ApiId <api-id>
```

Find the API id with `az apim api list -g <rg> -n <apim> --query "[].name" -o tsv` — it's the ARM resource name, not the display name.

The script backs up the existing API policy before replacing it, and refuses to overwrite a policy that already contains `set-backend-service` unless `-Force` is passed. Pass `-SkipPolicy` if the API is served only by the self-hosted gateway.

#### Portal walkthrough

**Step 1 — Associate the API with this gateway** (do this first)

`APIM instance → Deployment and infrastructure → Gateways → aks-selfhosted-gw → APIs → + Add`

> ⚠️ **No APIs are associated by default.** Until an API is added here, calling it through the self-hosted gateway returns `404 Resource Not Found` — even if the backend URL is perfect. This is the single most common cause of a "working" gateway serving nothing.

**Step 2 — Point the API at the in-cluster Service**

`APIM instance → APIs → <your API> → Settings → Web service URL`

```
http://customer-api.iib-modernization.svc.cluster.local
```

Save. Leave **API URL suffix** as-is — that's the inbound path, unrelated to the backend.

**Step 3 — Scope it to the self-hosted gateway only** (required if the same API is also published on the managed gateway)

`APIs → <your API> → Design → All operations → Inbound processing → </> (code editor)`

```xml
<inbound>
  <base />
  <choose>
    <when condition="@(context.Deployment.Gateway.IsManaged == false)">
      <set-backend-service
        base-url="http://customer-api.iib-modernization.svc.cluster.local" />
    </when>
  </choose>
</inbound>
```

`context.Deployment.Gateway.IsManaged` is a documented `bool` — see [policy expressions context variable](https://learn.microsoft.com/azure/api-management/api-management-policy-expressions#context-variable). With this in place, Step 2's Web service URL stays pointed at whatever the managed gateway should use, and only the self-hosted instance is redirected in-cluster.

**Step 4 — Test against the right endpoint**

> ⚠️ The portal's built-in **Test** tab always routes through the **managed** gateway. It cannot validate the self-hosted path and will fail on a cluster-internal backend URL. Test the self-hosted gateway directly:

```powershell
$ip = kubectl -n self-hosted-gw get svc aks-selfhosted-gw-live-traffic `
        -o jsonpath='{.status.loadBalancer.ingress[0].ip}'

curl "http://$ip/<api-url-suffix>/customers" -H "Ocp-Apim-Subscription-Key: <key>"
```

Get the subscription key from `APIM → Subscriptions`.

#### Optional — use a named Backend instead

For reuse across several APIs, define it once at `APIM → APIs → Backends → + Add` (Custom URL), then reference it:

```xml
<set-backend-service backend-id="customer-api-incluster" />
```

### Verify reachability before changing APIM config

```powershell
kubectl -n iib-modernization get svc customer-api -o wide

kubectl -n self-hosted-gw debug -it deploy/aks-selfhosted-gw `
  --image=curlimages/curl --target=aks-selfhosted-gw -- `
  curl -sv http://customer-api.iib-modernization.svc.cluster.local/actuator/health/readiness
```

An ephemeral debug container is used because the gateway image ships without `curl`/`wget`.

### If the call times out

| Cause | Check |
|---|---|
| `NetworkPolicy` denying ingress in the target namespace | `kubectl -n <ns> get netpol` |
| Istio STRICT mTLS rejecting a sidecar-less caller | `kubectl -n <ns> get peerauthentication` plus an `istio.io/rev` label on the namespace |

To admit this gateway through a NetworkPolicy:

```yaml
ingress:
  - from:
      - namespaceSelector:
          matchLabels:
            kubernetes.io/metadata.name: self-hosted-gw
    ports:
      - protocol: TCP
        port: 8080   # pod targetPort — NOT the Service port
```

`NetworkPolicy` is enforced at the pod, so it takes the **targetPort**, while the backend URL uses the **Service port**. Same hop, two different numbers.

> The `shared-gateway-access=true` label used by `gateway-api/` is unrelated. It governs Gateway API `allowedRoutes` consent — whether an HTTPRoute may attach to a listener — and has no effect on pod-to-pod traffic.

## Troubleshooting

### `CreateContainerConfigError`

kubelet could not resolve a referenced ConfigMap or Secret. Almost always the missing token Secret:

```powershell
kubectl -n self-hosted-gw describe pod -l app=aks-selfhosted-gw | Select-String "Warning|Error|secret"
kubectl get secret aks-selfhosted-gw-token -n self-hosted-gw
```

If it reports `NotFound`, the Secret was never applied — `gateway-secret.local.yml` is gitignored, so a fresh clone won't have it. Run `create-gateway-secret.ps1` or recreate that file. The pod recovers on its own once the Secret exists — kubelet retries config assembly, no restart needed.

**Most common trigger:** changing the namespace. The Secret does not move with the Deployment and must be recreated in the new namespace.

### `401` / `403` in gateway logs

The token expired or is malformed. Portal-issued tokens default to a 30-day lifetime. Inspect the live value:

```powershell
kubectl -n self-hosted-gw get secret aks-selfhosted-gw-token `
  -o jsonpath='{.data.value}' |
  ForEach-Object { [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($_)) }
```

The decoded value must start with `GatewayKey ` and its middle field is the expiry (`GatewayKey <gw-name>&<yyyyMMddHHmm>&<signature>`). If that timestamp has passed, issue a new token and rotate:

```powershell
.\create-gateway-secret.ps1 -Token '<new-token>'
kubectl -n self-hosted-gw rollout restart deploy/aks-selfhosted-gw
```

The script adds the `GatewayKey ` prefix when missing.

### Secret drift and expiry

Manually managed tokens expire silently. For anything beyond a test cluster, source the token from Azure Key Vault using the [Secrets Store CSI Driver](https://learn.microsoft.com/azure/aks/csi-secrets-store-driver) so rotation is handled outside the cluster.

## Notes

- Review the [production guidance](https://aka.ms/self-hosted-gateway-production) before promoting this beyond dev/test — the manifest runs a single replica with no resource requests/limits, PodDisruptionBudget, or HPA.
- `aks-selfhosted-gw-instance-discovery` is a headless Service backing rate-limit sync and heartbeats between gateway instances. It matters once you scale past one replica.

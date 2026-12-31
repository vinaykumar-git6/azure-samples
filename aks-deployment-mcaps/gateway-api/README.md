# Gateway API — replacement for AGIC / Application Gateway

This folder replaces the deleted **AGIC add-on** and **Application Gateway `appgwingress`**
with the Kubernetes **Gateway API**, served by the AKS managed
**Istio service mesh** add-on (`GatewayClass: istio`).

The ingress-only App Routing Istio Gateway API implementation is disabled.
Managed Gateway API CRDs remain enabled for these routes; the separate NGINX
App Routing feature is independent and remains enabled on this cluster.

The managed mesh revision is `asm-1-30`, supported with this cluster's Kubernetes
1.36 version. Enabling the add-on does not inject sidecars into existing pods;
namespace revision labels opt future pods into injection.

Both Gateway manifests use `gateway.istio.io/name-override` to retain their
historical `*-approuting-istio` Deployment and Service names. Keep these overrides
when reapplying the manifests: changing the Service name can change its public IP.

The dedicated gateway now requires **frontend mTLS on HTTPS 443**; its HTTP
listener redirects rather than serving applications. Run
[the frontend mTLS setup and test scripts](./mtls/README.md) before applying the
dedicated Gateway so its certificate Secret exists. The shared listener remains
unchanged; its authentication boundary is separate.

Seven `Ingress` objects were left inert when AGIC was removed — they had no
controller, no `status.loadBalancer.ingress`, and were serving nothing. Each one
is reproduced here as an `HTTPRoute`.

---

## Why Gateway API instead of another Ingress controller

`Ingress` has one spec field for routing and everything else is a vendor
annotation. That is why the deleted objects carried `appgw.ingress.kubernetes.io/*`
keys that mean nothing to any other controller — the routing intent was not
portable, and there was no way to express *who* was allowed to change *what*.

Gateway API splits the single `Ingress` object along the lines of the teams that
actually own the pieces:

| Resource | Owner role | Lives in | In this folder |
|---|---|---|---|
| `GatewayClass` | Infrastructure Provider (AKS) | cluster-scoped | `istio` — managed, not authored here |
| `Gateway` | Cluster Operator | `gateway-infra`, `gateway-customer-api` | `10-gateway.yaml`, `11-gateway-customer-api.yaml` |
| `HTTPRoute` | Application Developer | the app's own namespace | `routes/*.yaml` |

The practical payoff: an application team can be given RBAC on `HTTPRoute` in
their own namespace and nothing else. They can publish and reshape their own
traffic without ever being able to touch the listener, its port, its TLS
material, or another team's routes.

---

## Layout

```
gateway-api/
├── 00-namespace.yaml                      # gateway-infra namespace
├── 01-namespace-customer-api.yaml         # gateway-customer-api namespace
├── 10-gateway.yaml                        # SHARED Gateway,    :80 listener
├── 11-gateway-customer-api.yaml           # DEDICATED Gateway, :443 mTLS; :80 redirect
├── mtls/                                 # PKI setup + tests; private keys stay outside Git
├── routes/
│   ├── 20-dpworld-customer-frontend.yaml  # /portal, /api, /health
│   ├── 21-dpworld-transaction-api.yaml    # /txn        + rewrite
│   ├── 22-dpworld-customer-api.yaml       # /           CATCH-ALL  -> shared
│   ├── 23-iib-customer-api.yaml           # /customerapi/v1/customers
│   ├── 24-netpol-web-a.yaml               # /orders     + rewrite
│   ├── 25-netpol-web-b.yaml               # /payments   + rewrite
│   ├── 26-netpol-web-c.yaml               # /inventory  + rewrite
│   └── 27-dpworld-customer-api-dedicated.yaml  # /       -> dedicated
└── 30-netpol-allow-gateway-infra.yaml     # REQUIRED: unblocks netpol-demo
```

Routes `22` and `27` send the same traffic to the same backend on two different
listeners. That is deliberate, not duplication — see "Two Gateways" below.

File prefixes are apply order, not precedence. Routing precedence is computed by
the spec from path length and is independent of file names — see below.

---

## Annotation → Gateway API conversion

Everything AGIC expressed as an annotation is either a first-class spec field
now, or has moved to where it actually belongs.

| AGIC annotation | Gateway API equivalent | Notes |
|---|---|---|
| `backend-path-prefix: /` | `filters[].type: URLRewrite` with `path.type: ReplacePrefixMatch` | Extended conformance, supported by Istio |
| `request-timeout: "30"` | `rules[].timeouts.backendRequest: 30s` | Bounds one backend attempt |
| `backend-protocol: http` | (default) | Cleartext is default; `BackendTLSPolicy` would change it |
| `health-probe-path/-port/-interval` | **moved to the pod** `readinessProbe` | No proxy-side equivalent — see below |
| `connection-draining*` | **moved to the pod** `terminationGracePeriodSeconds` + `preStop` | No proxy-side equivalent — see below |
| `use-private-ip: "true"` | Gateway-level LoadBalancer config | Was already absent from the live objects |

### The two that moved to the pod, and why that matters

Application Gateway ran its **own** health probe against pod IPs, independent of
Kubernetes. That meant a pod with a broken `readinessProbe` could still be
removed from rotation by AppGW, and vice versa — two sources of truth.

Istio has one source of truth: the Kubernetes `Endpoints` list, which is gated
entirely by the pod's `readinessProbe`. So after this migration:

> **If a Deployment has no `readinessProbe`, nothing is checking it any more.**

Before trusting this in production, confirm probes exist on:

- `dpworld/customer-api` — needs `:5000` → `/health`
- `dpworld/customer-frontend`, `dpworld/transaction-api`, `netpol-demo/web-{a,b,c}` — need `/health`
- `iib-modernization/customer-api` — needs `/actuator/health/readiness`

Likewise, connection draining is now `terminationGracePeriodSeconds: 30` plus a
`preStop` hook on the `iib-modernization/customer-api` Deployment.

---

## Path collisions and matching precedence

The seven migrated Routes attach to **one listener with no hostname**, which
preserves the old AGIC behaviour of reaching every app by raw IP on a distinct
path. (Route `27` is the exception — it attaches to the dedicated Gateway and is
scoped out of everything in this section.)

`dpworld/customer-api` claims `/`, which makes it the default backend for the
whole Gateway. This is safe *today* because Gateway API precedence is
deterministic and length-based rather than order-based: **exact match first,
then longest prefix wins**, regardless of file name, apply order, or which
namespace got there first.

Effective routing table, highest precedence first:

| # | Match | → Backend | Namespace |
|---|---|---|---|
| 1 | `/health` (Exact) | `customer-frontend-svc` | dpworld |
| 2 | `/customerapi/v1/customers` | `customer-api` | iib-modernization |
| 3 | `/inventory` | `web-c-svc` | netpol-demo |
| 4 | `/payments` | `web-b-svc` | netpol-demo |
| 5 | `/portal` | `customer-frontend-svc` | dpworld |
| 6 | `/orders` | `web-a-svc` | netpol-demo |
| 7 | `/api` | `customer-frontend-svc` | dpworld |
| 8 | `/txn` | `transaction-api-svc` | dpworld |
| 9 | `/` (catch-all) | `customer-api-service` | dpworld |

No two Routes declare the same prefix, so the tie-breakers (oldest
`creationTimestamp`, then alphabetical `namespace/name`) never come into play.

Precedence is computed per-listener. Route `27` attaches to a different Gateway,
so it never competes with anything in this table — its `/` and Route `22`'s `/`
are evaluated on separate data planes.

---

## Two Gateways: shared and dedicated

`dpworld/customer-api` is published twice, on purpose.

| | Shared | Dedicated |
|---|---|---|
| Gateway | `shared-gateway` | `customer-api-gateway` |
| Namespace | `gateway-infra` | `gateway-customer-api` |
| Route | `routes/22-…` | `routes/27-…` |
| Admits | 3 namespaces, opt-in label | `dpworld` only, immutable selector |
| Address | one IP for everything | its own IP |
| Backend | `customer-api-service:80` | `customer-api-service:80` |

The routing is identical on both: `/` prefix, no rewrite, `backendRequest: 30s`.
Only the listener differs.

### What the second Gateway actually is

Not a second routing table — a second data plane. AKS reconciles one Istio
ingress `Deployment` **and one `LoadBalancer` Service per Gateway object**, into
that Gateway's own namespace. So `customer-api-gateway` means its own proxy pods
and its own public IP:

- A DNS name and TLS cert nobody else's Route can attach behind.
- Traffic spikes, connection-pool exhaustion, and OOMs stay on one tenant's
  proxies instead of degrading the shared listener.
- Listener edits — TLS, port, Gateway-level policy — stop being a
  change-control event spanning three namespaces.

It also neutralises **Known gap #1** for this app. On the shared listener, `/`
is a cluster-wide catch-all owned by one team. On a dedicated listener, `/` is
unremarkable: the only traffic that can arrive is traffic addressed to that IP.

The cost is one Azure public IP and one ingress Deployment, billed and scheduled
for as long as the Gateway exists.

### `allowedRoutes` here is stricter than on the shared Gateway

The shared listener consents via a conventional label
(`shared-gateway-access=true`), which is **self-granting** — anyone with
namespace-write RBAC can attach without the Gateway owner reviewing anything.
The dedicated listener selects on `kubernetes.io/metadata.name: dpworld`, which
the API server stamps and nobody can edit. Widening access requires editing
`11-gateway-customer-api.yaml` — an auditable change to a reviewed file.

Stated honestly: Gateway API has no `allowedRoutes.names`, so listener consent
is namespace-granular. This admits HTTPRoutes from `dpworld`, not literally "one
Route". Attachment is opt-in from the Route side too, so `customer-frontend` and
`transaction-api` stay on the shared Gateway unless someone edits their Routes.
If single-Route enforcement must be mechanical rather than social, that is an
admission-policy job (Kyverno / Gatekeeper / VAP).

### Both paths are production

`customer-api` is served on the shared Gateway **and** the dedicated one, and
both are load-bearing. Route `22` is not a leftover — it stays. A regression on
either path is a production incident.

| Path | Gateway | Route | Match |
|---|---|---|---|
| shared | `gateway-infra/shared-gateway` | `22-dpworld-customer-api.yaml` | `/` catch-all |
| dedicated | `gateway-customer-api/customer-api-gateway` | `27-dpworld-customer-api-dedicated.yaml` | `/health`, `/api/customers` |

The real hazard of two Routes to one backend is **drift**, not the second IP.
They are independent objects — a timeout, filter, backend port, or new path rule
applied to one does not reach the other. That yields a backend whose behaviour
depends on which IP the caller used, which is harder to diagnose than an
outage. Mirror every `rules:` edit across both, and diff before shipping:

```powershell
kubectl get httproute customer-api           -n dpworld -o yaml
kubectl get httproute customer-api-dedicated -n dpworld -o yaml
```

Keeping route `22` also keeps its `/` catch-all on the shared listener, so gap
**#1** below stays open by choice rather than by oversight.

If you later want a single path:

```powershell
# 1. Repoint customer-api's DNS at the dedicated address
kubectl get gateway customer-api-gateway -n gateway-customer-api `
  -o jsonpath='{.status.addresses[0].value}'

# 2. Wait out the old record's TTL, confirm the shared IP goes quiet

# 3. Retire the shared path
kubectl delete -f routes/22-dpworld-customer-api.yaml
```

Step 3 also removes the `/` catch-all from the shared listener. After it,
unmatched traffic there 404s at the listener instead of landing in `dpworld` —
so re-check anything that was relying on that fallback, knowingly or not.

---

## Known gaps — read before production traffic

This folder is a faithful migration of what existed, not a redesign. Three
things were inherited rather than endorsed:

**1. The `/` catch-all is a cross-team coupling.** One team owns the default
backend for every other team's unmatched traffic. `11-gateway-customer-api.yaml`
removes that coupling on the dedicated listener, but route `22` stays by design
(see "Both paths are production"), so the shared catch-all remains. This gap is
accepted, not closed. The general fix for the remaining apps is per-namespace
hostnames (below).

**2. There is no TLS.** The listener is plaintext `:80`, matching the deleted
AppGW config. Anything carrying real traffic needs an `HTTPS` listener with a
`certificateRefs` secret.

**3. `/payments` is routed but firewalled — and always was.**
`08-netpol-allow-web-b-from-a.yaml` admits only `app=web-a` to `web-b`, and says
so in its own header: *"AppGW -> web-b BLOCKED"*. The `/payments` Ingress was
already pointing at a pod that refused the caller, so the migration preserves a
path that has never served traffic. `30-netpol-allow-gateway-infra.yaml`
deliberately leaves it that way — opening it is a posture change that deserves
its own review, not something to slip in under a migration. To enable it, add
`web-b` to the `matchExpressions` values in that file; route `25` already works.

### Resolved during migration — NetworkPolicy blast radius

AppGW dialled pod IPs from its own VNet subnet, outside the cluster and outside
most NetworkPolicy selectors. Traffic now originates from Istio ingress pods
**inside** the cluster in `gateway-infra`, which broke every inherited rule in
`netpol-demo` at once:

| Pod | Inherited rule | Survives migration? |
|---|---|---|
| `web-a` | `ipBlock: 10.0.17.0/24` + `role=client` | ❌ subnet deleted with AppGW |
| `web-b` | `app=web-a` only | ❌ by design, see gap 3 |
| `web-c` | `ipBlock: 10.0.17.0/24` + `podSelector: {}` | ❌ bare podSelector is same-namespace only |

The `podSelector: {}` case is the subtle one — it reads as "any pod" but is
scoped to `netpol-demo`, so it never matched `gateway-infra`.

`30-netpol-allow-gateway-infra.yaml` restores `web-a` and `web-c` by selecting
`gateway-infra` via its API-server-managed `kubernetes.io/metadata.name` label.
It is additive, so the inherited pod-to-pod rules are untouched and the demo
still teaches what it always did.

This failure mode is worth internalising: the drop happens in the CNI, **below**
the Gateway's field of view. The HTTPRoute reports `Accepted=True` and
`ResolvedRefs=True` while every request times out. Green status, no traffic.

The same trap applies to the dedicated Gateway, whose proxies run in
`gateway-customer-api` — a source namespace no existing policy accounts for.
Checked: every NetworkPolicy in this repo lives in `netpol-demo`, and `dpworld`
has none, so `customer-api` is reachable from the new namespace with no extra
rule. If a policy is ever added to `dpworld`, it must admit
`gateway-customer-api`, not just `gateway-infra`.

### Hardening step 1 — hostname isolation

The single highest-value change. Add a hostname to each Route so namespaces stop
sharing one flat path space:

```yaml
spec:
  hostnames:
    - dpworld.apps.example.com
```

The catch-all then only catches traffic for *its own* host, and teams can add,
rename, or remove paths without coordinating with each other.

### Hardening step 2 — TLS

Add an `https` listener to `10-gateway.yaml`, then repoint
`parentRefs[].sectionName` from `http` to `https`. Do the same in
`11-gateway-customer-api.yaml` — the two Gateways are configured independently,
so a cert on one does nothing for the other.

---

## Apply

```powershell
cd aks-deployment-mcaps/gateway-api

# 1. Infrastructure namespaces (cluster operator)
kubectl apply -f 00-namespace.yaml
kubectl apply -f 01-namespace-customer-api.yaml

# 2. Opt each app namespace in to the SHARED listener.
#    This is the consent half of allowedRoutes — without the label, an
#    HTTPRoute in that namespace is rejected with NotAllowedByListeners.
#    The dedicated Gateway needs no equivalent step: it selects on the
#    API-server-managed kubernetes.io/metadata.name label instead.
kubectl label namespace dpworld           shared-gateway-access=true --overwrite
kubectl label namespace iib-modernization shared-gateway-access=true --overwrite
kubectl label namespace netpol-demo       shared-gateway-access=true --overwrite

# 3. The Gateways. AKS reconciles a managed Istio ingress Deployment and a
#    LoadBalancer Service PER GATEWAY, into that Gateway's own namespace.
#    Two Gateways therefore means two public IPs.
kubectl apply -f 10-gateway.yaml
kubectl apply -f 11-gateway-customer-api.yaml
kubectl wait --for=condition=Programmed gateway/shared-gateway       -n gateway-infra        --timeout=300s
kubectl wait --for=condition=Programmed gateway/customer-api-gateway -n gateway-customer-api --timeout=300s

# 4. The routes (application teams). Route 27 attaches to the dedicated
#    Gateway, so step 3 must land first or it reports Accepted=False.
kubectl apply -f routes/

# 5. Unblock netpol-demo. NOT optional — that namespace has a default-deny
#    policy keyed to the deleted AppGW subnet, so /orders and /inventory
#    return timeouts until this lands. See "Known gaps" for why.
kubectl apply -f 30-netpol-allow-gateway-infra.yaml
```

## Verify

```powershell
# Both Gateways must be Accepted=True AND Programmed=True, each with its own address.
kubectl get gateway -A

# Every Route must show its Gateway as a parent.
# Accepted=False on a shared-gateway Route almost always means the namespace
# label from step 2 is missing. Accepted=False on route 27 means the dedicated
# Gateway is not Programmed yet, or the Route moved out of dpworld.
kubectl get httproute -A

# Full attachment status, including ResolvedRefs (backend Service exists / port matches).
kubectl describe httproute -A | Select-String -Pattern 'Name:|Accepted|ResolvedRefs|Reason:'

# Smoke test each path, with the expected result alongside.
# /payments is EXPECTED to fail: web-b admits only web-a. See "Known gaps".
$GW = kubectl get gateway shared-gateway -n gateway-infra -o jsonpath='{.status.addresses[0].value}'
$expect = [ordered]@{
  '/health'                    = '200'
  '/customerapi/v1/customers'  = '200'
  '/inventory'                 = '200'
  '/portal'                    = '200'
  '/orders'                    = '200'
  '/api'                       = '200'
  '/txn'                       = '200'
  '/'                          = '200'
  '/payments'                  = 'blocked by NetworkPolicy (expected)'
}
foreach ($p in $expect.Keys) {
  $code = curl.exe -s -m 10 -o NUL -w '%{http_code}' "http://$GW$p"
  "{0,-28} got={1,-5} expect={2}" -f $p, $code, $expect[$p]
}

# Dedicated HTTP now redirects to HTTPS; HTTPS requires a trusted client cert.
$CGW = kubectl get gateway customer-api-gateway -n gateway-customer-api -o jsonpath='{.status.addresses[0].value}'
curl.exe -s -m 10 -o NUL -w "dedicated / -> %{http_code} (expect 301)`n" "http://$CGW/"
pwsh -File .\mtls\Test-FrontendMtls.ps1
```

## Roll back

The Routes and the Gateways are independent — removing the Routes stops traffic
but leaves both load balancers and their IPs in place.

```powershell
kubectl delete -f routes/                        # traffic off, IPs retained
kubectl delete -f 30-netpol-allow-gateway-infra.yaml  # restores netpol-demo default-deny
kubectl delete -f 11-gateway-customer-api.yaml   # deletes the dedicated LB + its IP
kubectl delete -f 10-gateway.yaml                # deletes the shared LB + its IP
kubectl delete -f 01-namespace-customer-api.yaml
kubectl delete -f 00-namespace.yaml
kubectl label namespace dpworld           shared-gateway-access-
kubectl label namespace iib-modernization shared-gateway-access-
kubectl label namespace netpol-demo       shared-gateway-access-
```

The seven original `Ingress` objects are untouched by everything in this folder.
They remain inert (no controller) and can be deleted once these Routes are
confirmed working.

---

## Reference

- [Gateway API — API overview](https://gateway-api.sigs.k8s.io/docs/concepts/api-overview/)
- [Gateway API — roles and personas](https://gateway-api.sigs.k8s.io/docs/concepts/roles-and-personas/)
- [AKS — managed Istio service mesh](https://learn.microsoft.com/azure/aks/istio-deploy-addon)
- [AKS — Istio Gateway API ingress and name overrides](https://learn.microsoft.com/azure/aks/istio-gateway-api)
- [AKS — App Routing Gateway API compatibility and disable operation](https://learn.microsoft.com/azure/aks/app-routing-gateway-api)

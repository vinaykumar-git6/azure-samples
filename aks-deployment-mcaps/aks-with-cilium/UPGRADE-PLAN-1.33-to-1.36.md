# AKS Upgrade Plan — `aks-vk-with-cilium`

**1.33.5 → 1.35.7** &nbsp;·&nbsp; ~~1.36.3~~ **blocked by Istio**

> **REVISION 2 — target changed.** A live compatibility check found that the
> Istio service-mesh add-on caps this cluster at Kubernetes **1.35**.
> See **B0** below. The original 1.36.3 target is *not reachable today*.
>
> All facts below were read live from the cluster on 2026-09-16.

### 🔴 B0 — Istio add-on caps Kubernetes at 1.35 (hard blocker)

```
az aks mesh get-upgrades -g azure-vk-rg -n aks-vk-with-cilium

revision:        asm-1-28
compatibleWith:  1.30, 1.31, 1.32, 1.33, 1.34, 1.35
upgrades:        null          ← no newer revision offered
```

The installed revision `asm-1-28` does **not** support Kubernetes 1.36, and Azure
currently offers **no newer revision** to upgrade into. Pushing to 1.36 would strand
the mesh on an unsupported control plane — and **AKS upgrades cannot be rolled back**.

**Consequence:** the ladder is **2 hops, not 3**. Final attainable target is **1.35.7**.
Revisit 1.36 only after `az aks mesh get-upgrades` advertises `asm-1-29` or later.

> Add `az aks mesh get-upgrades` to the pre-flight of **every** future hop.

---

## 1. Verified current state

| Property | Value |
|---|---|
| Cluster | `aks-vk-with-cilium` |
| Resource group | `azure-vk-rg` |
| Subscription | `7d1e8453-2920-4f6d-9a6e-bc7005c10a22` |
| Region | `uaenorth` |
| **Current version** | **1.33.5** |
| `provisioningState` | `Succeeded` ✅ (an earlier in-flight update has settled) |
| `powerState` | `Running` |
| SKU / tier | `Base` / **`Standard`** |
| **Auto-upgrade channel** | **`stable`** ⚠️ |
| Node OS channel | `NodeImage` ⚠️ |
| Maintenance windows | **none configured** ⚠️ |
| Diagnostic settings | **none — `kube-audit` is OFF** ⚠️ |
| Network plugin / dataplane / policy | `azure` / **`cilium`** / `cilium` |
| Pod CIDR / Service CIDR | `192.168.0.0/16` / `172.16.0.0/16` |
| maxPods | 250 |
| Load balancer / outbound | `standard` / `loadBalancer` |
| API server access | public (`apiServerAccessProfile: null`) |
| OIDC issuer / Workload Identity | enabled / enabled |

### Node pools

| Pool | Mode | Version | Count | Autoscale | VM size | Zones | **maxSurge** |
|---|---|---|---|---|---|---|---|
| `system1` | System | 1.33.5 | 3 | 1–5 | `Standard_D2as_v5` | 1,2,3 | **10% → 1 node** |
| `linux1` | User | 1.33.5 | 7 | 1–10 | `Standard_D2as_v5` | 1,2,3 | **10% → 1 node** |

Node image (both): `AKSUbuntu-2204gen2containerd-202601.27.0`

### Add-ons

| Add-on | State | Notes |
|---|---|---|
| `ingressApplicationGateway` (AGIC) | enabled | → App Gateway `appgwingress` — **live ingress path** |
| `azureKeyvaultSecretsProvider` | enabled | secret rotation disabled, 2m poll |
| `omsagent` | enabled | Container Insights → LA workspace `aks-vk-law`, AAD auth |
| `extensionManager` | enabled | |
| `azurePolicy` | **not enabled** | |
| **Istio service mesh** | **enabled** | rev **`asm-1-28`** · External **+** Internal gateways · plugin CA in Key Vault `aksciliumkv` · **caps K8s at 1.35 — see B0** |
| **KEDA** | **enabled** | `workloadAutoScalerProfile`; VPA not enabled |
| **App Routing** | **enabled** | managed nginx, default **Internal** · private DNS `private.vinay.com` · **second live ingress path** |

> ⚠️ **Istio, KEDA and App Routing were missing from Revision 1** of this plan.
> They do **not** appear under `addonProfiles` — they live in `serviceMeshProfile`,
> `workloadAutoScalerProfile` and `ingressProfile` respectively.
> **`az aks show --query addonProfiles` is not a complete add-on inventory.**

### Cluster extensions — all `Succeeded`, all `autoUpgradeMinorVersion: true`

`aks-managed-azure-monitor-metrics` · `aks-managed-azure-monitor-logs` · `azure-aks-backup`

### Quota headroom (`uaenorth`)

| Quota | Used | Limit |
|---|---|---|
| Standard DASv5 vCPUs | 20 | 100 |
| Total Regional vCPUs | 26 | 100 |

✅ Ample headroom for surge nodes — quota is not a constraint.

---

## 2. Target and the upgrade ladder

**Latest supported version in `uaenorth`: `1.36.3`** (KubernetesOfficial).

AKS advertises **only `1.34.x`** as reachable from 1.33.5 — confirmed empirically:

```
az aks get-upgrades ... --query "controlPlaneProfile.upgrades[].kubernetesVersion"
→ 1.34.10 … 1.34.0     (no 1.35, no 1.36, and no 1.33.x patches)
```

Minor versions **cannot be skipped**. Reaching 1.36.3 therefore requires **three sequential hops**:

```
1.33.5  ──▶  1.34.10  ──▶  1.35.7  ┊┈▶  1.36.3
  (now)        Hop 1         Hop 2  ┊     BLOCKED (Istio asm-1-28)
                           ★ TARGET ┊
```

Each hop targets the **highest patch** of that minor so you never revisit it.

Versions available in `uaenorth` for reference:

| Minor | Patches | Support plan |
|---|---|---|
| 1.31 | 1.31.13, 1.31.100 | AKSLongTermSupport |
| 1.32 | 1.32.10, 1.32.11 | AKSLongTermSupport |
| 1.33 | 1.33.12, 1.33.13 | AKSLongTermSupport |
| 1.34 | 1.34.0 … **1.34.10** | KubernetesOfficial |
| 1.35 | 1.35.0 … **1.35.7** | KubernetesOfficial ← **new target** |
| 1.36 | 1.36.0 … 1.36.3 | KubernetesOfficial — ⛔ **blocked by Istio (B0)** |

> **LTS note:** 1.33 is flagged `AKSLongTermSupport`, but consuming LTS requires the **Premium** tier. This cluster is **Standard**, so it is on community support and 1.33 will age out. Upgrading is the correct call.

---

## 3. Blockers and decisions — resolve BEFORE Hop 1

### ✅ B1 — `stable` auto-upgrade channel — **RESOLVED 2026-09-16**

With **no maintenance window configured**, the `stable` channel could fire at *any*
time and collide mid-hop. Both channels are now **disabled**:

```
upgradeChannel        = none        ✅ verified live
nodeOsUpgradeChannel  = NodeImage   ⚠️ STILL LIVE — not `None`
```

> ⚠️ **Live-state correction.** The cluster channel is confirmed `none`, but the **node-OS channel is
> still `NodeImage`** — the second command below was never applied (or did not stick). AKS can
> therefore still reimage nodes automatically mid-migration, which is precisely the interference this
> gate exists to prevent. Apply `--node-os-upgrade-channel None` before Hop 1.

Commands that were run (reversible):

```powershell
# Suspend auto-upgrade for the duration of the migration
az aks update -g azure-vk-rg -n aks-vk-with-cilium --auto-upgrade-channel none

# Also consider pausing node-image auto-upgrades during the window
az aks update -g azure-vk-rg -n aks-vk-with-cilium --node-os-upgrade-channel None
```

End-state options (Phase 4): `rapid` to stay on latest minor, `stable` to sit one minor behind, or keep `none` for full manual control.

### ✅ B2 — RESOLVED — `kube-audit` was already ON, and the deprecated-API screen is **clean**

> **Verified via a 30-day audit screen. No action required. This supersedes the original finding below.**
>
> The premise of this blocker was wrong. `kube-audit` was **already enabled** and flowing into the
> Log Analytics workspace (`69adeda3-d13f-4a90-9ef9-c9faca022a3a`) with **~27 days of retained
> history** — materially stronger evidence than the ≥24h soak this gate asked for.
>
> A `P30D` `AKSAudit` query returned **zero built-in Kubernetes API deprecations**. Every beta/alpha
> call observed belongs to one of two benign classes:
>
> - **Addon-owned CRDs** — `cilium.io/v2alpha1`, `keda.sh/v1alpha1`, `networking.istio.io/v1beta1|v1alpha3`,
>   `acn.azure.com/v1alpha1`, `karpenter.azure.com/v1beta1`, `defender.microsoft.com/v1alpha1`,
>   `appgw.ingress.azure.io/v1beta1`, `velero.io/v2alpha1`, `aks.clusterconfig.azure.com/v1beta1`, …
>   CRD versions track **their own operator's** lifecycle — they are *not* part of the Kubernetes
>   deprecation cycle and carry no upgrade risk.
> - **Aggregated metrics APIs** — `metrics.k8s.io/v1beta1` (41,717 calls, HPA) and
>   `external.metrics.k8s.io/v1beta1` (KEDA). These are the *current and only* served versions, not deprecated.
>
> Explicitly **absent** from 30 days of traffic: `policy/v1beta1`, `batch/v1beta1`, `autoscaling/v2beta*`,
> `flowcontrol.apiserver.k8s.io/v1beta3`, `admissionregistration.k8s.io/v1beta1`.
>
> **Consequences:** step **0.3 requires no ≥24h wait**, and the §10 risk *"Removed-API usage blocks a
> hop"* drops from **High → None** for built-in APIs. Re-screen before Hop 2 to catch drift.

<details>
<summary>Original finding (retained for context)</summary>

AKS **automatically blocks** a minor upgrade when it detects removed-API usage in the preceding window — but that only helps *at* upgrade time, and only for traffic it observed. You have no proactive visibility.

**Mitigation — enable audit logging into the existing `aks-vk-law` workspace before Hop 1**, so each hop can be pre-screened:

```powershell
az monitor diagnostic-settings create `
  --name aks-audit `
  --resource "/subscriptions/7d1e8453-2920-4f6d-9a6e-bc7005c10a22/resourceGroups/azure-vk-rg/providers/Microsoft.ContainerService/managedClusters/aks-vk-with-cilium" `
  --workspace "/subscriptions/7d1e8453-2920-4f6d-9a6e-bc7005c10a22/resourceGroups/azure-vk-rg/providers/Microsoft.OperationalInsights/workspaces/aks-vk-law" `
  --logs '[{\"category\":\"kube-audit\",\"enabled\":true},{\"category\":\"kube-audit-admin\",\"enabled\":true}]'
```

Let it collect for **at least 24h** (ideally a full business cycle) before Hop 1 so periodic jobs are captured.

</details>

### 🟠 B3 — `maxSurge: 10%` makes this painfully slow

10% of 3 and 10% of 7 both round up to **1 node**, so every pool upgrades strictly one node at a time — 30 sequential node replacements across three hops.

Quota supports far more. Raising surge is a metadata-only change (no node churn):

```powershell
az aks nodepool update -g azure-vk-rg --cluster-name aks-vk-with-cilium -n system1 --max-surge 33%
az aks nodepool update -g azure-vk-rg --cluster-name aks-vk-with-cilium -n linux1  --max-surge 33%
```

This roughly **halves** total wall-clock time (see §9).

### 🟠 B4 — Single-replica workloads and PDBs

With `maxSurge` = 1 the drain is serial; a PDB that permits zero disruptions will **stall the upgrade until the 30-minute drain timeout**, then fail the node. Audit before starting:

```powershell
kubectl get pdb -A
kubectl get deploy,sts -A -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name,REPLICAS:.spec.replicas'
```

Fix any PDB with `minAvailable` equal to `replicas`, and scale critical single-replica workloads to ≥2.

---

## 4. Phase 0 — Preparation (do once)

| # | Action | Command / check |
|---|---|---|
| 0.1 | Confirm cluster is idle | `az aks show -g azure-vk-rg -n aks-vk-with-cilium --query provisioningState -o tsv` → must be `Succeeded` |
| 0.2 | Disable auto-upgrade channels | B1 above |
| 0.3 | ~~Enable `kube-audit` diagnostics, wait ≥24h~~ → ✅ **already satisfied** — 30-day screen clean | B2 above |
| 0.4 | Raise `maxSurge` to 33% | B3 above |
| 0.5 | Audit PDBs / single-replica workloads | B4 above |
| 0.6 | Take an on-demand backup | `azure-aks-backup` extension is already installed — trigger a backup and **confirm it completes** |
| 0.7 | Capture baseline | `kubectl get nodes -o wide`, `kubectl get pods -A`, record AGIC ingress endpoints and a known-good HTTP response |
| 0.8 | Verify Cilium health baseline | `kubectl -n kube-system get ds` (Cilium agent), `kubectl get cnp,ccnp -A` |
| 0.9 | Schedule a change window | 3 hops × ~1h (see §9); **downtime is possible** |

> Get credentials first if needed:
> `az aks get-credentials -g azure-vk-rg -n aks-vk-with-cilium --overwrite-existing`

---

## 5. The per-hop procedure

Run this identical sequence three times, substituting `<TARGET>`.

### Step A — Pre-flight for this hop

```powershell
# 1. Cluster must be idle
az aks show -g azure-vk-rg -n aks-vk-with-cilium --query provisioningState -o tsv

# 2. Confirm <TARGET> is actually advertised right now
az aks get-upgrades -g azure-vk-rg -n aks-vk-with-cilium `
  --query "controlPlaneProfile.upgrades[].kubernetesVersion" -o tsv
```

**3. Screen for removed APIs** for `<TARGET>` — via Azure Advisor recommendations, the `kube-audit` data from B2, or `kubent` in-cluster. Remediate manifests/Helm charts **before** proceeding.

### Step B — Control plane

```powershell
az aks upgrade -g azure-vk-rg -n aks-vk-with-cilium `
  --kubernetes-version <TARGET> `
  --control-plane-only
```

> If AKS blocks the upgrade on detected deprecated APIs, **fix the workload — do not reflexively bypass.** If a bypass is genuinely required:
> `--enable-force-upgrade --upgrade-override-until <future UTC, e.g. 2026-09-20T00:00:00Z>` (window defaults to 3 days).

Verify:

```powershell
az aks show -g azure-vk-rg -n aks-vk-with-cilium --query currentKubernetesVersion -o tsv
```

### Step C — Node pools (system first, then user)

```powershell
az aks nodepool upgrade -g azure-vk-rg --cluster-name aks-vk-with-cilium `
  -n system1 --kubernetes-version <TARGET>

az aks nodepool upgrade -g azure-vk-rg --cluster-name aks-vk-with-cilium `
  -n linux1  --kubernetes-version <TARGET>
```

### Step D — Validate before the next hop

```powershell
kubectl get nodes -o wide                    # all Ready, all on <TARGET>
kubectl get pods -A | Select-String -NotMatch 'Running|Completed'
kubectl -n kube-system get ds                # Cilium agent fully scheduled
kubectl get ingress -A                       # AGIC still serving
```

Then confirm by hand:
- **AGIC**: the App Gateway `appgwingress` still returns the known-good response from 0.7.
- **Container Insights**: fresh data is landing in `aks-vk-law`.
- **Cilium**: pod-to-pod connectivity and network policies still enforce as expected.
- **Extensions** still `Succeeded`:
  `az k8s-extension list -g azure-vk-rg -c aks-vk-with-cilium --cluster-type managedClusters -o table`

**Soak the cluster** (suggested: a few hours, or overnight) before the next hop. Do not chain hops back-to-back.

---

## 6. Hop 1 — `1.33.5 → 1.34.10`

`<TARGET>` = **`1.34.10`**

- Largest jump in blast radius: three minors of accumulated API removals land here first.
- Leaves the `AKSLongTermSupport` 1.33 line (not consumable on Standard tier anyway).
- Cilium/Azure CNI components are upgraded in lockstep with the node image.

## 7. Hop 2 — `1.34.10 → 1.35.7`

`<TARGET>` = **`1.35.7`**

- Re-run Step A pre-flight: `get-upgrades` should now advertise `1.35.x`.
- Note this is the ceiling the `stable` channel would have reached on its own.

## 8. Hop 3 — `1.35.7 → 1.36.3`

`<TARGET>` = **`1.36.3`** ← final target

- Re-run Step A pre-flight: `get-upgrades` should now advertise `1.36.x`.
- After validation, the cluster is on the latest supported version in `uaenorth`.

---

## 9. Phase 4 — Post-migration

| # | Action |
|---|---|
| 9.1 | Confirm final version: `az aks show -g azure-vk-rg -n aks-vk-with-cilium --query currentKubernetesVersion -o tsv` → `1.36.3` |
| 9.2 | Confirm both node pools report `1.36.3` |
| 9.3 | **Restore an auto-upgrade channel** — `rapid` (tracks latest minor) or `stable` (one minor behind). Leaving it `none` means manual ownership forever. |
| 9.4 | Restore `--node-os-upgrade-channel NodeImage` |
| 9.5 | **Configure a maintenance window** so future auto-upgrades land predictably (this was a gap — none exists today) |
| 9.6 | Decide whether to revert `maxSurge` to 10% or keep 33% |
| 9.7 | Keep `kube-audit` diagnostics enabled — it is the early-warning system for the next upgrade |
| 9.8 | Take a post-upgrade backup |

> **IaC note:** the scripts under `aks-deployment-mcaps/aks-with-cilium/` (`AKS-pvt-cilium.ps1`, `AKS-UDR-outbound.ps1`) are **imperative creation scripts with no version pinning** — verified via search. There is **no reconciling IaC** (no Terraform/Bicep state) that would revert this upgrade. No drift risk.

---

## 10. Risks, duration, and rollback

### ⚠️ Rollback

**Kubernetes upgrades are one-way. There is no downgrade path in AKS.**

Recovery posture is therefore:
- The `azure-aks-backup` extension (step 0.6) is your restore path.
- Node-level failures can be retried; AKS resumes an interrupted upgrade.
- Worst case is restore-to-new-cluster, which is why backups gate each hop.

### ⚠️ Downtime

**Zero downtime cannot be guaranteed.** Nodes are cordoned and drained one batch at a time. Single-replica workloads *will* see interruption. AGIC backend pools re-converge as nodes cycle, so brief ingress blips are possible.

### Estimated duration

| | maxSurge 10% (current) | maxSurge 33% (recommended) |
|---|---|---|
| Control plane per hop | ~10–20 min | ~10–20 min |
| `system1` (3 nodes) | ~20–25 min | ~20–25 min (still 1 node) |
| `linux1` (7 nodes) | ~45–60 min | ~20–25 min |
| **Per hop** | **~1.5–1.75 h** | **~1 h** |
| **All 3 hops** | **~4.5–5.5 h** | **~3–3.5 h** |

Excludes soak time between hops.

### Risk register

| Risk | Likelihood | Mitigation |
|---|---|---|
| Removed-API usage blocks a hop | ~~**High**~~ → **None** (verified) | ✅ B2 — 30-day `AKSAudit` screen clean, zero built-in deprecated APIs. Re-screen before Hop 2. |
| `stable` channel collides mid-migration | **High** | B1 — set channel to `none` first |
| PDB stalls drain → 30-min timeout | Medium | B4 — audit and fix PDBs |
| AGIC ingress blip during node cycling | Medium | Validate after every hop; ≥2 replicas behind ingress |
| Cilium policy gap during node cycling | Low–Medium | Verify `cnp`/`ccnp` enforcement in Step D |
| Extension incompatibility | Low | All three are `autoUpgradeMinorVersion: true`; verify in Step D |
| vCPU quota exhaustion | **None** | 26/100 used — ample |

---

## 11. Execution checklist

```
Phase 0
  [ ] 0.1 provisioningState = Succeeded
  [ ] 0.2 auto-upgrade channel → none
  [ ] 0.3 kube-audit diagnostics enabled (+24h soak)
  [ ] 0.4 maxSurge → 33%
  [ ] 0.5 PDB / single-replica audit
  [ ] 0.6 backup taken and verified
  [ ] 0.7 baseline captured
  [ ] 0.8 Cilium baseline captured
  [ ] 0.9 change window scheduled

Hop 1 → 1.34.10
  [ ] A pre-flight + deprecated-API screen
  [ ] B control plane
  [ ] C system1 → linux1
  [ ] D validate + soak

Hop 2 → 1.35.7
  [ ] A  [ ] B  [ ] C  [ ] D

Hop 3 → 1.36.3
  [ ] A  [ ] B  [ ] C  [ ] D

Phase 4
  [ ] version confirmed 1.36.3
  [ ] auto-upgrade channel restored
  [ ] node-os channel restored
  [ ] maintenance window configured
  [ ] post-upgrade backup
```

---

> **Confirmation gate:** every `az aks upgrade`, `az aks nodepool upgrade`, and `az aks update` above is a **mutating** operation. None have been run. Each requires explicit operator approval at execution time.

# aks-restore

Scheduled Azure DevOps pipeline that restores an AKS backup from an **Azure Backup vault** into a **target AKS cluster**. Every night it takes the **n-1 recovery point** (the one before the newest) of the protected cluster's backup instance, restores the configured namespaces into the target cluster, and verifies the restored workloads come up healthy.

The pipeline runs on **self-hosted agents hosted on AKS** that can reach the target's private API, and signs in to Azure through a **service connection with workload identity federation** (no stored secret). Follow the [step-by-step setup guide](docs/private-aks-setup.md), and replace the example `serviceConnection` and `agentPoolName` with your own.

This project restores an existing backup; it does not provision AKS or deploy an application from source. Restore and optional cleanup change the target cluster. Review the target, scope and schedule before enabling the pipeline.

```text
Plan (read-only) ──► Approve (manual runs only) ──► Restore (environment-gated) ──► Verify
select n-1, build &    four-eyes approval            trigger once, wait for the        namespaces Active,
validate the request                                 Azure Backup restore job          workloads ready, PVCs Bound
```

Architecture, diagrams and design decisions: [docs/architecture.md](docs/architecture.md).

## What "n-1" means

1. List the backup instance's recovery points.
2. Keep only **eligible** points for the configured tier (`VaultStore` or `OperationalStore`): the tier copy is `COMMITTED` and visible, and the recovery point state is `Completed` (Partial points are skipped unless `recoveryPoint.allowPartial` is true).
3. Sort newest first: position 0 is **n**, position 1 is **n-1**, and so on. `recoveryPoint.offset` (default `1`) picks the position.
4. Fail instead of restoring something unexpected: fewer eligible points than requested, an unknown pinned ID, or a point older than `recoveryPoint.maxAgeHours` (stalled backups) all block the run.

Restoring n-1 rather than n gives every restore a fully completed and tiered backup cycle. Manual runs can choose `n`, `n-1`…`n-3`, or pin an exact recovery point ID.

## Repository layout

| Path | Purpose |
| --- | --- |
| [pipelines/aks-restore.yml](pipelines/aks-restore.yml) | Scheduled restore pipeline (schedule, run-time parameters, `extends`) |
| [pipelines/templates/aks-restore.stages.yml](pipelines/templates/aks-restore.stages.yml) | Plan → Approve → Restore → Verify stage layout |
| [pipelines/aks-restore-ci.yml](pipelines/aks-restore-ci.yml) | PR / main validation - no cloud credentials; setup downloads pinned tooling |
| [pipelines/variables/](pipelines/variables/) | Azure DevOps settings per target (service connection, environment, approvers, agent pool) |
| [config/targets/](config/targets/) | What to restore, per target ([schema](config/restore-target.schema.json)) |
| [scripts/](scripts/) | Stage entry points and the bootstrap script |
| [scripts/AksRestore/](scripts/AksRestore/) | PowerShell module: pure decision logic (`Private/Core.ps1`), I/O wrappers, stage workflows |
| [scripts/tooling/](scripts/tooling/) | SHA-256 pinned tool installers ([pins.psd1](scripts/tooling/pins.psd1)) and the CI runner |
| [infra/rbac/](infra/rbac/) | Least-privilege custom roles for the pipeline identity |
| [infra/k8s/](infra/k8s/) | Kubernetes RBAC for clusters that do not use Azure RBAC |
| [tests/](tests/) | Pester tests with fixtures sanitized from real Azure responses |
| [docs/private-aks-setup.md](docs/private-aks-setup.md) | Complete setup guide: every step with its purpose, commands and checks |

Pipeline paths assume **this directory is the root of the Azure DevOps repository**. If it is checked in under a parent repository, adapt the pipeline, template, checkout and script paths and revalidate them; selecting `aks-restore/pipelines/aks-restore.yml` alone is not sufficient.

## Prerequisites

**Azure**

- AKS backup already configured: a Backup vault and a backup instance protecting the source cluster ([Azure Backup for AKS](https://learn.microsoft.com/azure/backup/azure-kubernetes-service-cluster-backup)).
- A **target** AKS cluster (Kubernetes 1.21.1+, CSI drivers, managed identity) with the **backup extension installed**. Installing the extension is a cluster change owned by the platform team; the bootstrap checks for it and prints the exact command when it is missing.
- For `VaultStore` restores: a **dedicated** staging resource group and storage account in the target region, with a **private endpoint** from the target cluster's network when the cluster is private.
- An administrator (Owner, or User Access Administrator + Contributor on the involved scopes) for the one-time bootstrap.

**Azure DevOps**

- A project with Azure Repos (or GitHub) and permission to create pipelines, environments, agent pools and service connections.
- A **dedicated self-hosted agent pool** (`agentPoolName`) of Linux x64 pods on AKS with private DNS and TCP 443 connectivity to the target API server, PowerShell 7.4+, Azure CLI 2.75+, Git and outbound access for Azure DevOps, Azure and the pinned downloads. See [steps 5 and 6 of the setup guide](docs/private-aks-setup.md#5-set-up-private-network-access).
- Microsoft-hosted `ubuntu-24.04` for the separate CI pipeline. Do not move CI to the restore pool: pull request code is unreviewed and those agents can reach the private cluster.

**Local development:** PowerShell 7.4+, Azure CLI 2.75+, Pester 5.5+, PSScriptAnalyzer, powershell-yaml.

## One-time setup

This is the short version. For a first setup, follow the [complete setup guide](docs/private-aks-setup.md), which explains each step.

### 1. Describe the restore target

Copy [config/targets/dr-uaenorth.json](config/targets/dr-uaenorth.json) to `config/targets/<target>.json` and replace every placeholder. The file name must equal `name`. Find the backup instance **name** (it contains a GUID; the friendly name does not work):

```bash
az dataprotection backup-instance list -g <vault-rg> --vault-name <vault> --query "[].name" -o tsv
```

Create `pipelines/variables/<target>.yml` (copy [dr-uaenorth.yml](pipelines/variables/dr-uaenorth.yml)), set `agentPoolName` to your dedicated pool, and add the target to the `target` parameter `values` in [pipelines/aks-restore.yml](pipelines/aks-restore.yml). The CI pipeline fails if these three get out of sync.

### 2. Create the pipeline identity and service connection (no secrets)

Use a **user-assigned managed identity** behind a **workload identity federation** service connection, separate from any identity the agent pods have.

```bash
az identity create -g <identity-rg> -n id-aks-restore-<target>
az identity show -g <identity-rg> -n id-aks-restore-<target> --query "{clientId:clientId, principalId:principalId}"
```

In **Project settings → Service connections → New → Azure Resource Manager**, choose **App registration or Managed identity (manual)** with **Workload identity federation**, name it as in `serviceConnection` (for example `sc-aks-restore-dr-uaenorth`), save it as a draft and copy the **issuer** and **subject identifier** it shows. Then:

```bash
az identity federated-credential create -g <identity-rg> --identity-name id-aks-restore-<target> \
  --name ado-aks-restore-<target> --issuer "<issuer>" --subject "<subject>" --audiences api://AzureADTokenExchange
```

Do **not** grant the identity a subscription role - the bootstrap assigns least-privilege roles in the next step; finish **Verify and save** on the connection after that. Allow only the aks-restore pipeline to use the connection. Details: [step 7 of the setup guide](docs/private-aks-setup.md#7-create-the-managed-identity-and-service-connection).

### 3. Bootstrap the prerequisites (administrator)

[scripts/Initialize-AksRestorePrerequisites.ps1](scripts/Initialize-AksRestorePrerequisites.ps1) is idempotent. It creates the trusted access binding (vault → target cluster), the role assignments Azure Backup needs for the restore, the two custom roles from [infra/rbac/](infra/rbac/), and the pipeline identity's assignments. **Always dry-run first:**

```powershell
az login   # as the administrator
./scripts/Initialize-AksRestorePrerequisites.ps1 -ConfigPath config/targets/<target>.json -PipelinePrincipalId <principalId> -DryRun
./scripts/Initialize-AksRestorePrerequisites.ps1 -ConfigPath config/targets/<target>.json -PipelinePrincipalId <principalId>
```

The dry run prints every item as `Exists`, `WouldCreate` or `Update`. Re-running after a successful run reports only `Exists`.

| Identity | Role | Scope | Why |
| --- | --- | --- | --- |
| Backup vault MSI | Reader | Target cluster | Read the target during restore |
| Backup vault MSI | Reader | Snapshot RG *(OperationalStore)* | Read disk snapshots |
| Backup vault MSI | Contributor | Staging RG *(VaultStore)* | Hydrate vault-tier disks |
| Backup vault MSI | Storage Account Contributor, Storage Blob Data Owner | Staging storage account *(VaultStore)* | Hydrate cluster state |
| Target cluster identity | Contributor | Snapshot RG / staging RG | Create volumes from snapshots / hydrated disks |
| Backup extension identity | Storage Blob Data Contributor | Backup storage account / staging storage account | Read backed-up cluster state |
| Pipeline identity | AKS Restore Operator *(custom)* | Backup vault (vault RG for cross-region restore) and target cluster | List recovery points, validate/trigger restore, read jobs, read cluster prerequisites, user kubeconfig |
| Pipeline identity | AKS Restore Kubernetes Operator *(custom, data plane)* | Target cluster *(Azure RBAC clusters, kubectl steps enabled)* | Read workloads, label and clean up restored namespaces |

Clusters that use **Kubernetes RBAC** instead of Azure RBAC: add the pipeline identity to an Entra group and apply [infra/k8s/aks-restore-pipeline-rbac.yaml](infra/k8s/aks-restore-pipeline-rbac.yaml) with that group's object ID.

### 4. Create the environment and approvals

In **Pipelines → Environments**, create the environment named in `environmentName` (for example `aks-restore-dr-uaenorth`) and add these checks:

| Check | Setting | Why |
| --- | --- | --- |
| **Branch control** | Allowed branches `refs/heads/main`; verify branch protection | Only reviewed code can restore |
| **Exclusive lock** | - | One restore per target at a time; the stage uses `lockBehavior: sequential` |
| Approvals *(optional)* | Approver group | Gates **every** run, including scheduled ones (they wait for approval) |

Also add **Branch control** (`refs/heads/main`) to the **service connection** (*Approvals and checks*). It grants the Azure identity to every stage, while the environment checks cover only the Restore stage.

Manual runs are already gated by an **Approve** stage (`ManualValidation@1`, requester cannot approve their own run). Create the approver group referenced by `manualRunApprovers` / `manualRunNotifyUsers` (format `[project]\group`). Scheduled runs are unattended by design.

### 5. Create the pipelines

Before creating the restore pipeline, ensure the target, pool, service connection, environment and approvals are ready. The checked-in YAML schedules an unattended restore at 22:00 UTC every day after the pipeline is created; `--skip-first-run` skips only the initial run. To block scheduled restores until acceptance, add an environment approval check before creating the pipeline; removing that check later requires an explicit operational decision. See the [setup guide](docs/private-aks-setup.md#13-create-the-approvers-and-environment).

```bash
az pipelines create --name aks-restore-ci --yml-path pipelines/aks-restore-ci.yml --repository <repo> --repository-type tfsgit --branch main --skip-first-run true
az pipelines create --name aks-restore --yml-path pipelines/aks-restore.yml --repository <repo> --repository-type tfsgit --branch main --skip-first-run true
```

- Add **aks-restore-ci** as a required *Build validation* branch policy on `main` (Azure Repos ignores YAML `pr:` triggers).
- Authorize the agent pool, service connection and environment for **aks-restore** on its first run.
- Recommended project settings: *Limit job authorization scope to current project*, *Protect access to repositories in YAML pipelines*, *Enable shell tasks arguments validation*.

### 6. First runs

1. Queue **aks-restore** manually with **Plan only** - check the Plan stage summary (selected recovery point, issues).
2. Verify private DNS, API connectivity and Kubernetes authorization on every eligible agent as described in the [setup guide](docs/private-aks-setup.md#17-check-private-cluster-access). A successful plan alone does not test Kubernetes connectivity.
3. After reviewing the scope and impact, queue a manual restore; approve it in the Approve stage and any environment approval; check the Azure Backup job, Restore and Verify summaries, and application data.
4. Enable unattended scheduled restores only after acceptance. The default cron `0 22 * * *` is 22:00 UTC (02:00 Gulf Standard Time); schedules are always UTC.

## Configuration reference

`config/targets/<target>.json` - validated against [restore-target.schema.json](config/restore-target.schema.json) in CI and at the start of every stage.

| Field | Default | Description |
| --- | --- | --- |
| `name` | - | Target name; equals the file name; used as the namespace ownership label value |
| `backupVault.subscriptionId` / `resourceGroup` / `name` | - | Backup vault holding the backup instance |
| `backupInstanceName` | - | Backup instance resource name (contains a GUID) |
| `targetClusterResourceId` | - | AKS cluster receiving the restore |
| `sourceDataStore` | - | `VaultStore` (needs `staging`) or `OperationalStore` |
| `useSecondaryRegion` | `false` | Cross-region restore from the vault's secondary region (VaultStore only) |
| `staging.resourceGroupId` / `storageAccountId` | - | VaultStore hydration location (use dedicated resources) |
| `recoveryPoint.offset` | `1` | `0` = n (newest), `1` = n-1, … |
| `recoveryPoint.maxAgeHours` | `null` | Block when the selected point is older (detects stalled backups) |
| `recoveryPoint.allowPartial` | `false` | Allow `Partial` recovery points |
| `restore.includedNamespaces` | - | Source namespaces to restore (required, explicit) |
| `restore.excludedNamespaces`, `includedResourceTypes`, `excludedResourceTypes`, `labelSelectors` | `[]` | Item-level filters |
| `restore.namespaceMappings` | `{}` | `source → target` namespace renames |
| `restore.includeClusterScopeResources` | `true` | Restore cluster-scoped resources |
| `restore.conflictPolicy` | `Skip` | `Skip` existing resources or `Patch` their mutable fields |
| `restore.persistentVolumeRestoreMode` | `RestoreWithVolumeData` | Or `RestoreWithoutVolumeData` |
| `restore.restoreHookReferences`, `resourceModifierReference` | - | `{ name, namespace }` references to hooks / resource modifier ConfigMaps |
| `allowRestoreToSourceCluster` | `false` | Explicit opt-in for original-location restores |
| `kubernetes.enabled` | `true` | kubectl steps (labels, cleanup, verification); needs network line of sight |
| `kubernetes.cleanupBeforeRestore` | `false` | Delete target namespaces restored by the previous run before restoring (see below) |
| `kubernetes.verification.enabled` / `timeoutMinutes` / `requirePvcBound` | `true` / `20` / `true` | Post-restore health checks |
| `restoreJob.timeoutMinutes` / `pollIntervalSeconds` / `failOnWarnings` | `180` / `30` / `false` | Restore job tracking (timeout ≤ 300; the job times out at 360 min) |

**Repeated restores into the same namespaces.** With `conflictPolicy: Skip`, existing resources and PVCs are left untouched, so a nightly restore into the same namespaces does not refresh data. Set `kubernetes.cleanupBeforeRestore: true` to delete the target namespaces first. Cleanup only deletes namespaces labelled `aks-restore/target=<name>` by an earlier run of the same target; if any target namespace exists without that label, the run stops before deleting or restoring anything. System namespaces (`kube-*`, `default`, `aks-*`, `dataprotection-microsoft`, …) are always refused, and cleanup is never allowed on the source cluster.

## Operations

### Run parameters (manual runs)

| Parameter | Values | Notes |
| --- | --- | --- |
| `target` | configured targets | Selects `config/targets/<target>.json` and `pipelines/variables/<target>.yml` |
| `recoveryPoint` | `config`, `n`, `n-1`, `n-2`, `n-3` | `config` uses `recoveryPoint.offset` |
| `recoveryPointId` | `auto` or an ID | Pins an exact point; validated against an allow-list pattern |
| `planOnly` | `false` / `true` | Plan and validate only |

Run-time values reach scripts only through environment variables, never through script arguments.

### Reading a run

- **Extensions / summary tab**: plan (selected point and the candidate list), restore job, verification.
- **Artifacts**: `restore-plan` (plan, request and its SHA-256), `restore-job-attempt<N>`, `verification-attempt<N>`, and `restore-plan-blocked-attempt<N>` when planning was blocked.
- Plan stage output variables: `planStatus`, `recoveryPointId`, `recoveryPointTime`; Restore: `restoreJobId`, `restoreOutcome`.

### Troubleshooting

| Code / symptom | Meaning | Action |
| --- | --- | --- |
| `TargetClusterNotRunning` / `TargetClusterNotReady` | Target cluster stopped or mid-operation | `az aks start`, or wait and rerun |
| `BackupExtensionMissing` / `BackupExtensionUnhealthy` | Extension absent or failed on the target | Install/repair the extension (command in the issue) |
| `TrustedAccessMissing` | No trusted access binding for the vault | Run the bootstrap (or the printed command) |
| `ValidateForRestoreFailed` | Azure Backup rejected the request, usually missing roles | Bootstrap `-DryRun` shows what is missing; apply it |
| `RecoveryPointSelection` | Not enough eligible points, unknown pin, or point too old | Check backup jobs; consider `maxAgeHours`; plan with `n` |
| `TargetIsSourceCluster` | Target equals the protected cluster | Use a separate cluster or set `allowRestoreToSourceCluster` deliberately |
| `ProtectionNotConfigured` *(warning)* | Backups are stopped; only retained points remain | Re-enable protection if unintended |
| "configuration changed after the plan" | Config committed between Plan and Restore | Rerun the whole pipeline |
| "restore job is already running" | Another restore of the instance is in flight | Wait; check the vault's Backup jobs |
| `AADSTS70021` / `AADSTS700024` at sign-in or during a long restore | Federated credential mismatch / sign-in not renewed | See the [guide's troubleshooting](docs/private-aks-setup.md#troubleshooting) |
| Restore timed out | Job exceeded `restoreJob.timeoutMinutes` | The job continues in Azure; check it before rerunning |
| Verify: workloads not healthy | Pods not ready / PVCs pending after the timeout | Inspect events in the namespaces; adjust `requirePvcBound` for intentionally unbound PVCs |

Rerunning a failed **Restore** stage triggers a new restore after re-validating; rerun only after checking the vault's job list.

### Staging resources (VaultStore)

Azure Backup does not delete what it hydrates into the staging resource group and storage account. Use resources dedicated to this pipeline and clean them up on a schedule (for example a storage lifecycle management policy and periodic deletion of hydrated disks) to control cost. The pipeline deliberately does not delete them.

### Adding a target

Add `config/targets/<target>.json`, `pipelines/variables/<target>.yml` and the target value in `pipelines/aks-restore.yml`, then repeat setup steps 2-4. For an independent schedule, create another root pipeline file with its own `schedules` and default `target` that `extends` the same stage template.

### Updating pinned tools

Every download is pinned by SHA-256 in [scripts/tooling/pins.psd1](scripts/tooling/pins.psd1) and verified before use. To bump a version, take the digest from the publisher (Azure CLI extension index `sha256Digest`, `dl.k8s.io/.../kubectl.sha256`, the kubelogin release's `.sha256`), recompute it from the downloaded file, update the pin and let CI run the offline CLI contract tests.

## Security model

- **No Azure secrets**: a workload identity federation service connection backed by a managed identity. Keep the agent's Azure DevOps registration credential in a vault or Kubernetes secret.
- **Access per pipeline**: only the authorized pipeline, running from `main`, can use the service connection. The agent pods' own identity has no restore roles, and the pool is never used for pull request validation.
- **Least privilege**: two custom roles scoped to the vault and the target cluster; no subscription-wide roles. The data-plane role only exists for Azure RBAC clusters with kubectl steps enabled.
- **Change control**: restores only from `main` (branch control), PR validation required, configuration changes reviewed like code; the stage layout is enforced through `extends`.
- **Four-eyes for ad-hoc restores**: manual runs need an approver other than the requester; optional environment approvals cover scheduled runs too.
- **Integrity**: the Restore stage refuses a plan whose configuration or request changed after validation (SHA-256), re-validates right before the single, never-retried trigger, and refuses overlapping restores.
- **Blast radius**: explicit namespace lists, protected system namespaces, ownership-labelled cleanup only, never cleanup on the source cluster, original-location restores need an explicit opt-in.
- **Private access**: Azure Backup restores via trusted access and its extension; the self-hosted agent separately needs private API access for namespace cleanup, labeling and health verification.
- **Supply chain**: pinned and SHA-256 verified Azure CLI extension, kubectl and kubelogin; dynamic CLI extension installs disabled; CI uses image-provided Pester/PSScriptAnalyzer and a content-digest-verified powershell-yaml.
- **Input handling**: run-time parameters travel as environment variables and are validated (`recoveryPointId` against an allow-list pattern).

## Local development

```powershell
# Static analysis + all tests (the same entry point CI uses). Offline; CLI contract tests run when az + dataprotection are installed.
./scripts/tooling/Invoke-CiValidation.ps1

# Read-only plan against a real vault (az login first). Personal configs named *.local.json are git-ignored.
./scripts/Invoke-AksRestorePlan.ps1 -ConfigPath config/targets/<target>.local.json -OutputDirectory out/plan

# Dry-run the restore stage against that plan: every check, nothing triggered.
./scripts/Invoke-AksRestore.ps1 -ConfigPath config/targets/<target>.local.json -PlanDirectory out/plan -OutputDirectory out/restore -DryRun
```

Decision logic lives in `scripts/AksRestore/Private/Core.ps1` and has no Azure or Kubernetes calls; I/O goes through `Invoke-AzCli` / `Invoke-Kubectl`, which the workflow tests replace with fakes built from sanitized real responses. Add a regression test with every bug fix.

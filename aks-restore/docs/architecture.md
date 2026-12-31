# aks-restore architecture

Scheduled restore of an Azure Kubernetes Service (AKS) backup from an Azure Backup (Data Protection) vault into a target AKS cluster, orchestrated by Azure Pipelines. Setup and operations are in the [README](../README.md).

## Context

```mermaid
flowchart LR
    subgraph ADO["Azure DevOps"]
        CI["aks-restore-ci<br/>PR validation, no cloud credentials"]
        PIPE["aks-restore<br/>scheduled pipeline"]
        ENV["Environment<br/>branch control + exclusive lock"]
        SC["Service connection<br/>workload identity federation, branch control"]
    end
    subgraph AZ["Azure"]
        UAMI["Pipeline managed identity"]
        subgraph AGC["AKS cluster hosting the agents"]
            AGENT["Agent pod, dedicated pool<br/>private DNS and network access"]
        end
        subgraph BV["Backup vault"]
            BI["Backup instance"]
            RP["Recovery points<br/>OperationalStore / VaultStore"]
            JOB["Restore job"]
        end
        SRC["Source AKS cluster<br/>protected"]
        STG["Staging RG + storage account<br/>VaultStore only"]
        subgraph TGT["Target AKS cluster"]
            EXT["Backup extension"]
            NS["Restored namespaces"]
        end
    end
    PIPE -->|"Restore stage"| ENV
    PIPE -->|"Plan, Restore, Verify"| AGENT
    PIPE -->|"OIDC token"| SC
    SC --> UAMI
    UAMI -->|"list, validate, trigger, poll"| BV
    UAMI -->|"read cluster, user kubeconfig, kubectl"| TGT
    AGENT -->|"private API: label, optional cleanup, verify"| TGT
    BI --- SRC
    BV -->|"trusted access"| TGT
    BV -->|"hydrate"| STG
    EXT -->|"restore resources and volumes"| NS
```

- **Azure Backup does the restore.** The pipeline selects the recovery point, builds and validates the restore request, triggers it once and tracks the job. Data moves vault → (staging) → target cluster through trusted access and the backup extension.
- **Private API access is separate.** The agent pods need private DNS, routing and authorization for the kubectl steps; a successful Plan does not test that access. See the [private AKS setup guide](private-aks-setup.md).
- **The pipeline identity is a managed identity** reached through a workload identity federation service connection, separate from any identity the agent pods have; it holds two least-privilege custom roles and nothing subscription-wide.
- **Stateless runs.** Each run derives everything from the target configuration in the repository and from Azure; the only hand-over between stages is the `restore-plan` artifact, protected by SHA-256.

## Pipeline flow

```mermaid
flowchart TD
    START(["Schedule 22:00 UTC<br/>or manual run"]) --> PLAN["Plan - read-only<br/>preflight, select n-1, build request,<br/>validate-for-restore"]
    PLAN -->|"blocked"| BLOCKED["Fail<br/>publish diagnostics artifact"]
    PLAN -->|"ready"| MANUAL{"Manual run?"}
    MANUAL -->|"yes"| APPROVE["Approve<br/>ManualValidation@1,<br/>requester cannot approve"]
    MANUAL -->|"no, scheduled"| RESTORE
    APPROVE -->|"approved"| RESTORE["Restore - environment checks<br/>re-validate, optional cleanup,<br/>trigger once, wait for job"]
    APPROVE -->|"rejected or timed out"| STOP["Stop"]
    RESTORE --> VERIFY["Verify<br/>namespaces Active, workloads ready,<br/>PVCs Bound"]
    VERIFY --> DONE(["Done"])
```

| Stage | Runs on | Changes anything? | Gate |
| --- | --- | --- | --- |
| Plan | Agent (Azure CLI task) | No - reads and `validate-for-restore` only | Configuration schema + cross-field rules |
| Approve | Server (agentless) | No | Manual runs only; approver other than the requester |
| Restore | Deployment job in the target's environment | Yes - restore (and optional namespace cleanup) | Branch control, exclusive lock (`lockBehavior: sequential`), optional approvals |
| Verify | Agent | No | - |

The stage layout lives in [aks-restore.stages.yml](../pipelines/templates/aks-restore.stages.yml) and is consumed through `extends`, so a run cannot drop a gate. Whether the Approve stage exists is decided at compile time from `Build.Reason`.

## Sequence

```mermaid
sequenceDiagram
    autonumber
    participant ADO as Azure Pipelines
    participant Vault as Backup vault
    participant AKS as Target AKS cluster
    Note over ADO: Plan (read-only)
    ADO->>Vault: show vault and backup instance
    ADO->>AKS: show cluster, backup extension (ARM), trusted access
    ADO->>Vault: list recovery points
    ADO->>ADO: select n-1, build restore request (offline CLI)
    ADO->>Vault: validate-for-restore
    Note over ADO: Restore (environment-gated)
    ADO->>ADO: check plan status and SHA-256 of config and request
    ADO->>Vault: list jobs - refuse if a restore is running
    ADO->>Vault: validate-for-restore again
    opt kubernetes.cleanupBeforeRestore
        ADO->>AKS: delete namespaces labelled aks-restore/target=name
    end
    ADO->>Vault: trigger restore (exactly once)
    Vault-->>ADO: jobId
    loop until terminal status or timeout
        ADO->>Vault: job show
        Note over Vault,AKS: restore runs through trusted access and the backup extension
    end
    ADO->>AKS: label restored namespaces (ownership for future cleanup)
    Note over ADO: Verify
    loop until healthy or timeout
        ADO->>AKS: get namespace, deployments, statefulsets, PVCs
    end
```

## Recovery point selection

```mermaid
flowchart TD
    ALL["Recovery points of the backup instance"] --> TIER{"Copy in the configured tier<br/>is COMMITTED and visible?"}
    TIER -->|"no"| SKIP1["Not eligible"]
    TIER -->|"yes"| STATE{"Recovery point Completed?<br/>or allowPartial"}
    STATE -->|"no"| SKIP2["Not eligible"]
    STATE -->|"yes"| SORT["Eligible, newest first<br/>n, n-1, n-2 ..."]
    SORT --> PIN{"Pinned recovery point ID?"}
    PIN -->|"yes"| PINNED["Pinned point must be eligible"]
    PIN -->|"no"| OFFSET["Take position = offset<br/>default 1 = n-1"]
    PINNED --> AGE{"Older than maxAgeHours?"}
    OFFSET --> AGE
    AGE -->|"yes"| STALE["Block - backups look stalled"]
    AGE -->|"no"| SELECTED["Selected recovery point"]
```

Eligibility is evaluated per tier, so "n-1" is relative to the tier being restored: a point that is still being tiered to the vault is not yet a vault-tier "n". All of this is pure code (`Select-AksRecoveryPoint`) tested against recovery point lists captured from a real vault.

## Identities and permissions

```mermaid
flowchart LR
    PI["Pipeline identity<br/>managed identity"] -->|"AKS Restore Operator"| VAULT["Backup vault<br/>or its RG for cross-region restore"]
    PI -->|"AKS Restore Operator"| TARGET["Target AKS cluster"]
    PI -->|"AKS Restore Kubernetes Operator<br/>Azure RBAC clusters only"| TARGET
    VMSI["Vault managed identity"] -->|"Reader"| TARGET
    VMSI -->|"Contributor, Storage Account Contributor,<br/>Storage Blob Data Owner"| STAGING["Staging RG + storage account"]
    CMSI["Target cluster identity"] -->|"Contributor"| STAGING
    XMSI["Backup extension identity"] -->|"Storage Blob Data Contributor"| STAGING
    VAULT -.->|"trusted access: backup-operator"| TARGET
```

The diagram shows a vault-tier restore; operational-tier restores use the snapshot resource group and the backup storage account instead of the staging resources (see the README role table). [AKS Restore Operator](../infra/rbac/aks-restore-operator.role.json) has only control-plane actions (recovery points, validate/trigger restore, jobs, cluster/extension/trusted-access reads, user kubeconfig); [AKS Restore Kubernetes Operator](../infra/rbac/aks-restore-kubernetes-operator.role.json) has only the data actions the kubectl steps use. The built-in *Backup Operator* role was rejected because it also allows backup-instance writes, ad-hoc backups and Resource Guard proxy deletion.

## Code structure

| Layer | Location | Rule |
| --- | --- | --- |
| Pure decision logic | `scripts/AksRestore/Private/Core.ps1` | No Azure, Kubernetes, network or file I/O; fully unit-tested |
| I/O wrappers | `scripts/AksRestore/Private/Io.ps1` | Every native call checks its exit code; retries only for idempotent reads; stderr kept for diagnostics |
| Workflow composition | `scripts/AksRestore/Private/Shared.ps1`, `Public/*.ps1` | Read state → call pure logic → act; tested with fakes of `az`/`kubectl` |
| Entry points | `scripts/*.ps1` | Thin wrappers: parse parameters, call one workflow, map exceptions to exit codes |
| Supply chain | `scripts/tooling/` | SHA-256 pinned downloads, content-digest verified CI modules |

Conventions that matter when changing the code:

- Functions emit list items (callers wrap calls in `@()`); helpers never emit `$null` for "missing", so `@(...)` is never `@($null)`.
- Property access goes through `Get-ObjectPropertyValue` because every script runs under `Set-StrictMode -Version Latest` and Azure omits empty properties (for example `errorDetails`).
- Workflows that change state support `-WhatIf`; scratch I/O (temp files, stderr capture, kubeconfig removal) explicitly opts out of WhatIf so dry runs behave like real runs.

## Design decisions

| Decision | Alternatives | Reason |
| --- | --- | --- |
| Restore **n-1**, configurable per target and per run | Always latest | A full, tiered backup cycle; the latest point may still be in flight. `maxAgeHours` turns stalled backups into a failure instead of a silent old restore |
| Plan / Restore split with a SHA-256-protected artifact | One script stage | Read-only planning can run and fail early without the environment lock; the Restore stage acts exactly on what was validated |
| Build the request with the CLI's offline helpers, then patch a copy | Hand-written REST payloads | Follows the service contract the CLI owns; CI contract tests catch shape changes when the pinned extension is bumped |
| Backup extension read via ARM (`az rest`) | `az k8s-extension` | Avoids the k8s-extension CLI extension's heavy Python dependencies, a common source of import failures |
| Target configuration as schema-validated JSON in the repo | Pipeline variables / variable groups | Reviewable, diffable, testable in CI; ADO variables keep only ADO-specific settings |
| Approve stage for manual runs; scheduled runs unattended | Environment approval for all runs | Nightly automation without a human in the loop, four-eyes control for ad-hoc restores that can pin arbitrary points; environment approvals remain available |
| Ownership-labelled namespace cleanup, opt-in | Always delete / never delete | Without cleanup, `Skip` leaves yesterday's data in place; deleting only what a previous run labelled cannot remove someone else's namespace |
| Fail the Plan only after collecting every issue | Fail on the first error | One run shows all blocking problems and the recovery point that would have been restored |
| Federated service connection instead of the agent pods' workload identity | Pod workload identity | Access is granted per pipeline with its own branch check and an identity per target; with the pod identity, any job on the pool could restore |
| Trigger without retries; poll with retries | Retry everything | Triggering is not idempotent; polling is |

## Failure modes and idempotency

| Situation | Behaviour |
| --- | --- |
| Agent pod evicted or restarted | The stage fails; the Azure Backup job continues. Check the vault before rerunning |
| Network failure during polling | Polling retries transient errors (throttling, 5xx, connection resets) with backoff |
| Restore exceeds `restoreJob.timeoutMinutes` | Stage fails with the job ID; the job keeps running in Azure Backup and is not re-triggered |
| Stage rerun after a failed restore | Plan integrity re-checked, overlapping restores refused, request re-validated, then a new trigger |
| Two runs at the same time | Exclusive lock + `lockBehavior: sequential` serialise them; a running restore job for the instance also blocks a trigger |
| Configuration changed between Plan and Restore | Restore refuses (configuration SHA-256 differs from the plan) |
| Token expiry on long restores | `keepAzSessionActive: true` makes the Azure CLI task sign in again while the script runs. Microsoft labels the option experimental: confirm it with a long restore |
| Bootstrap re-run | Only missing items are created; role-replication delays (`PrincipalNotFound`, `RoleDefinitionDoesNotExist`) are retried |

## Verification performed

| Check | How | Result |
| --- | --- | --- |
| Static analysis | PSScriptAnalyzer over `scripts/` | 0 findings |
| Unit, workflow, configuration, pipeline-structure and tooling tests | `scripts/tooling/Invoke-CiValidation.ps1` (Pester) | 226 passed, 0 failed, 90 % line coverage |
| CLI contract | Pinned `dataprotection` 1.14.1, offline, no Azure login | Request shape accepted by the consistency checks |
| Live Plan dry run | Real vault in Sweden Central protecting a UAE North cluster (read-only) | Selected n-1 from 4 vault-tier points (5 listed); correctly blocked on a stopped target |
| Live request validation | Real `validate-for-restore` with the generated request | Accepted and evaluated by the service; rejected only for the missing staging-account roles |
| Live bootstrap dry run | `-DryRun` against the same environment | Found existing trusted access and roles; planned exactly the missing roles, changed nothing |

Not verified here: an actual restore, a live sign-in through the service connection, and the Azure DevOps pipelines running in an organization (YAML is structure-tested offline; pipelines must be created as described in the README).

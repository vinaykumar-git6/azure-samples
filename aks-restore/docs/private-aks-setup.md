# Private AKS restore: complete setup guide

This guide takes you from an existing Azure Backup for AKS backup to a working Azure DevOps pipeline that restores it into a **private** AKS cluster. Each step explains what it does, why it is needed, the commands to run and how to check the result.

**What you end up with**

- Every night the pipeline picks the second-newest backup (*n-1*), restores the namespaces you listed into the target cluster, and checks that the workloads are healthy.
- The pipeline runs on **your own agents, running as pods on AKS**, because Microsoft-hosted agents cannot reach a private cluster.
- It signs in to Azure through a **service connection with workload identity federation**, so no password or key is stored anywhere.

**What this project does not do:** create clusters, configure backups, or deploy applications from source code.

> **Warning:** a restore changes the target cluster. Start with a non-production target, agree a maintenance window with its owner, and do not enable unattended runs until step 18 is accepted.

## Contents

| Phase | Steps |
| --- | --- |
| Understand | [How it works](#how-it-works) · [Before you start](#before-you-start) |
| A. Azure backup resources | [1. Set your values](#1-set-your-values) · [2. Check the backup](#2-check-the-backup) · [3. Install the backup extension](#3-install-the-backup-extension-on-the-target) · [4. Create the staging resources](#4-create-the-staging-resources) |
| B. Agents and network | [5. Private network access](#5-set-up-private-network-access) · [6. Agent pool and pods](#6-set-up-the-agent-pool-and-pods) |
| C. Identity | [7. Managed identity and service connection](#7-create-the-managed-identity-and-service-connection) |
| D. Repository configuration | [8. Describe the restore](#8-describe-what-to-restore) · [9. Azure DevOps settings](#9-set-the-azure-devops-values) · [10. Validate and merge](#10-validate-and-merge) |
| E. Permissions | [11. Run the bootstrap](#11-run-the-bootstrap) · [12. Kubernetes access](#12-authorize-the-pipeline-inside-kubernetes) |
| F. Safety gates and pipelines | [13. Environment and approvals](#13-create-the-approvers-and-environment) · [14. Protect the connection and pool](#14-protect-the-service-connection-and-pool) · [15. Create the pipelines](#15-create-the-pipelines) |
| G. Test and go live | [16. Plan only](#16-run-a-plan-only-test) · [17. Private access check](#17-check-private-cluster-access) · [18. First restore](#18-run-the-first-restore) · [19. Go live](#19-enable-unattended-restores) |
| Reference | [Operating it](#operating-it) · [Troubleshooting](#troubleshooting) · [Undo the setup](#undo-the-setup) · [Checklist](#final-checklist) |

## How it works

```mermaid
flowchart LR
    subgraph ADO["Azure DevOps"]
        PIPE["aks-restore pipeline"]
        SC["Service connection"]
    end
    subgraph AGC["AKS cluster hosting the agents"]
        AGENT["Agent pod"]
    end
    UAMI["Managed identity<br/>scoped roles"]
    VAULT["Backup vault<br/>recovery points"]
    STG["Staging storage<br/>and resource group"]
    subgraph TGT["Private target cluster"]
        API["Private API server"]
        EXT["Backup extension"]
        NS["Restored namespaces"]
    end
    PIPE -->|"runs on"| AGENT
    PIPE -->|"signs in through"| SC
    SC --> UAMI
    UAMI -->|"choose backup, start restore, track job"| VAULT
    VAULT -->|"trusted access"| EXT
    VAULT -->|"copies backup data"| STG
    STG -->|"private endpoint"| EXT
    EXT -->|"recreates"| NS
    AGENT -->|"kubectl: label and verify"| API
```

**Two separate paths reach the target cluster.** This explains most of the setup:

1. **Azure Backup does the restore** through *trusted access* and the backup extension inside the cluster. The agent is not involved in moving data.
2. **The agent only talks to the private Kubernetes API** to label namespaces, optionally clean them up, and check health. This is why it needs private network access.

The pipeline has four stages:

| Stage | What it does | Changes anything? |
| --- | --- | --- |
| **Plan** | Checks the vault, backup, extension, trusted access and cluster state; selects the recovery point; builds the restore request; asks Azure Backup to validate it | No |
| **Approve** | Manual runs only: waits for someone other than the requester to approve | No |
| **Restore** | Confirms nothing changed since Plan, optionally deletes the previous restore's namespaces, starts the restore **once**, waits for the job, labels the namespaces | **Yes** |
| **Verify** | Waits until namespaces are Active, Deployments and StatefulSets are ready, and volumes are Bound | No |

**The identities involved.** Mixing these up is the most common setup mistake:

| Identity | Used for | Gets its permissions in |
| --- | --- | --- |
| **You** (administrator) | Running this guide | Already has them |
| **Pipeline identity** (managed identity behind the service connection) | Everything the pipeline does in Azure and Kubernetes | Steps 11 and 12 |
| **Backup vault identity** | Reading the target cluster, writing to staging | Step 11 |
| **Target cluster identity** | Creating volumes from restored disks | Step 11 |
| **Backup extension identity** | Reading backup data from storage | Steps 3 and 11 |
| **Agent pod identity**, if it has one | Not used by this pipeline | Give it **no** restore roles |

## Before you start

**You need to have already**

- A Backup vault with a working AKS backup of the source cluster, including at least two completed recovery points.
- A **separate** private target cluster, running, on a [supported Kubernetes version](https://learn.microsoft.com/azure/aks/supported-kubernetes-versions), using a managed identity and CSI storage drivers, with a Linux node pool and enough spare capacity for the restored workloads.
- This repository in Azure Repos or GitHub, with **this project's folder as the repository root**. The pipeline paths depend on it.

**People and permissions**

| Task | Permission needed |
| --- | --- |
| Azure setup (steps 2-5, 7, 11) | Owner, or Contributor plus User Access Administrator, on the vault, target cluster and staging scopes. Creating the custom roles needs role-definition rights in each subscription involved. |
| Kubernetes access (step 12) | Cluster administrator on the target; ability to manage an Entra group, for Kubernetes RBAC clusters |
| Azure DevOps setup (steps 6, 7, 13-15) | Project administrator and agent pool administrator |
| Approving manual restores | At least **two people**: a requester cannot approve their own run |

**Tools on your workstation:** PowerShell 7.4+, Azure CLI 2.75+, Git and kubectl. Run all commands in **PowerShell 7**, from the repository root, unless a step says otherwise. Install the CLI extensions once:

```powershell
az extension add --name dataprotection --version 1.14.1
az extension add --name k8s-extension
az extension add --name azure-devops
```

`dataprotection` manages Azure Backup; the version matches the one the pipeline is pinned to. `k8s-extension` manages the backup extension. `azure-devops` creates the pipelines.

**Choose the backup tier** to restore from. This decides whether you need step 4:

| Tier (`sourceDataStore`) | What it is | Choose it when | Needs staging? |
| --- | --- | --- | --- |
| `VaultStore` | A copy kept in the vault, outside your subscription | You want protection against losing the subscription, or a restore into the paired region | **Yes** |
| `OperationalStore` | Disk snapshots in your own subscription, same region | You want fast restores in the same region | No |

Only Azure Disk volumes up to 1 TB reach the vault tier. Azure Files volumes exist only in the operational tier. Check the [support matrix](https://learn.microsoft.com/azure/backup/azure-kubernetes-service-cluster-backup-support-matrix) for your volume types.

---

# Phase A: Azure backup resources

## 1. Set your values

**What this does:** signs you in and stores your resource names in variables, so you can paste later commands unchanged.

**Why:** most setup errors are a wrong name or subscription in one of many commands.

```powershell
az login

# Backup vault
$VaultSub   = '<vault-subscription-id>'
$VaultRg    = '<vault-resource-group>'
$Vault      = '<vault-name>'

# Private target cluster
$TargetSub  = '<target-subscription-id>'
$TargetRg   = '<target-resource-group>'
$TargetAks  = '<target-cluster-name>'

# Restore settings: the name used for the config files and Azure resources
$Target     = 'dr-uaenorth'
$IdentityRg = '<resource-group-for-the-pipeline-identity>'

$TargetId     = az aks show -g $TargetRg -n $TargetAks --subscription $TargetSub --query id -o tsv
$TargetRegion = az aks show -g $TargetRg -n $TargetAks --subscription $TargetSub --query location -o tsv
$TargetId; $TargetRegion
```

**Check:** the last line prints the cluster's full resource ID and region. Set the variables again if you open a new terminal.

## 2. Check the backup

**What this does:** finds the backup's internal name and confirms there are recovery points to restore.

**Why:** the pipeline needs the backup instance's **resource name**, which contains a GUID. The friendly name shown in the portal does not work. The default *n-1* selection also needs at least two usable recovery points.

1. List the backup instances and note the `Name` of yours:

   ```powershell
   az dataprotection backup-instance list -g $VaultRg --vault-name $Vault --subscription $VaultSub `
     --query "[].{name:name, friendly:properties.friendlyName, state:properties.currentProtectionState}" -o table
   $BackupInstance = '<name-from-the-list>'
   ```

2. List its recovery points:

   ```powershell
   az dataprotection recovery-point list -g $VaultRg --vault-name $Vault --subscription $VaultSub `
     --backup-instance-name $BackupInstance `
     --query "[].{time:properties.recoveryPointTime, state:properties.recoveryPointState, tiers:join(',', properties.recoveryPointDataStoresDetails[].type)}" -o table
   ```

**Check:**

- The backup instance state is `ProtectionConfigured`, meaning new backups are being taken.
- At least two recovery points are `Completed` and list your chosen tier. A backup can take several hours to reach the vault tier, and only one per day does.

**Region rule:** the target normally has to be in the source cluster's region. To restore into the paired region, the vault must be geo-redundant with Cross Region Restore enabled, the tier must be `VaultStore`, and you set `useSecondaryRegion` to `true` in step 8.

## 3. Install the backup extension on the target

**What this does:** installs Microsoft's backup agent inside the target cluster and gives it a storage location.

**Why:** this extension recreates the Kubernetes objects and volumes during the restore. Without it the Plan stage stops with `BackupExtensionMissing`.

1. Check whether it is already installed:

   ```powershell
   $ExtUrl = "$TargetId/providers/Microsoft.KubernetesConfiguration/extensions/azure-aks-backup?api-version=2024-11-01"
   az rest --method get --url $ExtUrl `
     --query "properties.{state:provisioningState, type:extensionType, identity:aksAssignedIdentity.principalId}"
   ```

   If `state` is `Succeeded`, go to step 4. If the extension is not found, continue.

2. Choose or create a storage account and an empty blob container for it. The account must be a **standard general-purpose v2** account **in the target cluster's region**, **without hierarchical namespace**. Then set:

   ```powershell
   $ExtStorageRg = '<storage-resource-group>'
   $ExtStorage   = '<storage-account-name>'
   $ExtContainer = '<blob-container-name>'
   ```

3. Install the extension. This is a change to the cluster, so agree it with the platform team. Do not install it next to Velero, because the two conflict.

   ```powershell
   az k8s-extension create --name azure-aks-backup --extension-type microsoft.dataprotection.kubernetes `
     --scope cluster --cluster-type managedClusters --cluster-name $TargetAks -g $TargetRg --subscription $TargetSub `
     --release-train stable --configuration-settings blobContainer=$ExtContainer storageAccount=$ExtStorage `
       storageAccountResourceGroup=$ExtStorageRg storageAccountSubscriptionId=$TargetSub
   ```

   If the `k8s-extension` commands fail on your workstation with a Python error such as `No module named 'rpds.rpds'`, install the extension from the Azure portal instead: open the target cluster, select **Backup**, then **Install extension**.

4. Allow the extension to use that storage account:

   ```powershell
   $ExtIdentity = az rest --method get --url $ExtUrl --query properties.aksAssignedIdentity.principalId -o tsv
   $ExtStorageId = az storage account show -n $ExtStorage -g $ExtStorageRg --subscription $TargetSub --query id -o tsv
   az role assignment create --assignee-object-id $ExtIdentity --assignee-principal-type ServicePrincipal `
     --role 'Storage Blob Data Contributor' --scope $ExtStorageId
   ```

5. If the cluster's network blocks public storage access, give it a private path to this account too, as described in step 4.

**Check:** repeat the first command until `state` is `Succeeded`, then confirm the pods in the `dataprotection-microsoft` namespace are running.

## 4. Create the staging resources

> **Skip this step for `OperationalStore`.**

**What this does:** creates a temporary landing area in your subscription.

**Why:** vault-tier backups live outside your subscription. Azure Backup first copies the disks into a staging resource group and the Kubernetes objects into a staging storage account, and the extension restores from there. Azure calls this *hydration*.

Use resources **dedicated to this pipeline**: Azure Backup does not clean them up, and dedicated resources are safe to purge.

1. Create them in the target's region:

   ```powershell
   $StagingRg      = "rg-aks-restore-staging-$Target"
   $StagingStorage = '<globally-unique-name>'   # 3-24 lowercase letters and digits

   az group create -n $StagingRg -l $TargetRegion --subscription $TargetSub
   az storage account create -n $StagingStorage -g $StagingRg --subscription $TargetSub -l $TargetRegion `
     --kind StorageV2 --sku Standard_LRS --min-tls-version TLS1_2 --allow-blob-public-access false

   $StagingRgId      = az group show -n $StagingRg --subscription $TargetSub --query id -o tsv
   $StagingStorageId = az storage account show -n $StagingStorage -g $StagingRg --subscription $TargetSub --query id -o tsv
   $StagingRgId; $StagingStorageId
   ```

2. **Create a private endpoint** from the target cluster's network to the staging account. Microsoft requires this when the target cluster is in a private virtual network; without it the extension cannot read the copied data.

   ```powershell
   $VnetRg   = '<target-vnet-resource-group>'
   $Vnet     = '<target-vnet-name>'
   $PeSubnet = '<subnet-for-private-endpoints>'

   az network private-endpoint create -n "pe-$StagingStorage-blob" -g $StagingRg --subscription $TargetSub -l $TargetRegion `
     --subnet (az network vnet subnet show -g $VnetRg --vnet-name $Vnet -n $PeSubnet --subscription $TargetSub --query id -o tsv) `
     --private-connection-resource-id $StagingStorageId --group-id blob --connection-name staging-blob
   ```

3. Make the private address resolvable. If your organization manages `privatelink.blob.core.windows.net` centrally, ask that team to register the endpoint. Do not create a second zone with the same name for the same network. Otherwise:

   ```powershell
   az network private-dns zone create -g $StagingRg -n privatelink.blob.core.windows.net --subscription $TargetSub
   az network private-dns link vnet create -g $StagingRg -z privatelink.blob.core.windows.net -n link-target --subscription $TargetSub `
     -v (az network vnet show -g $VnetRg -n $Vnet --subscription $TargetSub --query id -o tsv) -e false
   az network private-endpoint dns-zone-group create -g $StagingRg --subscription $TargetSub `
     --endpoint-name "pe-$StagingStorage-blob" -n default --private-dns-zone privatelink.blob.core.windows.net --zone-name blob
   ```

4. If you restrict the storage account's firewall, keep **Allow trusted Azure services** on and add the Backup vault as an allowed resource instance (`Microsoft.DataProtection/BackupVaults`). The vault writes to this account from outside your network.

**Check:** from any pod in the target cluster, `nslookup <staging-account>.blob.core.windows.net` returns a **private** IP address.

---

# Phase B: agents and network

## 5. Set up private network access

**What this does:** lets the agent pods find and reach the target cluster's private API server.

**Why:** a private cluster's API address exists only in private DNS and is reachable only from connected networks. Two things must work: **name resolution** and **network routing**. Azure Backup itself does not need this path; it uses trusted access.

1. Read the target's private API details:

   ```powershell
   az aks show -g $TargetRg -n $TargetAks --subscription $TargetSub `
     --query "{private:apiServerAccessProfile.enablePrivateCluster, fqdn:privateFqdn, zone:apiServerAccessProfile.privateDnsZone, nodeRg:nodeResourceGroup}"
   ```

   `fqdn` is the address the agents must reach. If `zone` is `system` or empty, the private DNS zone is in the `nodeRg` resource group.

2. **Decide where the agents run:**

   | Agents run on | What to set up |
   | --- | --- |
   | A cluster in a different network from the target *(recommended: a shared tooling cluster)* | Network peering or hub routing, plus the DNS link below |
   | A cluster in the same network as the target | Usually nothing more |
   | The target cluster itself | Nothing more, but keep the agent namespace out of the restore and cleanup scope |
   | The **source** cluster | **Avoid:** if it is down you cannot run the restore |

3. For a different network, link the target's private DNS zone to the agents' network. This lets the agents resolve the private name. If you use custom DNS servers, add a forwarding rule there instead.

   ```powershell
   az network private-dns link vnet create -g '<zone-resource-group>' -z '<zone-name>' --subscription $TargetSub `
     -n link-aks-restore-agents -v '<agent-vnet-resource-id>' -e false
   ```

   `-e false` turns off automatic VM registration, which is not wanted here.

4. Make sure the networks are peered or routed to each other, and that NSGs, firewalls and Kubernetes network policies allow **TCP 443** from the agent pods to the API address. Do not make the API server public just for the pipeline.

5. Allow **outbound HTTPS** from the agent pods to:

   | Destination | Used for |
   | --- | --- |
   | `dev.azure.com` and the other [Azure DevOps addresses](https://learn.microsoft.com/azure/devops/organizations/security/allow-list-ip-url) | Receiving jobs, uploading results |
   | `login.microsoftonline.com`, `management.azure.com` | Azure sign-in and management |
   | `azcliprod.blob.core.windows.net` | Pinned Azure CLI extension |
   | `dl.k8s.io` | Pinned kubectl |
   | `github.com`, `release-assets.githubusercontent.com` | Pinned kubelogin |

   The exact downloads are listed in [pins.psd1](../scripts/tooling/pins.psd1). Each one is checked against a SHA-256 hash, and the job stops if it does not match.

**Check:** you test this from an agent pod at the end of step 6.

## 6. Set up the agent pool and pods

**What this does:** creates a group of agents in Azure DevOps (a *pool*) and runs at least one agent in it.

**Why:** Plan, Restore and Verify run on this pool. Keep it **dedicated to this pipeline**: its jobs can reach your private cluster, and Azure credentials are present on the agent while a job runs.

1. In Azure DevOps, open **Project settings > Agent pools > Add pool**, choose **Self-hosted**, and name it, for example `aks-restore-agents`. Leave **Grant access permission to all pipelines** cleared.

2. Make sure the agent image has:

   | Requirement | Why |
   | --- | --- |
   | Linux, **x64** | The pinned kubectl and kubelogin are built for it |
   | PowerShell 7.4+ (`pwsh`) | All pipeline scripts use it |
   | Azure CLI 2.75+ | Minimum for the pinned backup extension |
   | Git | Checks out the repository |
   | A non-root user with a writable, executable work directory | The agent stores and runs tools there |

3. **If your agents already run on AKS**, confirm those requirements and go to item 5. **If not**, build an image from Microsoft's [container agent instructions](https://learn.microsoft.com/azure/devops/pipelines/agents/docker#linux) (Dockerfile and `start.sh`), add [PowerShell](https://learn.microsoft.com/powershell/scripting/install/install-ubuntu), and push it to your container registry. You do not need the Docker socket mount shown in Microsoft's Kubernetes example, and leaving it out is safer.

4. Deploy the agent on the cluster that hosts your agents. First store the registration token. It is typed in hidden and sent to the cluster without being written to a file or command line. It needs only the **Agent Pools (Read & manage)** scope.

   ```powershell
   kubectl create namespace aks-restore-agents
   $token = Read-Host 'Azure DevOps agent registration token' -MaskInput
   @{ apiVersion = 'v1'; kind = 'Secret'; metadata = @{ name = 'azdevops'; namespace = 'aks-restore-agents' }; stringData = @{ AZP_TOKEN = $token } } |
     ConvertTo-Json | kubectl create -f -
   Remove-Variable token
   ```

   Then apply this manifest with your own values:

   ```yaml
   apiVersion: apps/v1
   kind: Deployment
   metadata:
     name: aks-restore-agent
     namespace: aks-restore-agents
   spec:
     replicas: 1                                  # one run uses one agent at a time
     selector:
       matchLabels: { app: aks-restore-agent }
     template:
       metadata:
         labels: { app: aks-restore-agent }
         annotations:
           cluster-autoscaler.kubernetes.io/safe-to-evict: "false"   # do not remove a busy agent
       spec:
         automountServiceAccountToken: false      # the agent does not need its own cluster's API
         nodeSelector: { kubernetes.io/os: linux, kubernetes.io/arch: amd64 }
         securityContext:
           runAsUser: 1001                        # the agent user's ID in your image: id -u agent
           runAsNonRoot: true
           fsGroup: 1001
         containers:
           - name: agent
             image: <registry>.azurecr.io/azp-agent:<tag>
             env:
               - { name: AZP_URL, value: "https://dev.azure.com/<organization>" }
               - { name: AZP_POOL, value: aks-restore-agents }
               - { name: AZP_TOKEN_FILE, value: /secrets/AZP_TOKEN }
             securityContext:
               allowPrivilegeEscalation: false
             resources:
               requests: { cpu: 500m, memory: 1Gi }
               limits: { memory: 2Gi }
             volumeMounts:
               - { name: token, mountPath: /secrets, readOnly: true }
         volumes:
           - name: token
             secret: { secretName: azdevops }
   ```

   **Why the eviction setting matters:** a restore can take hours. If the pod is removed, Azure Backup keeps restoring but the pipeline loses track of it. Avoid autoscaling that removes busy agents, and avoid node upgrades during the restore window.

5. Open a shell in an agent pod and test it:

   ```powershell
   kubectl exec -it deploy/aks-restore-agent -n aks-restore-agents -- bash
   ```

   ```bash
   getent ahostsv4 <private-api-fqdn>                                       # must print a private IP
   timeout 5 bash -c '</dev/tcp/<private-api-fqdn>/443' && echo reachable   # must print "reachable"
   pwsh -NoProfile -Command '$PSVersionTable.PSVersion.ToString()'          # 7.4 or later
   az version                                                               # 2.75 or later
   git --version
   ```

**Check:** the agent shows as **Online** under **Agent pools > your pool > Agents**, and all five commands succeed. If the pool has several agents, each one must pass, because any of them can receive a job.

---

# Phase C: identity

## 7. Create the managed identity and service connection

**What this does:** creates an identity for the pipeline and lets Azure DevOps use it without a password.

**Why:** with *workload identity federation*, Azure DevOps issues a short-lived token for each job and Azure exchanges it for access, because you told Azure to trust that specific service connection. Nothing needs to be stored, rotated or leaked. The service connection also limits **which pipeline** can use the identity.

1. Create a managed identity **only for this pipeline and target**. Do not reuse the agent pods' identity: any job on the pool could then use its restore permissions without going through the service connection.

   ```powershell
   az identity create -g $IdentityRg -n "id-aks-restore-$Target" --subscription $TargetSub
   $ClientId    = az identity show -g $IdentityRg -n "id-aks-restore-$Target" --subscription $TargetSub --query clientId -o tsv
   $PrincipalId = az identity show -g $IdentityRg -n "id-aks-restore-$Target" --subscription $TargetSub --query principalId -o tsv
   $TenantId    = az identity show -g $IdentityRg -n "id-aks-restore-$Target" --subscription $TargetSub --query tenantId -o tsv
   "Client ID: $ClientId`nPrincipal ID: $PrincipalId`nTenant ID: $TenantId"
   ```

   These are identifiers, not secrets. The **client ID** goes into the service connection. The **principal ID** is what receives permissions in step 11.

2. In Azure DevOps, open **Project settings > Service connections > New service connection > Azure Resource Manager** and enter:

   | Field | Value |
   | --- | --- |
   | Identity type | **App registration or Managed identity (manual)** |
   | Credential | **Workload identity federation** |
   | Service connection name | `sc-aks-restore-<target>`, for example `sc-aks-restore-dr-uaenorth` |
   | Directory (tenant) ID | The tenant ID above |
   | Grant access permission to all pipelines | **Cleared** |

   Continue until it shows an **Issuer** and a **Subject identifier**. Copy both and select **Keep as draft**.

3. Tell Azure to trust that connection:

   ```powershell
   az identity federated-credential create -g $IdentityRg --identity-name "id-aks-restore-$Target" --subscription $TargetSub `
     --name "ado-aks-restore-$Target" --issuer '<issuer>' --subject '<subject-identifier>' --audiences api://AzureADTokenExchange
   ```

   The issuer says *who* creates the token and the subject says *which service connection* it is for. Both must match exactly.

**Leave the connection as a draft for now.** You finish it in step 11, after the identity has permissions; verification can fail before that.

**Check:** `az identity federated-credential list -g $IdentityRg --identity-name "id-aks-restore-$Target" --subscription $TargetSub -o table` shows one credential.

Reference: [Microsoft's walkthrough](https://learn.microsoft.com/azure/devops/pipelines/release/configure-workload-identity).

---

# Phase D: repository configuration

The repository ships with one example target, `dr-uaenorth`. If you need only one target, edit it in place. For another name, the same name must be used in three places, and validation fails if they differ:

- `config/targets/<target>.json`
- `pipelines/variables/<target>.yml`
- the `target` parameter's `values` and `default` in [aks-restore.yml](../pipelines/aks-restore.yml)

## 8. Describe what to restore

**What this does:** tells the pipeline which backup to use, where to restore it, and what to include.

**Why:** keeping this in the repository means every change is reviewed and recorded.

Edit [config/targets/dr-uaenorth.json](../config/targets/dr-uaenorth.json) and replace **every** placeholder.

**Where to restore from and to**

| Field | Set it to |
| --- | --- |
| `name` | The file name without `.json` |
| `backupVault.subscriptionId`, `resourceGroup`, `name` | `$VaultSub`, `$VaultRg`, `$Vault` |
| `backupInstanceName` | `$BackupInstance` from step 2 |
| `targetClusterResourceId` | `$TargetId` from step 1 |
| `sourceDataStore` | `VaultStore` or `OperationalStore` |
| `staging.resourceGroupId`, `staging.storageAccountId` | `$StagingRgId`, `$StagingStorageId` from step 4. **Delete the whole `staging` block for `OperationalStore`.** |
| `useSecondaryRegion` | `true` only for a restore into the paired region |

**Which backup**

| Field | Example | Meaning |
| --- | --- | --- |
| `recoveryPoint.offset` | `1` | `0` is the newest, `1` the one before it. The default `1` avoids a backup that is still being completed. |
| `recoveryPoint.maxAgeHours` | `72` | Stops the run if the chosen backup is older, so stalled backups are noticed instead of silently restoring old data |

**What to restore, and how**

| Field | Example | Meaning |
| --- | --- | --- |
| `restore.includedNamespaces` | `["orders", "payments"]` | The namespaces to restore. Required: nothing is restored implicitly. |
| `restore.namespaceMappings` | `{ "orders": "orders-dr" }` | Restores a namespace under a different name |
| `restore.includeClusterScopeResources` | `true` | Also restores cluster-wide objects, such as cluster roles and storage classes. **Consider `false`** on a cluster shared with other teams. |
| `restore.conflictPolicy` | `Skip` | `Skip` leaves existing objects alone. `Patch` updates the fields that can be changed. |
| `kubernetes.cleanupBeforeRestore` | `false` | `true` **deletes** the target namespaces first, but only those a previous run of this target restored and labelled |

**Important for nightly restores:** with `Skip` and no cleanup, the second night changes nothing, because everything already exists. For fresh data every night, set `cleanupBeforeRestore` to `true` **after** your first successful restore. Namespaces and their volumes are then deleted before each restore, so use it only where that data is disposable.

All other fields are described in the [README configuration reference](../README.md#configuration-reference).

## 9. Set the Azure DevOps values

**What this does:** tells the pipeline which agents, service connection, environment and approvers to use.

**Why:** these belong to Azure DevOps rather than to the restore, so they are in a separate file.

Edit [pipelines/variables/dr-uaenorth.yml](../pipelines/variables/dr-uaenorth.yml):

```yaml
variables:
  - name: serviceConnection
    value: sc-aks-restore-dr-uaenorth                # step 7
  - name: environmentName
    value: aks-restore-dr-uaenorth                   # created in step 13
  - name: manualRunApprovers
    value: '[<YourProject>]\AKS Restore Approvers'   # created in step 13
  - name: manualRunNotifyUsers
    value: '[<YourProject>]\AKS Restore Approvers'
  - name: agentPoolName
    value: aks-restore-agents                        # step 6
```

Names must match Azure DevOps exactly. None of these values is a secret.

**Optional:** change the schedule in [aks-restore.yml](../pipelines/aks-restore.yml). `0 22 * * *` means 22:00 **UTC** every day, which is 02:00 in the UAE. Azure DevOps schedules always use UTC. Leave enough time for the nightly backup to finish first.

## 10. Validate and merge

**What this does:** checks your configuration and runs the project's tests on your workstation.

**Why:** it catches mistakes such as a misspelled field or mismatched names before anything touches Azure.

```powershell
# Once: test tools
Install-Module Pester -MinimumVersion 5.5.0 -Scope CurrentUser
Install-Module PSScriptAnalyzer -Scope CurrentUser
Install-Module powershell-yaml -RequiredVersion 0.4.12 -Scope CurrentUser

./scripts/tooling/Invoke-CiValidation.ps1
```

**Check:** the last line says `Validation passed.`

Commit the changes on a branch, open a pull request, have it reviewed and merge it to `main`. The pipeline only restores from `main`.

---

# Phase E: permissions

## 11. Run the bootstrap

**What this does:** grants every permission the restore needs, in one repeatable script.

**Why:** a restore involves four identities, and a missing role is the most common cause of failure. The script reads your configuration file and creates only what is missing, so you can safely run it again.

| What it creates | Why it is needed |
| --- | --- |
| **Trusted access** from the vault to the target cluster | Lets Azure Backup reach the private cluster without a public API |
| Vault identity: **Reader** on the target cluster | Reads the cluster during the restore |
| Vault identity: **Contributor** on the staging group; **Storage Account Contributor** and **Storage Blob Data Owner** on the staging account *(VaultStore)* | Copies backup data into staging |
| Vault identity: **Reader** on the snapshot group *(OperationalStore)* | Reads the disk snapshots |
| Cluster identity: **Contributor** on the staging or snapshot group | Creates volumes from the restored disks |
| Extension identity: **Storage Blob Data Contributor** on the staging or backup storage account | Reads the saved Kubernetes objects |
| Pipeline identity: **AKS Restore Operator** *(custom)* on the vault and the target cluster | Lists backups, starts and tracks restores, gets cluster access. It cannot delete backups or change the vault. |
| Pipeline identity: **AKS Restore Kubernetes Operator** *(custom)* on the target cluster *(Azure RBAC clusters only)* | Reads workloads; labels and deletes namespaces |

1. **Dry run.** This changes nothing:

   ```powershell
   ./scripts/Initialize-AksRestorePrerequisites.ps1 -ConfigPath "config/targets/$Target.json" -PipelinePrincipalId $PrincipalId -DryRun
   ```

   Review the list: `Exists` is already in place, `WouldCreate` and `WouldUpdate` are what the real run will do.

2. **Apply** once the owners agree:

   ```powershell
   ./scripts/Initialize-AksRestorePrerequisites.ps1 -ConfigPath "config/targets/$Target.json" -PipelinePrincipalId $PrincipalId
   ```

   For `OperationalStore` when the source cluster no longer exists, also pass `-BackupStorageAccountId`.

3. Wait a few minutes for Azure to apply the roles, then run the dry run again.

4. **Finish the service connection.** Open the draft from step 7, enter a subscription the pipeline works with (the target cluster's) and the **client ID**, and select **Verify and save**. If it fails right after bootstrap, wait and retry. If it keeps failing only because the identity has no subscription-wide role, use **Save without verification** rather than granting a broader role: step 16 proves the connection works.

5. **Test the plan from your workstation.** This is read-only and uses your own sign-in, so it separates configuration problems from pipeline problems:

   ```powershell
   ./scripts/Invoke-AksRestorePlan.ps1 -ConfigPath "config/targets/$Target.json" -OutputDirectory out/plan
   ```

**Check:** the second dry run shows only `Exists`, and the plan ends with `Plan ready`. A `PrivateCluster` warning is expected.

## 12. Authorize the pipeline inside Kubernetes

**What this does:** allows the pipeline identity to read workloads and to label or delete namespaces in the target cluster.

**Why:** Azure permissions and Kubernetes permissions are separate. Without this, the restore itself succeeds, but labelling and verification fail.

Find out how your cluster decides access:

```powershell
az aks show -g $TargetRg -n $TargetAks --subscription $TargetSub --query "{entra:aadProfile.managed, azureRbac:aadProfile.enableAzureRbac}"
```

| Result | What to do |
| --- | --- |
| `azureRbac: true` | Nothing. The bootstrap assigned the role. |
| `entra: true`, `azureRbac` false or empty | Follow the steps below |
| Both empty | The cluster does not use Entra ID, so the downloaded cluster credentials work without a role. Those credentials are powerful; consider [enabling Entra ID](https://learn.microsoft.com/azure/aks/enable-authentication-microsoft-entra-id). |

For Entra ID with Kubernetes RBAC:

1. Create a group and add the pipeline identity to it:

   ```powershell
   $GroupId = az ad group create --display-name 'AKS Restore Pipeline' --mail-nickname aks-restore-pipeline --query id -o tsv
   az ad group member add --group $GroupId --member-id $PrincipalId
   ```

2. Put the group's ID into a copy of the [permission manifest](../infra/k8s/aks-restore-pipeline-rbac.yaml), and review it. If you will never use cleanup, remove `delete` from the namespaces rule.

   ```powershell
   New-Item -ItemType Directory out -Force | Out-Null
   (Get-Content infra/k8s/aks-restore-pipeline-rbac.yaml -Raw).Replace('<entra-group-object-id>', $GroupId) | Set-Content out/aks-restore-rbac.yaml
   ```

3. Apply it. `az aks command invoke` runs the command inside the cluster, so it works even if your workstation cannot reach the private API:

   ```powershell
   az aks command invoke -g $TargetRg -n $TargetAks --subscription $TargetSub `
     --command 'kubectl apply -f aks-restore-rbac.yaml' --file out/aks-restore-rbac.yaml
   ```

**Check:** step 17 tests these permissions as the pipeline identity. Testing as yourself proves nothing about the pipeline.

---

# Phase F: safety gates and pipelines

> **Do steps 13 and 14 before step 15.** The nightly schedule becomes active as soon as the pipeline exists.

## 13. Create the approvers and environment

**What this does:** creates the group that approves manual restores, and an *environment* that guards the Restore stage.

**Why:** an environment's checks are managed in Azure DevOps, not in the YAML file, so changing the code cannot bypass them.

1. **Project settings > Permissions > New group**: create `AKS Restore Approvers` with at least two members.
2. **Pipelines > Environments > New environment**: use the exact `environmentName` from step 9 and choose **None** for the resource.
3. Open the environment's **Approvals and checks** and add:

   | Check | Setting | What it prevents |
   | --- | --- | --- |
   | **Branch control** | Allowed branches: `refs/heads/main` | Restoring with unreviewed code |
   | **Exclusive lock** | - | Two restores into the same target at once |
   | **Approvals** | `AKS Restore Approvers` | **Scheduled restores running before you are ready.** Remove it in step 19. |

While the Approvals check is in place, manual runs need two approvals: one in the Approve stage and one for the environment.

## 14. Protect the service connection and pool

**What this does:** limits who can use the pipeline's identity and agents.

**Why:** the environment protects only the Restore stage. The Plan and Verify stages also use the identity, so without this check someone could run changed code from another branch with restore permissions.

1. **Service connection:** open it, select **Approvals and checks**, and add **Branch control** for `refs/heads/main`.
2. **Agent pool:** under **Project settings > Agent pools > your pool > Security**, confirm that pipeline access is restricted.
3. **People:** limit who can administer the service connection, pool, environment and pipelines, and who can open a shell in the agent pods.

Keep the validation pipeline on Microsoft-hosted agents. It runs code from pull requests that nobody has reviewed yet, so it must not run on agents that can reach your private cluster.

## 15. Create the pipelines

**What this does:** registers two pipelines from the YAML files.

| Pipeline | File | Purpose |
| --- | --- | --- |
| `aks-restore-ci` | `pipelines/aks-restore-ci.yml` | Tests every change. Has no Azure access. |
| `aks-restore` | `pipelines/aks-restore.yml` | Plans, restores and verifies |

```powershell
az devops configure --defaults organization=https://dev.azure.com/<organization> project='<project>'

az pipelines create --name aks-restore-ci --yml-path pipelines/aks-restore-ci.yml `
  --repository '<repository>' --repository-type tfsgit --branch main --skip-first-run true
az pipelines create --name aks-restore --yml-path pipelines/aks-restore.yml `
  --repository '<repository>' --repository-type tfsgit --branch main --skip-first-run true
```

`--skip-first-run` stops the pipeline running immediately. It does **not** turn off the nightly schedule. For GitHub, use `--repository-type github` and a GitHub service connection.

Then make validation mandatory: **Repos > Branches > main > Branch policies > Build validation**, and add `aks-restore-ci` as **Required**. Azure Repos ignores `pr:` triggers in YAML, so without this policy pull requests are not tested.

**Check:** run `aks-restore-ci` once and confirm it succeeds.

---

# Phase G: test and go live

## 16. Run a plan-only test

**What this does:** runs only the Plan stage on your agent with the real service connection.

**Why:** it proves that the agent, the sign-in, the Azure permissions and the backup selection work, without changing anything.

1. Open **aks-restore > Run pipeline**, keep branch `main`, tick **Plan only** and run it.
2. The first run asks for permission to use the agent pool and service connection. Select **View > Permit**.
3. Open the **Extensions** tab to read the plan summary.

**Check:** the status is **Ready**, and the vault, target cluster, recovery point time and namespaces are what you expect. If it is **Blocked**, the summary lists every problem with a fix.

This does **not** test access to the private Kubernetes API. The next step does.

## 17. Check private cluster access

**What this does:** connects to the private API as the pipeline identity and asks Kubernetes what it may do. It changes nothing.

**Why:** if this fails, a real restore would complete in Azure but the pipeline would fail afterwards, when it labels and checks the namespaces.

1. Add this file as `pipelines/aks-private-check.yml`, replace the placeholders, merge it to `main` and create a pipeline from it:

   ```yaml
   trigger: none
   pr: none
   pool:
     name: '<agent-pool-name>'
   steps:
     - checkout: self
     - template: templates/steps/setup-kube-tools.yml
       parameters:
         configPath: '$(Build.SourcesDirectory)/config/targets/<target>.json'
     - task: AzureCLI@2
       displayName: Test private AKS connectivity and authorization
       inputs:
         azureSubscription: '<service-connection-name>'
         scriptType: bash
         scriptLocation: inlineScript
         inlineScript: |
           set -euo pipefail
           umask 077
           export KUBECONFIG="$(mktemp "$(Agent.TempDirectory)/aks-check.XXXXXX")"
           trap 'rm -f -- "$KUBECONFIG"' EXIT
           az aks get-credentials --subscription '<target-subscription-id>' \
             --resource-group '<target-resource-group>' --name '<target-aks-name>' \
             --file "$KUBECONFIG" --overwrite-existing
           # Entra-enabled clusters: reuse the task's Azure sign-in. Remove this line for other clusters.
           kubelogin convert-kubeconfig --login azurecli --kubeconfig "$KUBECONFIG"
           kubectl get --raw=/version
           kubectl auth can-i get namespaces
           kubectl auth can-i patch namespaces
           kubectl auth can-i list deployments.apps --namespace '<target-namespace>'
           kubectl auth can-i list statefulsets.apps --namespace '<target-namespace>'
           kubectl auth can-i list persistentvolumeclaims --namespace '<target-namespace>'
           # Only if you use cleanupBeforeRestore:
           # kubectl auth can-i delete namespaces
   ```

2. Run it and permit the pool and service connection when asked.

| Output | Proves |
| --- | --- |
| Version information | DNS, network and sign-in work |
| Every `can-i` line prints `yes` | Kubernetes permissions are right |

**Check:** the run succeeds. The first `no` or connection error stops it. Also confirm that the printed server version is within one minor version of the pinned `kubectl` in [pins.psd1](../scripts/tooling/pins.psd1), which is the [supported range](https://kubernetes.io/releases/version-skew-policy/#kubectl). If the pool has several agents, run it on each one. Afterwards, delete this pipeline and file so they do not keep access to the service connection.

## 18. Run the first restore

**What this does:** performs a real restore under supervision.

**Why:** only a real restore proves the storage path, volumes and application data.

1. In the agreed window, run **aks-restore** from `main` with **Plan only** cleared.
2. Read the new plan. Someone other than the requester approves the **Approve** stage, then the environment approval.
3. Follow the Restore stage. You can also watch the job in the Azure portal, in the vault's **Backup jobs**.
4. When Verify finishes, check the result yourself:

   ```powershell
   az aks command invoke -g $TargetRg -n $TargetAks --subscription $TargetSub `
     --command 'kubectl get namespaces -L aks-restore/target; kubectl get pods,pvc -n <target-namespace>'
   ```

5. Ask the application owner to confirm that the application works and the data is correct. The pipeline checks that pods are ready, not that the data is right.
6. If you expect long restores, also confirm that one running **longer than an hour** finishes normally. The pipeline renews its Azure sign-in with the `keepAzSessionActive` task option, which Microsoft labels experimental.

**Check:** all stages are green, the restored namespaces carry the `aks-restore/target` label, and the application owner accepts the result.

> **If a run fails or times out during Restore, do not rerun it straight away.** The Azure job may still be running, and a rerun starts a new restore. Check the vault's **Backup jobs** first. Azure Backup also limits each backup instance to 10 restores a day.

## 19. Enable unattended restores

**What this does:** lets the nightly schedule run without a person approving it.

1. Decide on `cleanupBeforeRestore` (step 8). Without it, later nightly restores skip everything that already exists.
2. Record who owns the pipeline and who responds when it fails.
3. Set up a failure alert: **Project settings > Notifications**, for failed runs of `aks-restore`.
4. Remove the **Approvals** check from the environment. **Keep** Branch control and Exclusive lock.
5. Confirm that the schedule is listed under **aks-restore > ⋮ > Scheduled runs**. Schedules defined in the Azure DevOps web interface override the one in YAML, so remove any you find there.

**Check:** the next scheduled run completes without approval. Manual runs still need one, in the Approve stage.

---

# Reference

## Operating it

| Task | How |
| --- | --- |
| Restore a specific backup | Run manually and enter its ID in **Pin an exact recovery point ID** |
| Restore the newest backup | Run manually with **Recovery point** set to `n` |
| Pause nightly restores | Put the environment's **Approvals** check back, or disable the pipeline |
| Control staging cost | Delete old disks and blobs from the staging resources regularly, but never while a restore is running. Azure Backup does not remove them. |
| Rotate the agent token | Replace the `azdevops` secret and restart the agent when no job is running |
| Update kubectl, kubelogin or the CLI extension | See [Updating pinned tools](../README.md#updating-pinned-tools) |
| Add another target | Repeat steps 3-5 and 7-18 for it, with its own managed identity and service connection |

## Troubleshooting

**Agent and network**

| Symptom | Cause and fix |
| --- | --- |
| Job stays queued | The pool name does not match, no agent is online, all agents are busy, or permission is pending: open the run and select **Permit** |
| `Azure CLI ... is older than the required` or `pwsh` not found | The agent image lacks a requirement from step 6 |
| `Pinned tools are 'linux-amd64' but this agent is ...` | The agent is not Linux x64 |
| SHA-256 mismatch on a download | A proxy changed the file, or the pin is outdated. Do not bypass the check. |
| Private address does not resolve | The private DNS zone is not linked to the agents' network, or custom DNS does not forward it (step 5) |
| Connection to the private API times out | Peering, routing, NSG, firewall or network policy blocks TCP 443 (step 5) |

**Sign-in and permissions**

| Symptom | Cause and fix |
| --- | --- |
| `AADSTS70021`, `AADSTS700211` or `AADSTS700213` | The issuer or subject on the managed identity does not match the service connection (step 7). New credentials can take a few minutes to work. |
| `AADSTS700024` during a long restore | The sign-in was not renewed. Check that `keepAzSessionActive` is still set. The restore continues in Azure, so check the vault before rerunning. |
| `AuthorizationFailed` | A role is missing or not applied yet: rerun the bootstrap dry run (step 11) |
| `Forbidden` from kubectl | Kubernetes permissions are missing for the pipeline identity (step 12) |
| A stage fails on a branch control check | The run was not started from `main`. This is intended. |

**Backup and restore**

| Symptom | Cause and fix |
| --- | --- |
| `BackupExtensionMissing` or `BackupExtensionUnhealthy` | Install or repair the extension (step 3) |
| `TrustedAccessMissing` | Run the bootstrap (step 11) |
| `RecoveryPointSelection` | Too few usable backups in that tier, or the chosen one exceeds `maxAgeHours` (steps 2 and 8) |
| `ValidateForRestoreFailed` | Usually a missing role; the message from Azure Backup says which |
| Restore job fails while reading staging data | The private endpoint or DNS for the staging account is missing (step 4) |
| Restore succeeds but nothing changed | `Skip` left existing objects alone (step 8) |
| `is not labelled aks-restore/target=...` | Cleanup found a namespace this pipeline did not create, and stopped before deleting anything. Review the namespace before you label or delete it. |
| Verify times out | Look at pod events: often missing node capacity, an image registry the target cannot reach, or a missing storage class |
| Scheduled run waits | The environment approval is still in place, or another run holds the lock |

More codes are listed in the [README](../README.md#troubleshooting).

## Undo the setup

Remove things in this order. Check first that nothing else uses the shared items.

1. Disable or delete the `aks-restore` pipeline, so nothing runs during removal.
2. Delete the service connection, environment and agent pool in Azure DevOps, and the agent namespace on its cluster.
3. Delete the pipeline identity's role assignments **before** the identity itself, so no orphaned entries remain. Then delete the managed identity.
4. If you created them in step 12, delete the `aks-restore-pipeline` ClusterRole and ClusterRoleBinding and the Entra group.
5. Delete the staging resource group **only if it is dedicated to this pipeline**.
6. Remove the trusted access binding, the vault, cluster and extension role assignments, and the custom roles only if no other restore uses them.

Leave the Backup vault, its backups and the backup extension in place. Restored namespaces stay on the target until their owner removes them.

## Final checklist

- [ ] Two or more completed recovery points exist in the chosen tier (step 2)
- [ ] The backup extension on the target is `Succeeded` (step 3)
- [ ] The staging account resolves to a private address from the target cluster (step 4, `VaultStore`)
- [ ] Every agent is online and reaches the private API (steps 5 and 6)
- [ ] The managed identity is used only by this service connection (step 7)
- [ ] No placeholder values remain in the configuration files (steps 8 and 9)
- [ ] `Validation passed.` and the change is merged to `main` (step 10)
- [ ] The bootstrap dry run shows only `Exists` (step 11)
- [ ] The environment has Branch control, Exclusive lock and, until go-live, Approvals (step 13)
- [ ] The service connection has Branch control and is limited to this pipeline (step 14)
- [ ] Plan only is **Ready** (step 16)
- [ ] The private access check passed and was removed (step 17)
- [ ] A supervised restore was accepted by the application owner (step 18)
- [ ] Failure alerts and an owner are in place before unattended runs start (step 19)

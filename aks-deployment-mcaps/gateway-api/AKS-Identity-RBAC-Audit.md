# AKS Identity, RBAC, and Audit

Authentication, authorization, and audit are three separate layers. You need all three — enabling Entra ID alone does not close the audit gap.

---

## 1. Authentication — Entra ID on the control plane

Kubernetes has no identity directory of its own. Without an external IdP you're managing per-cluster credentials, which is exactly the audit gap you want to close.

```bash
# New cluster
az aks create \
  --resource-group $RG --name $CLUSTER \
  --enable-aad \
  --aad-admin-group-object-ids <entra-group-object-id> \
  --generate-ssh-keys
```

Constraints worth knowing up front:

- The Entra tenant used for cluster auth **must** be the same tenant as the subscription holding the cluster.
- Non-interactive logins (CI/CD, older `kubectl`) need the [`kubelogin`](https://github.com/Azure/kubelogin) plugin. See [kubelogin-guide.md](../kubelogin-guide.md).

Docs: [Enable Microsoft Entra ID authentication for the AKS control plane](https://learn.microsoft.com/azure/aks/entra-id-control-plane-authentication)

---

## 2. Close the backdoor — disable local accounts

This is the step most people miss. Local accounts are **enabled by default**, and `az aks get-credentials --admin` returns a certificate-based kubeconfig that bypasses Entra entirely — it is a **non-auditable** path. Entra integration alone does not close it.

```bash
az aks update --resource-group $RG --name $CLUSTER --disable-local-accounts
```

Verify `properties.disableLocalAccounts: true`, then confirm the backdoor is shut:

```bash
az aks get-credentials --resource-group $RG --name $CLUSTER --admin
# Operation failed with status: 'Bad Request'. Details: Getting static credential
# isn't allowed because this cluster is set to disable local accounts.
```

> **Important for existing clusters:** if anyone ever authenticated with a local account, disabling it is not enough — you must [rotate the cluster certificates](https://learn.microsoft.com/azure/aks/certificate-rotation) to revoke the certs they already hold. New clusters need no action.

Enforce at scale with the built-in Azure Policy **"Azure Kubernetes Service Clusters should have local authentication methods disabled"** at subscription or management-group scope.

### Break-glass

Keep a documented path. Requires the **Azure Kubernetes Service Contributor** role on the cluster resource — it grants `Microsoft.ContainerService/managedClusters/write` and is evaluated by Azure Resource Manager, so it works independently of the Entra sign-in path to the Kubernetes API.

```bash
# 1. Temporarily re-enable
az aks update --resource-group $RG --name $CLUSTER --enable-local-accounts

# 2. Pull the local cluster-admin credential
az aks get-credentials --resource-group $RG --name $CLUSTER --admin

# 3. When Entra sign-in is restored: disable again, then rotate certificates
az aks update --resource-group $RG --name $CLUSTER --disable-local-accounts
```

This is only needed when Entra sign-in itself is unavailable. A misconfigured admin group does **not** require break-glass — fix it directly with `az aks update --aad-admin-group-object-ids`.

Docs: [Manage local accounts with Microsoft Entra integration](https://learn.microsoft.com/azure/aks/local-accounts)

---

## 3. Authorization — Azure RBAC for Kubernetes

Entra tells you *who* the caller is. Azure RBAC decides *what they can do*, and keeps the policy in ARM instead of scattered `RoleBinding` YAML across clusters.

```bash
az aks update --resource-group $RG --name $CLUSTER --enable-azure-rbac
```

Requires managed Entra integration to already be on. AKS Automatic clusters have this preconfigured — don't pass the flag there.

### Built-in roles

| Role | Scope of power |
|---|---|
| **AKS RBAC Reader** | Read most objects in a namespace. **Cannot** read `Secrets` (reading Secrets = ServiceAccount credential access = privilege escalation) or roles/bindings. |
| **AKS RBAC Writer** | Read/write most objects. **Can** read Secrets and run Pods as any ServiceAccount in the namespace — treat as namespace-level escalation. |
| **AKS RBAC Admin** | Writer + create roles/bindings in the namespace. No write to resource quota or the namespace object itself. |
| **AKS RBAC Cluster Admin** | Super-user, all namespaces. |

### Assigning roles

```bash
AKS_ID=$(az aks show -g $RG -n $CLUSTER --query id -o tsv)

# Cluster-wide
az role assignment create --role "Azure Kubernetes Service RBAC Admin" \
  --assignee <entra-object-or-client-id> --scope $AKS_ID

# Namespace-scoped (Reader/Writer)
az role assignment create --role "Azure Kubernetes Service RBAC Reader" \
  --assignee <entra-object-or-client-id> \
  --scope $AKS_ID/namespaces/<namespace>
```

Two gotchas:

- Role assignments take **up to 5 minutes** to propagate.
- Namespace-scoped assignments are **not visible** in the portal at that scope — list them with `az role assignment list --scope $AKS_ID/namespaces/<ns>`.

### Least-privilege custom roles

Custom role definitions use `DataActions` under `Microsoft.ContainerService/managedClusters/`:

```json
{
  "Name": "AKS Deployment Reader",
  "Description": "Lets you view all deployments in cluster/namespace.",
  "Actions": [],
  "NotActions": [],
  "DataActions": [
    "Microsoft.ContainerService/managedClusters/apps/deployments/read"
  ],
  "NotDataActions": [],
  "assignableScopes": ["/subscriptions/<sub-id>"]
}
```

```bash
az role definition create --role-definition @deploy-view.json
az role assignment create --role "AKS Deployment Reader" \
  --assignee <entra-object-or-client-id> --scope $AKS_ID
```

### CRD access via ABAC conditions (preview)

A custom role alone cannot filter by CRD group or kind. Add an Azure ABAC condition to the role assignment to do that centrally from Entra ID, without per-cluster `Role`/`RoleBinding` manifests.

Available attributes:

| Attribute | Example |
|---|---|
| `Microsoft.ContainerService/managedClusters/customResources:group` | `secrets-store.csi.x-k8s.io` |
| `Microsoft.ContainerService/managedClusters/customResources:kind` | `secretproviderclasses` |

Condition (`abac-condition.txt`) — lets non-custom-resource reads pass through, restricts CRD reads:

```text
(
 (
  !(ActionMatches{'Microsoft.ContainerService/managedClusters/customresources/read'})
 )
 OR
 (
  @Request[Microsoft.ContainerService/managedClusters/customResources:group] StringEqualsIgnoreCase 'secrets-store.csi.x-k8s.io'
  AND
  @Request[Microsoft.ContainerService/managedClusters/customResources:kind] StringEqualsIgnoreCase 'secretproviderclasses'
 )
)
```

```bash
az role assignment create \
  --role "AKS CRD Reader" \
  --assignee <entra-object-or-client-id> \
  --scope $AKS_ID \
  --condition "$(cat abac-condition.txt)" \
  --condition-version "2.0" \
  --description "Allow reads on SecretProviderClass resources only"
```

> Preview features are provided as-is, excluded from SLAs, and not meant for production use.

Docs: [Use Microsoft Entra ID authorization for the Kubernetes API](https://learn.microsoft.com/azure/aks/manage-azure-rbac)

---

## 4. Audit — diagnostic settings

Control-plane logs are Azure Monitor **resource logs**. They are **not collected at all** until you create a diagnostic setting.

| Category | Lands in table | What it gives you |
|---|---|---|
| `kube-audit-admin` | `AKSAuditAdmin` | API calls that **modify** cluster state, with identity. Excludes `get`/`list`. |
| `kube-audit` | `AKSAudit` | *Everything*, including reads. Only if you need a full interaction trail. |
| `guard` | `AKSControlPlane` | Entra ID + Azure RBAC authorization decisions — the audit trail for section 3. |
| `kube-apiserver`, `kube-controller-manager`, `cluster-autoscaler` | `AKSControlPlane` | Not user-attributed, but correlates system changes to user actions. |

Choose **resource-specific** destination tables (not `AzureDiagnostics`) — this is required to get the `AKSAudit` / `AKSAuditAdmin` / `AKSControlPlane` tables.

> **There is no `AKSGuard` table.** Only `kube-audit` and `kube-audit-admin` get dedicated tables. Everything else — including `guard` — is multiplexed into `AKSControlPlane`, distinguished by the `Category` column. `AKSControlPlane` is unstructured: the payload is a free-text `Message` string, not parsed fields.
>
> ```kusto
> AKSControlPlane
> | where Category == "guard"
> | project TimeGenerated, Level, PodName, Message
> | order by TimeGenerated desc
> ```

```bash
az monitor diagnostic-settings create \
  --name aks-audit \
  --resource $AKS_ID \
  --workspace <log-analytics-workspace-resource-id> \
  --export-to-resource-specific true \
  --logs '[
    {"category":"kube-audit-admin","enabled":true},
    {"category":"guard","enabled":true},
    {"category":"kube-apiserver","enabled":true}
  ]'
```

> **Cost warning:** `kube-audit` is genuinely expensive and noisy. Documented guidance is to prefer `kube-audit-admin`, disable `kube-audit` when not required, and configure the `AKSAudit` table as a **Basic** log plan. For PCI DSS-style requirements set workspace retention to meet your mandate (the AKS PCI reference implementation uses 90 days).

### Exporting to a non-Azure monitoring solution

The diagnostic setting is also the export path — and it is the **only** one. The API server is managed by AKS, so there is no node to read audit files from: an in-cluster collector (Fluent Bit, Fluentd, an OpenTelemetry DaemonSet) can collect container and node logs, but **cannot** collect control-plane audit events. If it doesn't leave through a diagnostic setting, it doesn't leave.

| Destination | Flag | Typical use |
|---|---|---|
| Log Analytics workspace | `--workspace` | The KQL in §5; Microsoft Sentinel |
| Event Hubs | `--event-hub` + `--event-hub-rule` | Streaming to Splunk, Elastic, QRadar, Sumo Logic, Cribl, or any SIEM |
| Storage account | `--storage-account` | Cheap long-term retention / archive |
| Partner solution | `--marketplace-partner-id` | Datadog, Elastic Cloud, Logz.io, Dynatrace resources in Azure |

A single resource supports up to **5** diagnostic settings, so these are additive rather than exclusive — keep Log Analytics for interactive investigation and fan out to the SIEM in parallel:

```bash
az monitor diagnostic-settings create \
  --name aks-audit-siem \
  --resource $AKS_ID \
  --event-hub <event-hub-name> \
  --event-hub-rule <event-hub-namespace-authorization-rule-id> \
  --logs '[
    {"category":"kube-audit-admin","enabled":true},
    {"category":"guard","enabled":true}
  ]'
```

Four things that catch people out:

- `--export-to-resource-specific` only changes the **Log Analytics** table shape. Event Hubs and Storage always receive the Azure Monitor resource-log envelope with the Kubernetes audit event nested inside it as a string — the destination has to parse that itself, and the parsed field names in §5 won't exist until it does.
- Microsoft Sentinel is **not** a separate destination. It's enabled on the Log Analytics workspace that already receives these categories.
- Identity is still the bare Entra object ID. The mapping in §5 has to be reapplied in the destination tool; no enrichment travels with the export.
- Event Hubs throughput units and third-party ingestion are billed independently of workspace ingestion, so the `kube-audit` cost warning above compounds with each additional destination.

Docs: [Monitor Azure Kubernetes Service](https://learn.microsoft.com/azure/aks/monitor-aks) · [AKSAudit table reference](https://learn.microsoft.com/azure/azure-monitor/reference/tables/aksaudit) · [Azure Monitor diagnostic settings](https://learn.microsoft.com/azure/azure-monitor/platform/diagnostic-settings)

---

## 5. Answering "who did what"

`AKSAudit` columns you'll actually use: `Verb`, `User` (dynamic), `ObjectRef` (dynamic), `RequestUri`, `SourceIps`, `ResponseStatus`, `Stage`, `UserAgent`, `Annotations`.

> Swap `AKSAudit` → `AKSAuditAdmin` in any query below if you only enabled `kube-audit-admin`. Schemas are identical; `AKSAuditAdmin` just excludes read verbs.

### User ID → Entra object ID mapping

AKS writes the caller's immutable Entra **object ID** to `User.username`; it does not enrich the audit event with a display name or UPN. Resolve a known user ID (normally the UPN) before querying the audit table:

```bash
USER_ID="user@contoso.com"
USER_OBJECT_ID=$(az ad user show --id "$USER_ID" --query id -o tsv)
printf '%s -> %s\n' "$USER_ID" "$USER_OBJECT_ID"
```

Use `az ad signed-in-user show --query id -o tsv` for the current user. Do not use an application/client ID as a substitute: a service principal has a separate object ID. Resolve non-user actors with `az ad sp show --id <object-or-client-id>` and preserve the principal type in the mapping.

Kusto cannot call Microsoft Graph during a query. For recurring investigations, maintain a reviewed mapping inline (or ingest the same data as a Log Analytics watchlist) and join it to the immutable audit value:

```kusto
let IdentityMap = datatable(ObjectId:string, UserId:string, DisplayName:string, PrincipalType:string)
[
  "<entra-user-object-id>", "user@contoso.com", "Example User", "User",
  "<service-principal-object-id>", "<application-client-id>", "AKS deployment identity", "ServicePrincipal"
];
AKSAudit
| where TimeGenerated > ago(24h)
| where Stage == "ResponseComplete"
| extend ObjectId = tostring(User.username)
| lookup kind=leftouter IdentityMap on ObjectId
| extend Actor = coalesce(DisplayName, UserId, ObjectId),
         IdentityResolved = isnotempty(PrincipalType)
| project TimeGenerated, Actor, ObjectId, UserId, PrincipalType,
          IdentityResolved, Verb, ObjectRef, ResponseStatus, SourceIps, UserAgent
| order by TimeGenerated desc
```

Keep `ObjectId` in every result even after enrichment. Display names and UPNs can change; the object ID is the stable value recorded by the audit event. Unresolved values can also be Kubernetes system identities such as `system:serviceaccount:<namespace>:<name>` or `masterclient`, so do not assume every actor is an Entra user.

### Automating the identity map

The inline `datatable` above goes stale the moment someone new touches the cluster. Four ways to stop hand-maintaining it. The first two produce a `let IdentityMap = …` block the queries below consume unchanged. The third publishes `IdentityMap` as a workspace function, so you delete the `let` entirely and the queries still resolve the name. The fourth lands the map in a real table you join.

**If Microsoft Sentinel with UEBA is enabled on the workspace**, Entra identities are already synced into the `IdentityInfo` table. No script, no refresh job:

```kusto
let IdentityMap =
    IdentityInfo
    | summarize arg_max(TimeGenerated, *) by AccountObjectId
    | project ObjectId      = AccountObjectId,
              UserId        = AccountUPN,
              DisplayName   = AccountDisplayName,
              PrincipalType = "User";
```

`IdentityInfo` is a snapshot table that appends a new row per identity per sync, hence the `arg_max` dedupe. It covers Entra users and groups; service principals generally are not present, so those still fall through to the raw object ID.

#### Enabling UEBA

UEBA is off by default and `IdentityInfo` does not exist until you turn it on. Enable it on the same workspace the `AKSAudit` data lands in, otherwise the join needs a cross-workspace reference.

- **Permissions**: Entra **Security Administrator**, plus **Owner** or **Contributor** on the resource group. Least-privileged alternative is **Microsoft Sentinel Contributor** on the workspace and **Log Analytics Contributor** on the resource group. Clear any Azure resource locks on the workspace first.
- **Enable**: Defender portal → **System** > **Settings** > **Microsoft Sentinel** > **UEBA** tab → toggle **Turn on UEBA feature**, then select **Microsoft Entra ID** as the directory source. On-premises Active Directory is optional and requires Defender for Identity with a sensor on a domain controller. Microsoft Sentinel in the Azure portal is retired after **March 31, 2027**, so prefer the Defender portal path.
- **Cost**: UEBA needs no additional license, but the tables it creates are billed at normal Log Analytics ingestion and retention rates.
- **Timing**: the directory sync populates `IdentityInfo` shortly after enablement — you do not need to wait for behavioral baselines, which are only relevant to `BehaviorAnalytics`. Later profile, group and role changes reingest within 15–30 minutes, with a full resync every 14 days.
- **Retention**: `IdentityInfo` defaults to 30 days, so the map only resolves actors seen inside that window. Widen the audit lookback beyond 30 days and older actors fall back to the raw object ID.

**Without Sentinel**, refresh a CSV on a schedule and read it with `externaldata()`. The query always sees the latest blob:

```kusto
let IdentityMap =
    externaldata(ObjectId:string, UserId:string, DisplayName:string, PrincipalType:string)
    [ h"https://<storage>.blob.core.windows.net/identity/aks-identity-map.csv?<sas>" ]
    with (format="csv", ignoreFirstRecord=true);
```

The `h` prefix keeps the SAS token out of query traces and diagnostics.

The refresh job pulls the distinct actors the cluster has actually seen, resolves them in one Graph call, and overwrites the blob:

```bash
#!/usr/bin/env bash
set -euo pipefail

: "${WORKSPACE_GUID:?}" "${STORAGE_ACCOUNT:?}"

# Only GUID-shaped actors go to Graph — skips masterclient and system: identities.
ids=$(az monitor log-analytics query \
  --workspace "$WORKSPACE_GUID" \
  --analytics-query "AKSAudit
      | where TimeGenerated > ago(30d)
      | extend ObjectId = tostring(User.username)
      | where ObjectId matches regex '^[0-9a-fA-F-]{36}$'
      | distinct ObjectId" \
  -o tsv)

payload=$(printf '%s\n' $ids | jq -R . | jq -sc \
  '{ids: ., types: ["user", "servicePrincipal", "group"]}')

az rest --method POST \
  --url https://graph.microsoft.com/v1.0/directoryObjects/getByIds \
  --headers "Content-Type=application/json" \
  --body "$payload" \
| jq -r '["ObjectId","UserId","DisplayName","PrincipalType"],
         (.value[] | [
            .id,
            (.userPrincipalName // .appId // .mail // ""),
            (.displayName // ""),
            (."@odata.type" | sub("#microsoft.graph."; ""))
         ]) | @csv' > aks-identity-map.csv

az storage blob upload \
  --account-name "$STORAGE_ACCOUNT" \
  --container-name identity \
  --name aks-identity-map.csv \
  --file aks-identity-map.csv \
  --overwrite --auth-mode login
```

`directoryObjects/getByIds` resolves users, service principals and groups in a single request and returns the type in `@odata.type`, so one call replaces a per-actor loop over `az ad user show` / `az ad sp show`. It caps at 1000 IDs per request — batch beyond that.

Run it from an Azure Automation runbook, GitHub Actions job or cron, using a managed identity granted `Directory.Read.All` on Graph plus `Log Analytics Reader` on the workspace and `Storage Blob Data Contributor` on the container. Daily is enough; the map only needs to be fresher than the reporting window.

**Publish the map as a workspace function** and there is no storage account, no SAS token and nothing to expose. The map lives in the workspace as a saved search with a function alias, and `IdentityMap` resolves by name — so you delete the `let IdentityMap = …` block from the queries above and they run verbatim:

```kusto
AKSAudit
| where TimeGenerated > ago(24h)
| where Stage == "ResponseComplete"
| extend ObjectId = tostring(User.username)
| lookup kind=leftouter IdentityMap on ObjectId
| extend Actor = coalesce(DisplayName, UserId, ObjectId)
| project TimeGenerated, Actor, ObjectId, UserId, PrincipalType, Verb, ObjectRef, ResponseStatus
| order by TimeGenerated desc
```

The refresh job is the same Graph call as above, with the last two steps replaced. Instead of writing CSV and uploading a blob, format the response as `datatable` rows and rewrite the function body:

```bash
rows=$(az rest --method POST \
  --url https://graph.microsoft.com/v1.0/directoryObjects/getByIds \
  --headers "Content-Type=application/json" \
  --body "$payload" \
| jq -r '[ .value[]
           | [ .id,
               (.userPrincipalName // .appId // .mail // ""),
               (.displayName // ""),
               (."@odata.type" | sub("#microsoft.graph."; "")) ]
           | map(@json) | join(", ") ]
         | join(",\n  ")')

# create on first run, update thereafter
action=create
az monitor log-analytics workspace saved-search show \
  --resource-group "$RESOURCE_GROUP" \
  --workspace-name "$WORKSPACE_NAME" \
  --name aks-identity-map >/dev/null 2>&1 && action=update

az monitor log-analytics workspace saved-search "$action" \
  --resource-group "$RESOURCE_GROUP" \
  --workspace-name "$WORKSPACE_NAME" \
  --name aks-identity-map \
  --display-name "AKS identity map" \
  --category "AKS audit" \
  --fa IdentityMap \
  --saved-query "datatable(ObjectId:string, UserId:string, DisplayName:string, PrincipalType:string)
[
  $rows
]"
```

`jq`'s `@json` emits each field as a quoted, escaped string literal, which is exactly KQL string syntax — no separate escaping pass. `--fa` sets the function alias: the saved search is named `aks-identity-map`, but queries call it `IdentityMap`.

Publishing needs `microsoft.operationalinsights/workspaces/savedSearches/write` (**Log Analytics Contributor**); anyone who can already query the workspace can call the function. The alias must not contain spaces or special characters and must not start with `_`, which is reserved for Microsoft solution functions. The function body is a single string property on an ARM resource, so keep this to the low thousands of rows — past that, use a table.

**Ingest the map into a custom table** when it is large, or when you want history and want other queries to join it without depending on a function. Create the table, point a direct data collection rule at it, and push rows with the Logs Ingestion API.

Create the table first — the Logs Ingestion API will not create it for you, and custom table names must end in `_CL`:

```bash
az monitor log-analytics workspace table create \
  --resource-group "$RESOURCE_GROUP" \
  --workspace-name "$WORKSPACE_NAME" \
  --name AKSIdentityMap_CL \
  --columns TimeGenerated=datetime ObjectId=string UserId=string \
            DisplayName=string PrincipalType=string
```

Then a DCR. `"kind": "Direct"` is what makes Azure Monitor mint a `logsIngestion` endpoint on the rule itself, so you do not need a separate data collection endpoint unless the workspace is behind Private Link. The DCR must be in the same region as the workspace:

```json
{
  "location": "<workspace-region>",
  "kind": "Direct",
  "properties": {
    "streamDeclarations": {
      "Custom-AKSIdentityMap_CL": {
        "columns": [
          { "name": "TimeGenerated", "type": "datetime" },
          { "name": "ObjectId",      "type": "string" },
          { "name": "UserId",        "type": "string" },
          { "name": "DisplayName",   "type": "string" },
          { "name": "PrincipalType", "type": "string" }
        ]
      }
    },
    "destinations": {
      "logAnalytics": [
        { "workspaceResourceId": "<workspace-resource-id>", "name": "law" }
      ]
    },
    "dataFlows": [
      {
        "streams": ["Custom-AKSIdentityMap_CL"],
        "destinations": ["law"],
        "transformKql": "source",
        "outputStream": "Custom-AKSIdentityMap_CL"
      }
    ]
  }
}
```

```bash
DCR_ID="/subscriptions/$SUBSCRIPTION_ID/resourceGroups/$RESOURCE_GROUP/providers/Microsoft.Insights/dataCollectionRules/dcr-aks-identity-map"

az rest --method PUT \
  --url "https://management.azure.com${DCR_ID}?api-version=2023-03-11" \
  --body @dcr.json

# the refresh job's identity needs this on the DCR
az role assignment create \
  --assignee "$PRINCIPAL_ID" \
  --role "Monitoring Metrics Publisher" \
  --scope "$DCR_ID"

read -r DCR_IMMUTABLE_ID DCR_ENDPOINT < <(az rest --method GET \
  --url "https://management.azure.com${DCR_ID}?api-version=2023-03-11" \
  --query "[properties.immutableId, properties.endpoints.logsIngestion]" -o tsv)
```

The refresh job reshapes the same Graph response into a JSON array and POSTs it. `--resource https://monitor.azure.com` tells the CLI which audience to mint the token for — the ingestion endpoint does not accept ARM tokens:

```bash
az rest --method POST \
  --url https://graph.microsoft.com/v1.0/directoryObjects/getByIds \
  --headers "Content-Type=application/json" \
  --body "$payload" \
| jq '[ .value[] | {
       TimeGenerated: (now | todate),
       ObjectId:      .id,
       UserId:        (.userPrincipalName // .appId // .mail // ""),
       DisplayName:   (.displayName // ""),
       PrincipalType: (."@odata.type" | sub("#microsoft.graph."; ""))
     } ]' > rows.json

az rest --method POST \
  --url "${DCR_ENDPOINT}/dataCollectionRules/${DCR_IMMUTABLE_ID}/streams/Custom-AKSIdentityMap_CL?api-version=2023-01-01" \
  --resource https://monitor.azure.com \
  --headers "Content-Type=application/json" \
  --body @rows.json
```

The stream name in the URL must match the `streamDeclarations` key in the DCR exactly. Rows land in the table within a few minutes.

The table is append-only — every refresh adds a fresh row per identity — so dedupe on read, the same way `IdentityInfo` does:

```kusto
let IdentityMap =
    AKSIdentityMap_CL
    | summarize arg_max(TimeGenerated, *) by ObjectId
    | project ObjectId, UserId, DisplayName, PrincipalType;
```

Set retention on the table to something comfortably longer than your audit lookback, otherwise old actors stop resolving:

```bash
az monitor log-analytics workspace table update \
  --resource-group "$RESOURCE_GROUP" \
  --workspace-name "$WORKSPACE_NAME" \
  --name AKSIdentityMap_CL \
  --retention-time 180
```

#### Picking one

| Approach | Where the map lives | Extra infrastructure | Best for |
| --- | --- | --- | --- |
| `IdentityInfo` | Sentinel UEBA table | None, if UEBA is already on | Workspaces already running Sentinel; no service principals |
| `externaldata()` | CSV in blob storage | Storage account + SAS token | Quick start, no Sentinel, small maps |
| Saved function | The workspace itself | None | No storage and no secrets; queries just use the name |
| Custom table | `AKSIdentityMap_CL` | Custom table + DCR | Large maps, retained history, joins from other queries |

All four resolve to the same four columns, so switching later is a one-block edit — the audit queries themselves never change.

### What did *I* do today

With Entra integration, `User.username` is your **Entra object ID (a GUID)**, not your UPN. Get yours first:

```bash
az ad signed-in-user show --query id -o tsv
```

If that GUID returns no rows, don't guess — list today's actors and find yourself:

```kusto
AKSAudit
| where TimeGenerated > startofday(now())
| where Stage == "ResponseComplete"
| extend Actor = tostring(User.username)
| summarize Calls = count(),
            Verbs = make_set(Verb, 10),
            First = min(TimeGenerated),
            Last  = max(TimeGenerated)
    by Actor, UserAgent
| order by Calls desc
```

Then pin it and read the day back:

```kusto
let me = "<your-entra-object-id>";
AKSAudit
| where TimeGenerated > startofday(now())
| where Stage == "ResponseComplete"
| where tostring(User.username) == me
| extend Namespace = tostring(ObjectRef.namespace),
         Resource  = tostring(ObjectRef.resource),
         Sub       = tostring(ObjectRef.subresource),
         Name      = tostring(ObjectRef.name),
         Code      = toint(ResponseStatus.code)
| project TimeGenerated, Verb, Resource, Sub, Namespace, Name, Code, SourceIps, UserAgent
| order by TimeGenerated asc
```

`startofday(now())` is **UTC**. For a local-day window, shift it — IST is UTC+5:30:

```kusto
let tz = 5h + 30m;
let dayStart = startofday(now() + tz) - tz;
AKSAudit
| where TimeGenerated between (dayStart .. dayStart + 1d)
| where Stage == "ResponseComplete"
| where tostring(User.username) == "<your-entra-object-id>"
| extend LocalTime = TimeGenerated + tz,
         Namespace = tostring(ObjectRef.namespace),
         Resource  = tostring(ObjectRef.resource),
         Name      = tostring(ObjectRef.name)
| project LocalTime, Verb, Resource, Namespace, Name,
          Code = toint(ResponseStatus.code)
| order by LocalTime asc
```

Collapsed to a summary instead of a raw trail:

```kusto
AKSAudit
| where TimeGenerated > startofday(now())
| where Stage == "ResponseComplete"
| where tostring(User.username) == "<your-entra-object-id>"
| summarize Count = count(), LastAt = max(TimeGenerated)
    by Verb,
       Resource  = tostring(ObjectRef.resource),
       Namespace = tostring(ObjectRef.namespace)
| order by Count desc
```

### All mutations, attributed

```kusto
AKSAudit
| where Stage == "ResponseComplete"
| where Verb in ("create", "update", "patch", "delete")
| extend User      = tostring(User.username),
         Groups    = tostring(User.groups),
         Namespace = tostring(ObjectRef.namespace),
         Resource  = tostring(ObjectRef.resource),
         Name      = tostring(ObjectRef.name),
         Code      = toint(ResponseStatus.code)
| project TimeGenerated, User, Verb, Resource, Namespace, Name, Code, SourceIps, UserAgent
| order by TimeGenerated desc
```

### Who exec'd into a pod

```kusto
AKSAudit
| where Stage == "ResponseComplete"
| where tostring(ObjectRef.subresource) in ("exec", "attach", "portforward")
| extend User = tostring(User.username),
         Pod  = strcat(tostring(ObjectRef.namespace), "/", tostring(ObjectRef.name))
| project TimeGenerated, User, Pod, Subresource = tostring(ObjectRef.subresource),
          RequestUri, SourceIps
| order by TimeGenerated desc
```

### Denied requests — detects RBAC gaps and probing

```kusto
AKSAudit
| where toint(ResponseStatus.code) == 403
| extend User   = tostring(User.username),
         Reason = tostring(Annotations["authorization.k8s.io/reason"])
| summarize Attempts = count(), Sample = any(RequestUri)
    by User, Verb, Resource = tostring(ObjectRef.resource), Reason
| order by Attempts desc
```

### Secret access

```kusto
AKSAudit
| where tostring(ObjectRef.resource) == "secrets"
| where Verb in ("get", "list", "watch", "create", "update", "delete")
| extend User = tostring(User.username)
| project TimeGenerated, User, Verb, Namespace = tostring(ObjectRef.namespace),
          Secret = tostring(ObjectRef.name), SourceIps
```

The last two queries need `kube-audit` (not `kube-audit-admin`) for the read verbs — scope that deliberately given the cost.

### Full user activity report

"Every user, everything they did" has three prerequisites. Skipping any of them silently truncates the report rather than failing:

| Prerequisite | Consequence if missing | Section |
|---|---|---|
| `kube-audit` enabled, not just `kube-audit-admin` | Read verbs (`get`/`list`/`watch`) never appear — the report shows mutations only | §4 |
| Local accounts disabled | `--admin` activity is recorded as the `masterclient` certificate identity, attributable to no one | §2 |
| Identity map maintained | Every actor is a bare object ID | §5 above |

Roll-up — one row per actor:

```kusto
let lookback = 30d;
// Swap this for the IdentityInfo or externaldata() form — see "Automating the identity map".
let IdentityMap = datatable(ObjectId:string, UserId:string, DisplayName:string, PrincipalType:string)
[
  "<entra-user-object-id>", "user@contoso.com", "Example User", "User"
];
AKSAudit
| where TimeGenerated > ago(lookback)
| where Stage == "ResponseComplete"
| extend ObjectId  = tostring(User.username),
         Namespace = tostring(ObjectRef.namespace),
         Resource  = tostring(ObjectRef.resource),
         Sub       = tostring(ObjectRef.subresource),
         Code      = toint(ResponseStatus.code),
         SourceIp  = tostring(SourceIps[0])
| where ObjectId !startswith "system:"
| summarize Operations   = count(),
            Mutations    = countif(Verb in ("create", "update", "patch", "delete")),
            Reads        = countif(Verb in ("get", "list", "watch")),
            Denied       = countif(Code == 403),
            ExecSessions = countif(Sub in ("exec", "attach", "portforward")),
            SecretOps    = countif(Resource == "secrets"),
            Namespaces   = make_set(Namespace, 20),
            Verbs        = make_set(Verb, 10),
            SourceIps    = make_set(SourceIp, 10),
            FirstSeen    = min(TimeGenerated),
            LastSeen     = max(TimeGenerated)
    by ObjectId
| lookup kind=leftouter IdentityMap on ObjectId
| extend Actor = coalesce(DisplayName, UserId, ObjectId),
         IdentityResolved = isnotempty(PrincipalType)
| project Actor, ObjectId, PrincipalType, IdentityResolved, Operations, Mutations,
          Reads, Denied, ExecSessions, SecretOps, Namespaces, Verbs, SourceIps,
          FirstSeen, LastSeen
| order by Operations desc
```

The `!startswith "system:"` filter drops controller-manager and service-account chatter, which otherwise dwarfs human activity. Remove it when the report has to cover workload identities too — `ExecSessions`, `SecretOps` and `Denied` are the columns worth reading first.

Line-item evidence for one actor from that report:

```kusto
let actor = "<entra-object-id>";
AKSAudit
| where TimeGenerated > ago(30d)
| where Stage == "ResponseComplete"
| where tostring(User.username) == actor
| project TimeGenerated, Verb,
          Resource  = tostring(ObjectRef.resource),
          Sub       = tostring(ObjectRef.subresource),
          Namespace = tostring(ObjectRef.namespace),
          Name      = tostring(ObjectRef.name),
          Code      = toint(ResponseStatus.code),
          SourceIp  = tostring(SourceIps[0]),
          UserAgent
| order by TimeGenerated asc
```

#### Getting the report out

Portal — Log Analytics workspace → **Logs**, run the query, **Export → CSV**. Capped at 30,000 rows per export; if the roll-up truncates, shorten `lookback` and export in slices.

CLI — repeatable, and the query stays reviewable in source control:

```bash
WORKSPACE_GUID=$(az monitor log-analytics workspace show \
  -g <resource-group> -n <workspace-name> --query customerId -o tsv)

az monitor log-analytics query \
  --workspace "$WORKSPACE_GUID" \
  --analytics-query "@aks-user-report.kql" \
  --timespan P30D \
  -o tsv > aks-user-report.tsv
```

`--workspace` takes the workspace **GUID** (`customerId`), not the ARM resource ID — passing the resource ID fails with an unhelpful error.

For a standing report rather than a one-off, save the query as a **workbook** so it renders under the cluster's Monitoring blade, or wire it to a scheduled query rule to alert on `Denied` or `ExecSessions` crossing a threshold.

The report reaches back only as far as workspace retention (§4). Anything beyond that has to have been archived to a storage account at ingestion time — it cannot be recovered afterwards.

---

## Recommended order of operations

1. Enable Entra integration + admin group → verify sign-in works.
2. Enable `--enable-azure-rbac`, assign the four built-in roles, **wait 5 minutes**, verify.
3. Create the diagnostic setting (`kube-audit-admin` + `guard`, resource-specific tables) — do this *before* step 4 so you have a trail.
4. `--disable-local-accounts`, then **rotate certificates** if the cluster is pre-existing.
5. Document the break-glass runbook (AKS Contributor role, re-enable → use → disable → rotate).
6. Apply the Azure Policy at management-group scope to prevent regression.

Steps 4 and 5 are the ones that actually close the audit gap — 1 through 3 without 4 still leaves `--admin` wide open and invisible.

---

## Notes — observed state of `aks-vk-with-cilium` (2026-09-17)

Live audit of the cluster in `azure-vk-rg`. Authentication (§1) and authorization (§3) are in place; the backdoor (§2) is still open.

### Decoding `aadProfile`

```json
"aadProfile": {
  "adminGroupObjectIDs": null,
  "adminUsers": null,
  "enableAzureRbac": true,
  "managed": true,
  "tenantID": "16b3c013-d300-468d-ac64-7eda0820b6d3"
}
```

| Field | Value | Meaning |
|---|---|---|
| `managed` | `true` | AKS-managed Entra integration. Azure owns the server/client app registrations — not the deprecated legacy mode with hand-created app regs. |
| `enableAzureRbac` | `true` | Kubernetes authorization is delegated to Azure RBAC. §3 is live. |
| `adminGroupObjectIDs` | `null` | No Entra group pre-bound to `cluster-admin`. |
| `adminUsers` | `null` | No individual Entra user pre-bound to `cluster-admin`. |
| `tenantID` | `16b3c013-…` | Tenant that authenticates sign-ins. Must match the subscription's tenant. |

The `null`s are **correct here, not a gap.** When an admin group *is* set, AKS binds it to `cluster-admin` via a `ClusterRoleBinding`, and those members are authorized by in-cluster Kubernetes RBAC *before* the Azure RBAC check is consulted — bypassing every role assignment in §3. Leaving both `null` routes all admin access through Azure RBAC. This block is exactly what `az aks create --enable-aad --enable-azure-rbac` produces.

### The open gap

```bash
az aks show -g azure-vk-rg -n aks-vk-with-cilium \
  --query "{localAccounts:disableLocalAccounts, azureRbac:aadProfile.enableAzureRbac}" -o table
```

```text
LocalAccounts    AzureRbac
---------------  -----------
False            True
```

`disableLocalAccounts: false` means the local admin account is live, so `az aks get-credentials --admin` still returns a working kubeconfig. That path bypasses Entra sign-in, bypasses every Azure RBAC assignment, and appears in the audit log as the built-in `masterclient` certificate identity rather than a person. **Everything in `aadProfile` above is advisory until this is closed** — see §2.

### Lockout risk before closing it

Subscription **Owner** and **Contributor** are not sufficient for `kubectl` on an Azure-RBAC-enabled cluster. Both grant `actions: *` but carry no `dataActions`, and all four `Azure Kubernetes Service RBAC *` roles are dataActions-only. The practical failure mode: `actions: *` covers `listClusterUserCredential`, so `az aks get-credentials` succeeds and hands you a kubeconfig — then every `kubectl` call returns 403. If `--admin` has been the working access path, that gap is masked today and surfaces the moment local accounts are disabled.

Check for a data-plane assignment before touching anything:

```bash
AKS_ID=$(az aks show -g azure-vk-rg -n aks-vk-with-cilium --query id -o tsv)

az role assignment list --scope $AKS_ID --include-inherited \
  --query "[?contains(roleDefinitionName,'RBAC')].{principal:principalName, role:roleDefinitionName, scope:scope}" \
  -o table
```

Empty result means nobody has `kubectl` access except via the backdoor. Grant one first:

```bash
az role assignment create \
  --assignee $(az ad signed-in-user show --query id -o tsv) \
  --role "Azure Kubernetes Service RBAC Cluster Admin" \
  --scope $AKS_ID
```

Wait 5 minutes for propagation and confirm `kubectl get nodes` works on the **non-admin** context. Only then close the backdoor and drop the stale admin context:

```bash
az aks update -g azure-vk-rg -n aks-vk-with-cilium --disable-local-accounts
kubectl config delete-context aks-vk-with-cilium-admin
az aks get-credentials -g azure-vk-rg -n aks-vk-with-cilium --overwrite-existing
```

After this, `--admin` returns `Bad Request` instead of a kubeconfig, and every `kubectl` call carries an Entra object ID into `AKSAudit` — which is what makes the §5 queries meaningful.

> This is a pre-existing cluster, so **rotate certificates** after disabling if anyone ever pulled `--admin` credentials. Disabling alone does not revoke certs already in hand.

### Remaining checklist

| § | Item | Status |
|---|---|---|
| 1 | Entra integration (`managed: true`) | Confirmed |
| 3 | Azure RBAC (`enableAzureRbac: true`) | Confirmed |
| 3 | At least one data-plane `RBAC *` role assignment | Unverified — check before §2 |
| 4 | Diagnostic setting (`kube-audit-admin` + `guard`, resource-specific) | Unverified — do before §2 |
| 2 | `--disable-local-accounts` | **Open** — `disableLocalAccounts: false` |
| 2 | Certificate rotation | Pending §2 |
| 2 | Break-glass runbook documented | Unverified |
| — | Azure Policy at management-group scope | Unverified |

Diagnostic settings must land before local accounts are disabled, otherwise the cutover itself is unaudited:

```bash
az monitor diagnostic-settings list --resource $AKS_ID \
  --query "value[].{name:name, categories:logs[?enabled].category}" -o json
```

> Break-glass re-enable (`az aks update --enable-local-accounts`) requires Azure control-plane access and records a `Microsoft.ContainerService/managedClusters/write` entry in the Azure Activity Log — the escape hatch is itself audited. Worth an alert rule on that operation.

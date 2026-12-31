# Azure AI Foundry Deployment with Bicep

This folder contains Bicep templates to deploy a complete Azure AI Foundry (AI Studio) infrastructure for building and deploying AI agents.

## 🏗️ What Gets Deployed

1. **Azure AI Foundry Hub** (Machine Learning Workspace)
   - Kind: Hub (for AI Studio)
   - Managed identity enabled
   - System datastores using managed identity

2. **Azure OpenAI Service**
   - Model deployment (GPT-4o by default)
   - API key and endpoint configured
   - Connected to AI Hub

3. **Supporting Infrastructure**
   - Storage Account (Standard_LRS)
   - Key Vault (with RBAC)
   - Application Insights (with Log Analytics)
   - Container Registry (Basic SKU)
   - Managed Identity with role assignments

4. **Role Assignments**
   - Storage Blob Data Contributor
   - Key Vault Secrets Officer
   - ACR Pull
   - Cognitive Services OpenAI User

## 📋 Prerequisites

1. **Azure CLI** installed and logged in:
   ```powershell
   az login
   az account set --subscription "<your-subscription-id>"
   ```

2. **Resource Group** (will be created if doesn't exist):
   ```powershell
   az group create --name rg-ai-foundry --location eastus
   ```

3. **Update Parameters**: Edit `azure-ai-foundry.bicepparam` with globally unique names:
   - `storageAccountName` (lowercase, 3-24 chars)
   - `containerRegistryName` (alphanumeric, 5-50 chars)
   - `openAiName` (will become subdomain)

## 🚀 Deployment

### Option 1: Deploy with Parameters File (Recommended)

```powershell
# Navigate to biceps folder
cd "C:\Users\vinaykumar\OneDrive - Microsoft\Documents\workspace\workspace_AI\biceps"

# Create resource group
az group create --name rg-ai-foundry --location eastus

# Deploy
az deployment group create `
  --resource-group rg-ai-foundry `
  --template-file ./azure-ai-foundry.bicep `
  --parameters ./azure-ai-foundry.bicepparam
```

### Option 2: Deploy with Inline Parameters

```powershell
az deployment group create `
  --resource-group rg-ai-foundry `
  --template-file ./azure-ai-foundry.bicep `
  --parameters `
    aiHubName='my-ai-hub' `
    openAiName='my-openai-service' `
    storageAccountName='staihub001' `
    keyVaultName='kv-aihub-001' `
    appInsightsName='ai-aihub-001' `
    containerRegistryName='craihub001' `
    location='eastus'
```

### Option 3: What-If Analysis (Check before deploying)

```powershell
az deployment group what-if `
  --resource-group rg-ai-foundry `
  --template-file ./azure-ai-foundry.bicep `
  --parameters ./azure-ai-foundry.bicepparam
```

## 📊 After Deployment

The deployment will output important values:

- `projectEndpoint`: Use this for AzureAIAgentClient
- `openAiEndpoint`: Azure OpenAI endpoint
- `modelDeploymentName`: Model deployment name
- `managedIdentityClientId`: For authentication
- `workspaceId`: Workspace identifier

### View Outputs

```powershell
az deployment group show `
  --resource-group rg-ai-foundry `
  --name azure-ai-foundry `
  --query properties.outputs
```

## 🔌 Connect Your Agent Code

After deployment, update your `.env` file:

```properties
# Azure AI Foundry Project Endpoint (from deployment output)
AZURE_AI_PROJECT_ENDPOINT="<projectEndpoint-from-output>"

# Model deployment name
AZURE_OPENAI_MODEL="gpt-4o"

# Optional: Azure OpenAI direct connection
AZURE_OPENAI_ENDPOINT="<openAiEndpoint-from-output>"
```

### Python Code Example

```python
import asyncio
import os
from dotenv import load_dotenv
from agent_framework import ChatAgent
from agent_framework.azure import AzureAIAgentClient
from azure.identity.aio import DefaultAzureCredential

load_dotenv()

async def main():
    project_endpoint = os.getenv("AZURE_AI_PROJECT_ENDPOINT")
    model = os.getenv("AZURE_OPENAI_MODEL", "gpt-4o")
    
    async with (
        DefaultAzureCredential() as credential,
        ChatAgent(
            chat_client=AzureAIAgentClient(
                async_credential=credential,
                project_endpoint=project_endpoint,
                model_deployment_name=model
            ),
            instructions="You are a helpful AI assistant.",
        ) as agent,
    ):
        thread = agent.get_new_thread()
        response = await agent.run("Hello!", thread=thread)
        print(response.text)

if __name__ == "__main__":
    asyncio.run(main())
```

## 🌐 Access Azure AI Studio

1. Go to https://ai.azure.com
2. Sign in with your Azure credentials
3. Select your hub (the deployed AI Hub)
4. You can now:
   - Deploy additional models
   - Create projects
   - Manage connections
   - Configure compute
   - Test models in Playground

## 🔍 Verify Deployment

```powershell
# List all resources in the resource group
az resource list --resource-group rg-ai-foundry --output table

# Check AI Hub status
az ml workspace show --name <aiHubName> --resource-group rg-ai-foundry

# Check Azure OpenAI deployments
az cognitiveservices account deployment list `
  --name <openAiName> `
  --resource-group rg-ai-foundry
```

## 🧹 Cleanup

To delete all resources:

```powershell
az group delete --name rg-ai-foundry --yes --no-wait
```

## 📝 Customization

### Change Model

Edit `azure-ai-foundry.bicepparam`:
```bicep
param modelDeploymentName = 'gpt-35-turbo'
param modelName = 'gpt-35-turbo'
param modelVersion = '0125'
param modelCapacity = 30
```

### Add More Models

You can add additional model deployments by extending the Bicep template or deploying them through Azure AI Studio.

### Change Region

Update the `location` parameter. Ensure the region supports:
- Azure AI Foundry
- Azure OpenAI
- The specific model you want to deploy

Available regions: eastus, eastus2, westus, westus2, northcentralus, southcentralus, westeurope, etc.

## 🛠️ Troubleshooting

### Common Issues

1. **Name already exists**: Resource names must be globally unique. Change:
   - `storageAccountName`
   - `containerRegistryName`
   - `openAiName`

2. **Quota exceeded**: Request quota increase for Azure OpenAI in your region

3. **Model not available**: Check model availability in your region:
   ```powershell
   az cognitiveservices account list-models `
     --location eastus `
     --query "[?kind=='OpenAI']"
   ```

4. **Role assignment delays**: Role assignments can take 5-10 minutes to propagate

## 📚 Additional Resources

- [Azure AI Foundry Documentation](https://learn.microsoft.com/azure/ai-studio/)
- [Azure OpenAI Service](https://learn.microsoft.com/azure/ai-services/openai/)
- [Agent Framework GitHub](https://github.com/microsoft/agent-framework)
- [Bicep Documentation](https://learn.microsoft.com/azure/azure-resource-manager/bicep/)

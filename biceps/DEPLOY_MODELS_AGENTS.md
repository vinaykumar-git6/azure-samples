# Deploy Models and Agents with Bicep

This template deploys Azure OpenAI model deployments and creates AI agents in an existing Azure AI Foundry project using Bicep.

## 🎯 What This Template Does

1. **Deploys Azure OpenAI Models**
   - Multiple model deployments (GPT-4o, GPT-3.5-turbo, etc.)
   - Configurable capacity (TPM)
   - Sequential deployment to avoid conflicts

2. **Creates AI Agents**
   - Multiple agents with different roles
   - Custom instructions per agent
   - Model assignment
   - Temperature and TopP configuration

3. **Uses Deployment Scripts**
   - Python-based agent creation
   - Azure CLI container
   - Managed identity for secure access
   - Output capture for verification

## 📋 Prerequisites

1. **Existing Azure AI Foundry Hub**
   - Deployed using `azure-ai-foundry.bicep` or already exists
   - Name and resource group

2. **Existing Azure OpenAI Resource**
   - Must be connected to the AI Foundry hub
   - Has sufficient quota for model deployments

3. **Azure CLI**
   ```powershell
   az login
   az account set --subscription "<your-subscription-id>"
   ```

4. **Required Permissions**
   - Contributor or Owner on resource group
   - Ability to create managed identities
   - Ability to assign roles

## 🚀 Deployment

### Step 1: Update Parameters

Edit `deploy-models-agents.bicepparam`:

```bicep
// Update with your resource names
param aiHubName = 'your-ai-hub-name'
param openAiName = 'your-openai-resource-name'
param resourceGroupName = 'your-resource-group'
```

### Step 2: Deploy

```powershell
cd "C:\Users\vinaykumar\OneDrive - Microsoft\Documents\workspace\workspace_AI\biceps"

# Deploy to existing resource group
az deployment group create `
  --resource-group rg-ai-foundry `
  --template-file ./deploy-models-agents.bicep `
  --parameters ./deploy-models-agents.bicepparam
```

### Step 3: Verify Deployment

```powershell
# Check deployment status
az deployment group show `
  --resource-group rg-ai-foundry `
  --name deploy-models-agents `
  --query properties.outputs

# List model deployments
az cognitiveservices account deployment list `
  --name openai-agents-dev `
  --resource-group rg-ai-foundry

# Check agents in AI Studio
# Go to https://ai.azure.com -> Your Project -> Agents
```

## 📊 What Gets Created

### Model Deployments

The default configuration deploys:

| Model | Name | Version | Capacity |
|-------|------|---------|----------|
| GPT-4o | gpt-4o | 2024-08-06 | 30K TPM |
| GPT-3.5 Turbo | gpt-35-turbo | 0125 | 30K TPM |
| GPT-4o Mini | gpt-4o-mini | 2024-07-18 | 50K TPM |

### AI Agents

| Agent Name | Model | Purpose | Temperature |
|------------|-------|---------|-------------|
| customer-support-agent | gpt-4o | Customer support | 0.7 |
| data-analyst-agent | gpt-4o | Data analysis | 0.3 |
| code-reviewer-agent | gpt-4o | Code review | 0.2 |
| content-writer-agent | gpt-4o-mini | Content creation | 0.8 |

## 🔧 Customization

### Add More Models

Edit `deploy-models-agents.bicepparam`:

```bicep
param modelDeployments = [
  // ... existing models
  {
    name: 'gpt-4-turbo'
    modelName: 'gpt-4'
    modelVersion: 'turbo-2024-04-09'
    capacity: 20
  }
]
```

### Add More Agents

```bicep
param agents = [
  // ... existing agents
  {
    name: 'translator-agent'
    description: 'Multi-language translation agent'
    instructions: 'You are a professional translator. Provide accurate translations while preserving context and cultural nuances.'
    model: 'gpt-4o'
    temperature: 0.3
    topP: 0.9
  }
]
```

### Change Agent Configuration

Modify existing agent settings:

```bicep
{
  name: 'customer-support-agent'
  description: 'Updated description'
  instructions: 'Updated instructions...'
  model: 'gpt-4o-mini'  // Use different model
  temperature: 0.5      // Adjust creativity
  topP: 0.9             // Adjust token sampling
}
```

## 📤 Deployment Outputs

After successful deployment:

```powershell
az deployment group show `
  --resource-group rg-ai-foundry `
  --name deploy-models-agents `
  --query properties.outputs --output json
```

Example output:
```json
{
  "aiHubId": "/subscriptions/.../workspaces/aihub-agents-dev",
  "deployedModels": [
    {"name": "gpt-4o", "model": "gpt-4o", "version": "2024-08-06"},
    {"name": "gpt-35-turbo", "model": "gpt-35-turbo", "version": "0125"}
  ],
  "agentScriptOutput": {
    "agents": [
      {"name": "customer-support-agent", "id": "asst_...", "model": "gpt-4o"},
      {"name": "data-analyst-agent", "id": "asst_...", "model": "gpt-4o"}
    ],
    "count": 4
  },
  "agentCreationStatus": "Succeeded"
}
```

## 🔍 Verify in Azure AI Studio

1. Go to https://ai.azure.com
2. Select your project
3. Navigate to:
   - **Deployments** → See model deployments
   - **Agents** → See created agents
4. Test agents in the Playground

## 🎯 Using the Created Agents

### Python Example

```python
from azure.ai.projects import AIProjectClient
from azure.identity import DefaultAzureCredential

credential = DefaultAzureCredential()
project_client = AIProjectClient(
    credential=credential,
    subscription_id="your-subscription-id",
    resource_group_name="rg-ai-foundry",
    project_name="aihub-agents-dev"
)

# List all agents
agents = project_client.agents.list_agents()
for agent in agents:
    print(f"Agent: {agent.name} (ID: {agent.id})")

# Use a specific agent
thread = project_client.agents.create_thread()
message = project_client.agents.create_message(
    thread_id=thread.id,
    role="user",
    content="Hello, I need help with my order"
)

run = project_client.agents.create_run(
    thread_id=thread.id,
    agent_id="asst_your-agent-id"  # From outputs
)
```

### Agent Framework Example

```python
from agent_framework import ChatAgent
from agent_framework.azure import AzureAIAgentClient
from azure.identity.aio import DefaultAzureCredential

async with (
    DefaultAzureCredential() as credential,
    ChatAgent(
        chat_client=AzureAIAgentClient(
            async_credential=credential,
            project_endpoint="https://your-project.eastus.api.azureml.ms",
            model_deployment_name="gpt-4o"
        ),
        instructions="You are a helpful assistant.",
    ) as agent,
):
    response = await agent.run("How can I help you?")
    print(response.text)
```

## 🛠️ Troubleshooting

### Deployment Script Failed

Check the deployment script logs:
```powershell
az deployment-scripts show-log `
  --resource-group rg-ai-foundry `
  --name aihub-agents-dev-create-agents
```

### Model Deployment Quota Exceeded

- Check your quota: `az cognitiveservices usage list --location eastus`
- Request increase: Azure Portal → Quotas
- Reduce capacity in parameters file

### Agent Creation Failed

Common issues:
- Model not deployed yet (check dependencies)
- Insufficient permissions (check role assignments)
- Invalid model name (verify model deployment name)

### Role Assignment Delays

Role assignments can take 5-10 minutes to propagate. If agent creation fails:
1. Wait 10 minutes
2. Retry deployment: `az deployment group create ...`

## 🔄 Update Existing Deployment

To add more models or agents:

1. Edit `deploy-models-agents.bicepparam`
2. Add new models/agents to arrays
3. Redeploy:
   ```powershell
   az deployment group create `
     --resource-group rg-ai-foundry `
     --template-file ./deploy-models-agents.bicep `
     --parameters ./deploy-models-agents.bicepparam
   ```

The deployment is idempotent - existing resources won't be recreated.

## 🧹 Cleanup

### Delete Agents Only

Use Azure AI Studio or Azure CLI:
```powershell
# Via Python
from azure.ai.projects import AIProjectClient
from azure.identity import DefaultAzureCredential

credential = DefaultAzureCredential()
project_client = AIProjectClient(...)
project_client.agents.delete_agent(agent_id="asst_...")
```

### Delete Model Deployments

```powershell
az cognitiveservices account deployment delete `
  --name openai-agents-dev `
  --resource-group rg-ai-foundry `
  --deployment-name gpt-4o
```

### Delete Everything

To remove all resources including the AI Hub:
```powershell
az group delete --name rg-ai-foundry --yes
```

## 📚 Additional Resources

- [Azure AI Foundry Documentation](https://learn.microsoft.com/azure/ai-studio/)
- [Azure OpenAI Model Deployments](https://learn.microsoft.com/azure/ai-services/openai/how-to/create-resource)
- [Bicep Deployment Scripts](https://learn.microsoft.com/azure/azure-resource-manager/bicep/deployment-script-bicep)
- [Azure AI Projects SDK](https://learn.microsoft.com/python/api/overview/azure/ai-projects-readme)

## 💡 Best Practices

1. **Model Selection**
   - Use GPT-4o for complex reasoning tasks
   - Use GPT-3.5-turbo for simple, fast responses
   - Use GPT-4o-mini for cost-effective operations

2. **Capacity Planning**
   - Start with lower capacity (10-30K TPM)
   - Monitor usage and scale up as needed
   - Request quota increases proactively

3. **Agent Design**
   - Clear, specific instructions
   - Appropriate temperature settings
   - Match model to task complexity

4. **Security**
   - Use managed identities (no hardcoded credentials)
   - RBAC for access control
   - Monitor agent usage and costs

5. **Development Workflow**
   - Test agents in AI Studio Playground first
   - Iterate on instructions based on results
   - Version control your Bicep templates

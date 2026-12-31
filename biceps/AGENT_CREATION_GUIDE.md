# Azure AI Foundry - Agent Creation Scripts

This folder contains scripts to create and manage agents in an existing Azure AI Foundry project.

## 📋 Prerequisites

1. **Existing Azure AI Foundry Project**
   - If you don't have one, deploy using `azure-ai-foundry.bicep`
   - Get your project details from https://ai.azure.com

2. **Azure CLI Authentication**
   ```powershell
   az login
   az account set --subscription "<your-subscription-id>"
   ```

3. **Install Required Packages**
   ```powershell
   pip install azure-ai-projects azure-identity azure-ai-ml python-dotenv
   ```

## 🚀 Quick Start

### 1. Configure Environment Variables

Edit `.env.agent` file with your project details:

```properties
AZURE_SUBSCRIPTION_ID="your-subscription-id"
AZURE_RESOURCE_GROUP="rg-ai-foundry"
AZURE_AI_PROJECT_NAME="aihub-agents-dev"
MODEL_DEPLOYMENT_NAME="gpt-4o"
```

To find these values:
- Go to https://ai.azure.com
- Select your project
- Click "Settings" → "Connection details"

### 2. Run the Script

```powershell
# Navigate to biceps folder
cd "C:\Users\vinaykumar\OneDrive - Microsoft\Documents\workspace\workspace_AI\biceps"

# Run the agent creation script
python create-agent.py
```

## 📄 Script Details

### `create-agent.py`

Creates an AI agent in your existing Azure AI Foundry project. The script:

1. ✅ Connects to your Azure AI Foundry project
2. ✅ Verifies model deployments
3. ✅ Creates an AI agent with custom instructions
4. ✅ Tests the agent with a sample query
5. ✅ Provides code samples for integration

**Features:**
- Uses DefaultAzureCredential (secure, no hardcoded keys)
- Lists available connections
- Creates and tests agent in one go
- Provides ready-to-use code snippets

## 🔍 Getting Your Project Information

### Method 1: Azure Portal (ai.azure.com)

1. Go to https://ai.azure.com
2. Sign in and select your project
3. Click "Settings" in the left menu
4. Find your:
   - Subscription ID
   - Resource Group
   - Project Name
   - Project Connection String

### Method 2: Azure CLI

```powershell
# List all AI projects in subscription
az ml workspace list --query "[].{Name:name, ResourceGroup:resourceGroup, Location:location}" -o table

# Get specific project details
az ml workspace show --name aihub-agents-dev --resource-group rg-ai-foundry

# List Azure OpenAI deployments
az cognitiveservices account deployment list --name openai-agents-dev --resource-group rg-ai-foundry
```

### Method 3: From Bicep Deployment Outputs

If you deployed using the Bicep template:

```powershell
az deployment group show `
  --resource-group rg-ai-foundry `
  --name azure-ai-foundry `
  --query properties.outputs
```

## 🎯 What the Script Creates

### Agent Configuration

```python
Agent:
  - Name: "customer-support-agent"
  - Model: "gpt-4o" (or your specified model)
  - Instructions: Custom system prompt
  - Tools: None (can be extended)
  - Temperature: Default
```

### Sample Output

```
======================================================================
Azure AI Foundry - Agent Creation Script
======================================================================

[1/3] Connecting to Azure AI Foundry project...
✓ Connected to project: aihub-agents-dev
  Resource Group: rg-ai-foundry
  Subscription: 12345678-1234-1234-1234-123456789012

[2/3] Checking model deployments...
  Project endpoint: https://eastus.api.azureml.ms/...
  
  Available connections:
    - openai-agents-dev-connection (AzureOpenAI)
  
  ℹ️  Using model deployment: gpt-4o

[3/3] Creating AI agent...
✓ Agent created successfully!
  Agent ID: asst_abc123xyz...
  Agent Name: customer-support-agent
  Model: gpt-4o
  Created At: 2025-11-11T10:30:00Z
```

## 🔧 Customization

### Change Agent Instructions

Edit the `AGENT_INSTRUCTIONS` in `create-agent.py`:

```python
AGENT_INSTRUCTIONS = """You are a financial advisor agent.
You help users with investment advice, portfolio management,
and financial planning. Always provide balanced, unbiased advice."""
```

### Add Tools to Agent

Uncomment and modify the tools parameter:

```python
agent = project_client.agents.create_agent(
    model=MODEL_DEPLOYMENT_NAME,
    name=AGENT_NAME,
    instructions=AGENT_INSTRUCTIONS,
    tools=[
        {"type": "code_interpreter"},  # For code execution
        {"type": "file_search"}         # For file/document search
    ]
)
```

### Use Different Model

Update `.env.agent`:
```properties
MODEL_DEPLOYMENT_NAME="gpt-35-turbo"
```

## 🧪 Testing Your Agent

The script includes a test section that:
1. Creates a conversation thread
2. Sends a test message
3. Runs the agent
4. Retrieves and displays the response

To disable testing, comment out the `[BONUS]` section in `create-agent.py`.

## 📚 Integration Examples

### Using the Agent in Your Code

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

# Create conversation
thread = project_client.agents.create_thread()

# Send message
message = project_client.agents.create_message(
    thread_id=thread.id,
    role="user",
    content="How can I help you today?"
)

# Run agent
run = project_client.agents.create_run(
    thread_id=thread.id,
    agent_id="asst_your-agent-id"
)

# Poll for completion
while run.status in ["queued", "in_progress"]:
    time.sleep(1)
    run = project_client.agents.get_run(thread_id=thread.id, run_id=run.id)

# Get response
if run.status == "completed":
    messages = project_client.agents.list_messages(thread_id=thread.id)
    for msg in messages.data:
        if msg.role == "assistant":
            print(msg.content[0].text.value)
```

### Using with Agent Framework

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
    thread = agent.get_new_thread()
    response = await agent.run("Hello!", thread=thread)
    print(response.text)
```

## 🛠️ Troubleshooting

### "ResourceNotFoundError: Project not found"
- Verify your subscription ID, resource group, and project name
- Ensure you're logged in with `az login`
- Check project exists: `az ml workspace show --name <project> --resource-group <rg>`

### "Model deployment not found"
- List available deployments in your Azure OpenAI resource
- Verify the deployment name matches exactly
- Ensure model is fully deployed (not in "Creating" state)

### "Authentication failed"
- Run `az login` to refresh credentials
- Ensure your account has access to the project
- Check required permissions: "Azure ML Data Scientist" or "Contributor"

### "Module not found"
```powershell
pip install azure-ai-projects azure-identity azure-ai-ml python-dotenv
```

## 📖 Additional Resources

- [Azure AI Foundry Documentation](https://learn.microsoft.com/azure/ai-studio/)
- [Azure AI Projects SDK](https://learn.microsoft.com/python/api/overview/azure/ai-projects-readme)
- [Agent Framework](https://github.com/microsoft/agent-framework)
- [Azure OpenAI Service](https://learn.microsoft.com/azure/ai-services/openai/)

## 🧹 Cleanup

To delete the created agent:

```python
project_client.agents.delete_agent(agent_id="asst_your-agent-id")
```

Or delete from Azure AI Studio:
1. Go to https://ai.azure.com
2. Navigate to your project
3. Select "Agents" in the left menu
4. Delete the agent

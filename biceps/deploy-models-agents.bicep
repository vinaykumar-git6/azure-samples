// ====================================================================
// Deploy Azure OpenAI Model and Create AI Agent
// ====================================================================
// This template:
// 1. Deploys additional Azure OpenAI models to existing resource
// 2. Creates AI agents using deployment script
// 3. Configures agent connections in AI Foundry

@description('Name of the existing Azure AI Foundry hub (workspace)')
param aiHubName string

@description('Name of the existing Azure OpenAI resource')
param openAiName string

@description('Resource group where resources exist')
param resourceGroupName string = resourceGroup().name

@description('Location for resources')
param location string = resourceGroup().location

@description('New model deployment configuration')
param modelDeployments array = [
  {
    name: 'gpt-4o'
    modelName: 'gpt-4o'
    modelVersion: '2024-08-06'
    capacity: 30
  }
  {
    name: 'gpt-35-turbo'
    modelName: 'gpt-35-turbo'
    modelVersion: '0125'
    capacity: 30
  }
]

@description('Agent configurations to create')
param agents array = [
  {
    name: 'customer-support-agent'
    description: 'AI agent for customer support'
    instructions: 'You are a helpful customer support agent. Assist users with their inquiries professionally and empathetically.'
    model: 'gpt-4o'
  }
  {
    name: 'data-analyst-agent'
    description: 'AI agent for data analysis'
    instructions: 'You are a data analyst agent. Help users analyze data, create visualizations, and derive insights.'
    model: 'gpt-4o'
  }
]

@description('Managed identity name for deployment script')
param deploymentScriptIdentityName string = '${aiHubName}-deploy-identity'

@description('Tags for all resources')
param tags object = {
  deployedBy: 'bicep'
  purpose: 'ai-agents'
}

// ====================================================================
// Reference existing resources
// ====================================================================

resource existingAiHub 'Microsoft.MachineLearningServices/workspaces@2025-06-01' existing = {
  name: aiHubName
}

resource existingOpenAi 'Microsoft.CognitiveServices/accounts@2024-10-01' existing = {
  name: openAiName
}

// ====================================================================
// Deploy Additional Models
// ====================================================================

@batchSize(1)
resource additionalModelDeployments 'Microsoft.CognitiveServices/accounts/deployments@2024-10-01' = [for deployment in modelDeployments: {
  parent: existingOpenAi
  name: deployment.name
  sku: {
    name: 'Standard'
    capacity: deployment.capacity
  }
  properties: {
    model: {
      format: 'OpenAI'
      name: deployment.modelName
      version: deployment.modelVersion
    }
    versionUpgradeOption: 'OnceCurrentVersionExpired'
    raiPolicyName: 'Microsoft.Default'
  }
}]

// ====================================================================
// Managed Identity for Deployment Script
// ====================================================================

resource deploymentIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: deploymentScriptIdentityName
  location: location
  tags: tags
}

// Assign Azure ML Data Scientist role to the identity on the workspace
resource mlDataScientistRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(existingAiHub.id, deploymentIdentity.id, 'f6c7c914-8db3-469d-8ca1-694a8f32e121')
  scope: existingAiHub
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'f6c7c914-8db3-469d-8ca1-694a8f32e121') // Azure ML Data Scientist
    principalId: deploymentIdentity.properties.principalId
    principalType: 'ServicePrincipal'
  }
}

// Assign Cognitive Services OpenAI User role to the identity
resource openAiUserRoleForScript 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(existingOpenAi.id, deploymentIdentity.id, '5e0bd9bd-7b93-4f28-af87-19fc36ad61bd')
  scope: existingOpenAi
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '5e0bd9bd-7b93-4f28-af87-19fc36ad61bd') // Cognitive Services OpenAI User
    principalId: deploymentIdentity.properties.principalId
    principalType: 'ServicePrincipal'
  }
}

// ====================================================================
// Deployment Script to Create Agents
// ====================================================================

resource createAgentsScript 'Microsoft.Resources/deploymentScripts@2023-08-01' = {
  name: '${aiHubName}-create-agents'
  location: location
  tags: tags
  kind: 'AzureCLI'
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${deploymentIdentity.id}': {}
    }
  }
  properties: {
    azCliVersion: '2.59.0'
    retentionInterval: 'P1D'
    timeout: 'PT30M'
    cleanupPreference: 'OnSuccess'
    environmentVariables: [
      {
        name: 'SUBSCRIPTION_ID'
        value: subscription().subscriptionId
      }
      {
        name: 'RESOURCE_GROUP'
        value: resourceGroupName
      }
      {
        name: 'PROJECT_NAME'
        value: aiHubName
      }
      {
        name: 'AGENTS_CONFIG'
        value: string(agents)
      }
    ]
    scriptContent: '''
      #!/bin/bash
      set -e
      
      echo "Installing required packages..."
      pip install --quiet azure-ai-projects azure-identity
      
      echo "Creating agents script..."
      cat > /tmp/create_agents.py << 'PYTHON_SCRIPT'
import os
import json
import sys
from azure.ai.projects import AIProjectClient
from azure.identity import DefaultAzureCredential

# Get configuration from environment
subscription_id = os.getenv("SUBSCRIPTION_ID")
resource_group = os.getenv("RESOURCE_GROUP")
project_name = os.getenv("PROJECT_NAME")
agents_config = json.loads(os.getenv("AGENTS_CONFIG"))

print(f"Connecting to project: {project_name}")
print(f"Resource Group: {resource_group}")
print(f"Subscription: {subscription_id}")

try:
    # Connect to project
    credential = DefaultAzureCredential()
    project_client = AIProjectClient(
        credential=credential,
        subscription_id=subscription_id,
        resource_group_name=resource_group,
        project_name=project_name
    )
    
    created_agents = []
    
    # Create each agent
    for agent_config in agents_config:
        print(f"\nCreating agent: {agent_config['name']}")
        
        try:
            agent = project_client.agents.create_agent(
                model=agent_config['model'],
                name=agent_config['name'],
                instructions=agent_config['instructions'],
                description=agent_config.get('description', '')
            )
            
            print(f"  ✓ Created agent: {agent.id}")
            created_agents.append({
                "name": agent.name,
                "id": agent.id,
                "model": agent.model
            })
            
        except Exception as e:
            print(f"  ✗ Error creating agent {agent_config['name']}: {e}")
            continue
    
    # Output results
    output = {
        "agents": created_agents,
        "count": len(created_agents)
    }
    
    print(f"\n✓ Successfully created {len(created_agents)} agents")
    print(json.dumps(output, indent=2))
    
    # Write output for deployment script
    with open('/tmp/agents_output.json', 'w') as f:
        json.dump(output, f)
    
except Exception as e:
    print(f"✗ Script failed: {e}", file=sys.stderr)
    sys.exit(1)
PYTHON_SCRIPT

      echo "Running agent creation script..."
      python /tmp/create_agents.py
      
      # Read and output results
      if [ -f /tmp/agents_output.json ]; then
        cat /tmp/agents_output.json
      fi
      
      echo "✓ Deployment script completed successfully"
    '''
  }
  dependsOn: [
    additionalModelDeployments
    mlDataScientistRole
    openAiUserRoleForScript
  ]
}

// ====================================================================
// Outputs
// ====================================================================

@description('AI Hub resource ID')
output aiHubId string = existingAiHub.id

@description('Azure OpenAI resource ID')
output openAiId string = existingOpenAi.id

@description('Deployed model names')
output deployedModels array = [for (deployment, i) in modelDeployments: {
  name: deployment.name
  model: deployment.modelName
  version: deployment.modelVersion
}]

@description('Agent creation script output')
output agentScriptOutput object = createAgentsScript.properties.outputs

@description('Agent creation status')
output agentCreationStatus string = createAgentsScript.properties.provisioningState

using './azure-ai-foundry.bicep'

// ====================================================================
// Azure AI Foundry Parameters
// ====================================================================
// Replace these values with your own unique names

// AI Hub Configuration
param aiHubName = 'aihub-agents-dev-0603'
param friendlyName = 'AI Agents Development Hub'
param hubDescription = 'Azure AI Foundry hub for building and deploying AI agents'

// Azure OpenAI Configuration
param openAiName = 'openai-agents-dev-0603'
param modelDeploymentName = 'gpt-4.1'
param modelName = 'gpt-4.1'
param modelVersion = '2024-08-06'
param modelCapacity = 30

// Supporting Resources (must be globally unique)
// Replace these with your own unique values
param storageAccountName = 'stagenthub001'  // lowercase, 3-24 chars
param keyVaultName = 'kv-agent-hub-001'      // 3-24 chars
param appInsightsName = 'ai-agent-hub-001'
param containerRegistryName = 'cragenthub001'  // alphanumeric, 5-50 chars

// Location
param location = 'uaenorth'

// Tags
param tags = {
  environment: 'development0603'
  purpose: 'ai-agents-automation'
  project: 'agent-framework'
  managedBy: 'bicep'
  createdDate: '2025-11-11'
}

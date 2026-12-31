using './deploy-models-agents.bicep'

// ====================================================================
// Configuration for Model Deployments and Agent Creation
// ====================================================================

// Existing Resource Names (from previous deployment)
param aiHubName = 'aihub-agents-dev'
param openAiName = 'openai-agents-dev'
param resourceGroupName = 'rg-ai-foundry'
param location = 'eastus'

// Model Deployments to Create
param modelDeployments = [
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
  {
    name: 'gpt-4o-mini'
    modelName: 'gpt-4o-mini'
    modelVersion: '2024-07-18'
    capacity: 50
  }
]

// Agents to Create
param agents = [
  {
    name: 'customer-support-agent'
    description: 'AI agent for customer support inquiries'
    instructions: 'You are a professional customer support agent. Help users with their questions, provide accurate information, and resolve issues efficiently. Always be polite, empathetic, and solution-oriented.'
    model: 'gpt-4o'
  }
  {
    name: 'data-analyst-agent'
    description: 'AI agent for data analysis and insights'
    instructions: 'You are a data analyst agent. Help users analyze datasets, create visualizations, identify patterns, and derive actionable insights. Explain statistical concepts clearly and provide recommendations based on data.'
    model: 'gpt-4o'
  }
  {
    name: 'code-reviewer-agent'
    description: 'AI agent for code review and best practices'
    instructions: 'You are an expert code reviewer. Analyze code for bugs, security issues, performance problems, and adherence to best practices. Provide constructive feedback with specific suggestions for improvement.'
    model: 'gpt-4o'
  }
  {
    name: 'content-writer-agent'
    description: 'AI agent for content creation'
    instructions: 'You are a professional content writer. Create engaging, well-structured content for various purposes including blog posts, documentation, marketing copy, and technical writing. Adapt tone and style based on the target audience.'
    model: 'gpt-4o-mini'
  }
]

// Deployment Script Identity Name
param deploymentScriptIdentityName = 'aihub-agents-deploy-id'

// Tags
param tags = {
  environment: 'development'
  deployedBy: 'bicep'
  purpose: 'ai-agents'
  project: 'agent-framework'
  date: '2025-11-11'
}

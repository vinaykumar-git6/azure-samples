// ====================================================================
// Azure AI Foundry (AI Studio) - Complete Infrastructure Deployment
// ====================================================================
// This template deploys:
// - Azure AI Foundry Hub (Workspace)
// - Azure OpenAI Service with model deployments
// - Storage Account
// - Key Vault
// - Application Insights
// - Container Registry
// - Managed Identity with proper role assignments

@description('Name of the Azure AI Foundry hub (workspace). Must be unique, 3-32 characters.')
@minLength(3)
@maxLength(32)
param aiHubName string

@description('Location for all resources')
param location string = resourceGroup().location

@description('Friendly name for the AI Hub')
param friendlyName string = 'AI Foundry Hub'

@description('Description of the AI Hub')
param hubDescription string = 'Azure AI Foundry Hub for agent development'

@description('Azure OpenAI resource name')
@minLength(2)
@maxLength(64)
param openAiName string

@description('Azure OpenAI model deployment name (e.g., gpt-4, gpt-4o, gpt-35-turbo)')
param modelDeploymentName string = 'gpt-4o'

@description('Azure OpenAI model name')
param modelName string = 'gpt-4o'

@description('Azure OpenAI model version')
param modelVersion string = '2024-08-06'

@description('Model capacity (TPM in thousands)')
param modelCapacity int = 30

@description('Storage account name (must be globally unique, 3-24 chars, lowercase only)')
@minLength(3)
@maxLength(24)
param storageAccountName string

@description('Key Vault name')
@minLength(3)
@maxLength(24)
param keyVaultName string

@description('Application Insights name')
param appInsightsName string

@description('Container Registry name (must be globally unique, 5-50 chars, alphanumeric only)')
@minLength(5)
@maxLength(50)
param containerRegistryName string

@description('Tags to apply to all resources')
param tags object = {
  environment: 'dev'
  purpose: 'ai-agents'
  managedBy: 'bicep'
}

// ====================================================================
// Variables
// ====================================================================

var logAnalyticsName = '${aiHubName}-logs'
var managedIdentityName = '${aiHubName}-identity'

// ====================================================================
// 1. Managed Identity (for secure authentication)
// ====================================================================

resource managedIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: managedIdentityName
  location: location
  tags: tags
}

// ====================================================================
// 2. Log Analytics Workspace
// ====================================================================

resource logAnalytics 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: logAnalyticsName
  location: location
  tags: tags
  properties: {
    sku: {
      name: 'PerGB2018'
    }
    retentionInDays: 30
    features: {
      enableLogAccessUsingOnlyResourcePermissions: true
    }
    workspaceCapping: {
      dailyQuotaGb: -1
    }
    publicNetworkAccessForIngestion: 'Enabled'
    publicNetworkAccessForQuery: 'Enabled'
  }
}

// ====================================================================
// 3. Application Insights
// ====================================================================

resource appInsights 'Microsoft.Insights/components@2020-02-02' = {
  name: appInsightsName
  location: location
  tags: tags
  kind: 'web'
  properties: {
    Application_Type: 'web'
    WorkspaceResourceId: logAnalytics.id
    publicNetworkAccessForIngestion: 'Enabled'
    publicNetworkAccessForQuery: 'Enabled'
  }
}

// ====================================================================
// 4. Storage Account
// ====================================================================

resource storageAccount 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: storageAccountName
  location: location
  tags: tags
  sku: {
    name: 'Standard_LRS'
  }
  kind: 'StorageV2'
  properties: {
    accessTier: 'Hot'
    allowBlobPublicAccess: false
    supportsHttpsTrafficOnly: true
    minimumTlsVersion: 'TLS1_2'
    isHnsEnabled: false
    encryption: {
      services: {
        blob: {
          enabled: true
          keyType: 'Account'
        }
        file: {
          enabled: true
          keyType: 'Account'
        }
      }
      keySource: 'Microsoft.Storage'
    }
    networkAcls: {
      defaultAction: 'Allow'
      bypass: 'AzureServices'
    }
  }
}

// Assign Storage Blob Data Contributor role to managed identity
resource storageBlobDataContributor 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(storageAccount.id, managedIdentity.id, 'ba92f5b4-2d11-453d-a403-e96b0029c9fe')
  scope: storageAccount
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'ba92f5b4-2d11-453d-a403-e96b0029c9fe') // Storage Blob Data Contributor
    principalId: managedIdentity.properties.principalId
    principalType: 'ServicePrincipal'
  }
}

// ====================================================================
// 5. Key Vault
// ====================================================================

resource keyVault 'Microsoft.KeyVault/vaults@2023-07-01' = {
  name: keyVaultName
  location: location
  tags: tags
  properties: {
    sku: {
      family: 'A'
      name: 'standard'
    }
    tenantId: subscription().tenantId
    enableRbacAuthorization: true
    enableSoftDelete: true
    softDeleteRetentionInDays: 7
    enablePurgeProtection: true
    publicNetworkAccess: 'Enabled'
    networkAcls: {
      defaultAction: 'Allow'
      bypass: 'AzureServices'
    }
  }
}

// Assign Key Vault Secrets Officer role to managed identity
resource keyVaultSecretsOfficer 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(keyVault.id, managedIdentity.id, 'b86a8fe4-44ce-4948-aee5-eccb2c155cd7')
  scope: keyVault
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'b86a8fe4-44ce-4948-aee5-eccb2c155cd7') // Key Vault Secrets Officer
    principalId: managedIdentity.properties.principalId
    principalType: 'ServicePrincipal'
  }
}

// ====================================================================
// 6. Container Registry
// ====================================================================

resource containerRegistry 'Microsoft.ContainerRegistry/registries@2023-11-01-preview' = {
  name: containerRegistryName
  location: location
  tags: tags
  sku: {
    name: 'Basic'
  }
  properties: {
    adminUserEnabled: false
    publicNetworkAccess: 'Enabled'
    networkRuleBypassOptions: 'AzureServices'
    policies: {
      quarantinePolicy: {
        status: 'disabled'
      }
      retentionPolicy: {
        days: 7
        status: 'disabled'
      }
    }
  }
}

// Assign AcrPull role to managed identity
resource acrPullRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(containerRegistry.id, managedIdentity.id, '7f951dda-4ed3-4680-a7ca-43fe172d538d')
  scope: containerRegistry
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '7f951dda-4ed3-4680-a7ca-43fe172d538d') // AcrPull
    principalId: managedIdentity.properties.principalId
    principalType: 'ServicePrincipal'
  }
}

// ====================================================================
// 7. Azure OpenAI Service
// ====================================================================

resource openAi 'Microsoft.CognitiveServices/accounts@2024-10-01' = {
  name: openAiName
  location: location
  tags: tags
  kind: 'OpenAI'
  sku: {
    name: 'S0'
  }
  properties: {
    customSubDomainName: openAiName
    publicNetworkAccess: 'Enabled'
    networkAcls: {
      defaultAction: 'Allow'
    }
    disableLocalAuth: false
  }
}

// Deploy the model
resource modelDeployment 'Microsoft.CognitiveServices/accounts/deployments@2024-10-01' = {
  parent: openAi
  name: modelDeploymentName
  sku: {
    name: 'Standard'
    capacity: modelCapacity
  }
  properties: {
    model: {
      format: 'OpenAI'
      name: modelName
      version: modelVersion
    }
    versionUpgradeOption: 'OnceCurrentVersionExpired'
    raiPolicyName: 'Microsoft.Default'
  }
}

// Assign Cognitive Services OpenAI User role to managed identity
resource openAiUserRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(openAi.id, managedIdentity.id, '5e0bd9bd-7b93-4f28-af87-19fc36ad61bd')
  scope: openAi
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '5e0bd9bd-7b93-4f28-af87-19fc36ad61bd') // Cognitive Services OpenAI User
    principalId: managedIdentity.properties.principalId
    principalType: 'ServicePrincipal'
  }
}

// ====================================================================
// 8. Azure AI Foundry Hub (Machine Learning Workspace)
// ====================================================================

resource aiHub 'Microsoft.MachineLearningServices/workspaces@2025-06-01' = {
  name: aiHubName
  location: location
  tags: tags
  kind: 'Hub'
  identity: {
    type: 'SystemAssigned,UserAssigned'
    userAssignedIdentities: {
      '${managedIdentity.id}': {}
    }
  }
  sku: {
    name: 'Basic'
    tier: 'Basic'
  }
  properties: {
    friendlyName: friendlyName
    description: hubDescription
    storageAccount: storageAccount.id
    keyVault: keyVault.id
    applicationInsights: appInsights.id
    containerRegistry: containerRegistry.id
    primaryUserAssignedIdentity: managedIdentity.id
    publicNetworkAccess: 'Enabled'
    hbiWorkspace: false
    v1LegacyMode: false
    enableDataIsolation: false
    systemDatastoresAuthMode: 'Identity'
  }
  dependsOn: [
    storageBlobDataContributor
    keyVaultSecretsOfficer
    acrPullRole
    openAiUserRole
  ]
}

// ====================================================================
// 9. Connection from AI Hub to Azure OpenAI
// ====================================================================

resource openAiConnection 'Microsoft.MachineLearningServices/workspaces/connections@2025-06-01' = {
  parent: aiHub
  name: '${openAiName}-connection'
  properties: {
    category: 'AzureOpenAI'
    target: openAi.properties.endpoint
    authType: 'ApiKey'
    isSharedToAll: true
    credentials: {
      key: openAi.listKeys().key1
    }
    metadata: {
      ApiVersion: '2024-08-01-preview'
      ApiType: 'azure'
      ResourceId: openAi.id
    }
  }
}

// ====================================================================
// Outputs
// ====================================================================

@description('The resource ID of the AI Hub')
output aiHubId string = aiHub.id

@description('The name of the AI Hub')
output aiHubName string = aiHub.name

@description('The Azure AI Foundry project endpoint (use this for agent connections)')
output projectEndpoint string = aiHub.properties.discoveryUrl

@description('The workspace ID for programmatic access')
output workspaceId string = aiHub.properties.workspaceId

@description('Azure OpenAI endpoint')
output openAiEndpoint string = openAi.properties.endpoint

@description('Azure OpenAI resource ID')
output openAiResourceId string = openAi.id

@description('Model deployment name')
output modelDeploymentName string = modelDeployment.name

@description('Managed Identity Client ID')
output managedIdentityClientId string = managedIdentity.properties.clientId

@description('Managed Identity Principal ID')
output managedIdentityPrincipalId string = managedIdentity.properties.principalId

@description('Storage Account ID')
output storageAccountId string = storageAccount.id

@description('Key Vault URI')
output keyVaultUri string = keyVault.properties.vaultUri

@description('Application Insights Instrumentation Key')
@secure()
output appInsightsInstrumentationKey string = appInsights.properties.InstrumentationKey

@description('Application Insights Connection String')
@secure()
output appInsightsConnectionString string = appInsights.properties.ConnectionString

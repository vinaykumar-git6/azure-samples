using './storage-account.bicep'

// Required parameters
// Note: Storage account name must be globally unique, 3-24 chars, lowercase + numbers only
param storageAccountName = 'mystorageacct0010603'

// Optional parameters with common defaults
param location = 'eastus'
param skuName = 'Standard_LRS'
param kind = 'StorageV2'
param accessTier = 'Hot'
param allowBlobPublicAccess = false
param supportsHttpsTrafficOnly = true
param minimumTlsVersion = 'TLS1_2'

param tags = {
  environment: 'dev'
  project: 'demo'
}

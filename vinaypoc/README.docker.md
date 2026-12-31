# Customer Management API - Docker Deployment Guide

This guide explains how to build and run the Customer Management Azure Functions API using Docker.

## Prerequisites

- Docker Desktop installed and running
- Azure Cosmos DB account created
- Azure CLI installed (for authentication during local development)

## Quick Start

### 1. Set Up Environment Variables

Copy the example environment file and update with your values:

```bash
cp .env.example .env
```

Edit `.env` and set your Azure Cosmos DB endpoint and other configuration.

### 2. Build the Docker Image

```bash
docker build -t customer-function-app:latest .
```

### 3. Run with Docker Compose

```bash
docker-compose up -d
```

The API will be available at `http://localhost:8080/api`

### 4. Test the API

```bash
# Health check
curl http://localhost:8080/api/health

# Create a customer
curl -X POST http://localhost:8080/api/customers \
  -H "Content-Type: application/json" \
  -d '{
    "id": "CUST001",
    "name": "John Doe",
    "email": "john.doe@example.com",
    "phone": "+1-555-0100",
    "account_type": "Standard",
    "balance": 1000.00
  }'

# List customers
curl http://localhost:8080/api/customers

# Get specific customer
curl http://localhost:8080/api/customers/CUST001

# Update customer
curl -X PUT http://localhost:8080/api/customers/CUST001 \
  -H "Content-Type: application/json" \
  -d '{
    "balance": 1500.00,
    "status": "Active"
  }'
```

## Manual Docker Run (without Docker Compose)

```bash
docker run -d \
  --name customer-function-app \
  -p 8080:80 \
  -e COSMOS_ENDPOINT="https://your-cosmos-account.documents.azure.com:443/" \
  -e COSMOS_DATABASE="CustomerDB" \
  -e COSMOS_CONTAINER="Accounts" \
  -e AzureWebJobsStorage="your-storage-connection-string" \
  -v ~/.azure:/root/.azure:ro \
  customer-function-app:latest
```

## Authentication

### Local Development

The container uses **Azure CLI authentication** by default for local development. Make sure you're logged in:

```bash
az login
```

The Docker volume mount (`~/.azure:/root/.azure:ro`) shares your Azure CLI credentials with the container.

### Production Deployment

For production in Azure Container Instances (ACI) or Azure Kubernetes Service (AKS), use **Managed Identity**:

1. Enable managed identity on your container service
2. Grant the identity **Cosmos DB Built-in Data Contributor** role
3. Remove the `.azure` volume mount
4. Set `AZURE_CLIENT_ID` if using user-assigned managed identity

## Deploy to Azure Container Instances (ACI)

### Option 1: Using Azure CLI

```bash
# Login to Azure
az login

# Create resource group (if not exists)
az group create --name rg-customer-api --location eastus

# Create Azure Container Registry (ACR)
az acr create \
  --resource-group rg-customer-api \
  --name yourcustomacr \
  --sku Basic

# Login to ACR
az acr login --name yourcustomacr

# Tag and push image
docker tag customer-function-app:latest yourcustomacr.azurecr.io/customer-function-app:latest
docker push yourcustomacr.azurecr.io/customer-function-app:latest

# Create managed identity
az identity create \
  --resource-group rg-customer-api \
  --name customer-api-identity

# Get identity details
IDENTITY_ID=$(az identity show --resource-group rg-customer-api --name customer-api-identity --query id -o tsv)
IDENTITY_PRINCIPAL=$(az identity show --resource-group rg-customer-api --name customer-api-identity --query principalId -o tsv)

# Grant Cosmos DB access to the identity
COSMOS_ACCOUNT_ID=$(az cosmosdb show --name your-cosmos-account --resource-group your-cosmos-rg --query id -o tsv)

az cosmosdb sql role assignment create \
  --account-name your-cosmos-account \
  --resource-group your-cosmos-rg \
  --role-definition-name "Cosmos DB Built-in Data Contributor" \
  --principal-id $IDENTITY_PRINCIPAL \
  --scope $COSMOS_ACCOUNT_ID

# Create ACI with managed identity
az container create \
  --resource-group rg-customer-api \
  --name customer-function-aci \
  --image yourcustomacr.azurecr.io/customer-function-app:latest \
  --registry-login-server yourcustomacr.azurecr.io \
  --registry-username $(az acr credential show --name yourcustomacr --query username -o tsv) \
  --registry-password $(az acr credential show --name yourcustomacr --query passwords[0].value -o tsv) \
  --assign-identity $IDENTITY_ID \
  --dns-name-label customer-api-unique \
  --ports 80 \
  --environment-variables \
    COSMOS_ENDPOINT="https://your-cosmos-account.documents.azure.com:443/" \
    COSMOS_DATABASE="CustomerDB" \
    COSMOS_CONTAINER="Accounts" \
    FUNCTIONS_WORKER_RUNTIME="python" \
  --cpu 1 \
  --memory 1.5
```

### Option 2: Using Azure Portal

1. Go to Azure Portal → Container Instances
2. Click **Create**
3. Fill in:
   - **Image source**: Azure Container Registry
   - **Image**: `yourcustomacr.azurecr.io/customer-function-app:latest`
   - **OS type**: Linux
   - **Size**: 1 vCPU, 1.5 GB memory
4. Under **Networking**:
   - **DNS name label**: customer-api-unique
   - **Ports**: 80
5. Under **Advanced**:
   - **Identity**: Enable and assign managed identity
   - **Environment variables**: Add COSMOS_ENDPOINT, COSMOS_DATABASE, COSMOS_CONTAINER

## Deploy to Azure Kubernetes Service (AKS)

```bash
# Create AKS cluster with managed identity enabled
az aks create \
  --resource-group rg-customer-api \
  --name customer-aks \
  --node-count 2 \
  --enable-managed-identity \
  --attach-acr yourcustomacr \
  --generate-ssh-keys

# Get AKS credentials
az aks get-credentials --resource-group rg-customer-api --name customer-aks

# Create Kubernetes deployment
kubectl apply -f k8s-deployment.yaml

# Expose as service
kubectl expose deployment customer-function-app --type=LoadBalancer --port=80
```

## Monitoring

### View Logs

```bash
# Docker Compose
docker-compose logs -f function-app

# Docker
docker logs -f customer-function-app

# Azure Container Instances
az container logs --resource-group rg-customer-api --name customer-function-aci --follow
```

### Health Check

The container includes a health check endpoint:

```bash
curl http://localhost:8080/api/health
```

Response:
```json
{
  "success": true,
  "message": "Function App is healthy",
  "timestamp": "2025-11-11T10:30:00.000Z"
}
```

## Troubleshooting

### Container won't start

Check logs for errors:
```bash
docker logs customer-function-app
```

### Cosmos DB authentication fails

1. Verify `COSMOS_ENDPOINT` is correct
2. Check managed identity has proper role assignment
3. For local development, ensure `az login` is successful

### Port already in use

Change the host port in docker-compose.yml:
```yaml
ports:
  - "9090:80"  # Use port 9090 instead
```

## Cleanup

```bash
# Stop and remove containers
docker-compose down

# Remove image
docker rmi customer-function-app:latest

# Azure resources
az container delete --resource-group rg-customer-api --name customer-function-aci --yes
az group delete --name rg-customer-api --yes
```

## Best Practices

1. **Use multi-stage builds** for smaller images (optional optimization)
2. **Enable Application Insights** for production monitoring
3. **Use secrets management** (Azure Key Vault) for sensitive data
4. **Implement rate limiting** for production APIs
5. **Enable CORS** if accessed from web browsers
6. **Use API versioning** for backward compatibility

## Next Steps

- Review the OpenAPI specification: `openapi.yaml`
- Set up CI/CD pipeline with GitHub Actions or Azure DevOps
- Configure Application Insights for monitoring
- Implement authentication (Azure AD B2C, API keys)
- Add caching layer (Azure Redis Cache)

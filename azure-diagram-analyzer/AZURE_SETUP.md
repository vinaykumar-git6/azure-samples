# Azure Setup Guide

This guide will help you set up the required Azure resources for the Azure Architecture Diagram Analyzer.

## Prerequisites

- Azure subscription
- Azure CLI installed and logged in
- Permissions to create resources in Azure

## Step 1: Set Variables

```bash
# Set your variables
RESOURCE_GROUP="diagram-analyzer-rg"
LOCATION="eastus"
STORAGE_ACCOUNT="diagramstorage$(date +%s)"
CONTAINER_NAME="architecture-diagrams"
VISION_ACCOUNT="diagram-vision-$(date +%s)"
```

## Step 2: Create Resource Group

```bash
az group create \
  --name $RESOURCE_GROUP \
  --location $LOCATION
```

## Step 3: Create Storage Account

```bash
# Create storage account
az storage account create \
  --name $STORAGE_ACCOUNT \
  --resource-group $RESOURCE_GROUP \
  --location $LOCATION \
  --sku Standard_LRS \
  --kind StorageV2

# Get connection string
STORAGE_CONNECTION_STRING=$(az storage account show-connection-string \
  --name $STORAGE_ACCOUNT \
  --resource-group $RESOURCE_GROUP \
  --query connectionString \
  --output tsv)

echo "Storage Connection String: $STORAGE_CONNECTION_STRING"

# Create container
az storage container create \
  --name $CONTAINER_NAME \
  --connection-string "$STORAGE_CONNECTION_STRING"
```

## Step 4: Create Computer Vision Service

```bash
# Create Computer Vision resource
az cognitiveservices account create \
  --name $VISION_ACCOUNT \
  --resource-group $RESOURCE_GROUP \
  --kind ComputerVision \
  --sku S1 \
  --location $LOCATION \
  --yes

# Get endpoint
VISION_ENDPOINT=$(az cognitiveservices account show \
  --name $VISION_ACCOUNT \
  --resource-group $RESOURCE_GROUP \
  --query properties.endpoint \
  --output tsv)

echo "Vision Endpoint: $VISION_ENDPOINT"

# Get API key
VISION_KEY=$(az cognitiveservices account keys list \
  --name $VISION_ACCOUNT \
  --resource-group $RESOURCE_GROUP \
  --query key1 \
  --output tsv)

echo "Vision Key: $VISION_KEY"
```

## Step 5: Configure Environment Variables

Create a `.env` file in the project root:

```bash
cat > .env << EOF
# Azure Storage
AZURE_STORAGE_CONNECTION_STRING="$STORAGE_CONNECTION_STRING"
AZURE_STORAGE_CONTAINER_NAME="$CONTAINER_NAME"

# Azure Computer Vision
AZURE_COMPUTER_VISION_ENDPOINT="$VISION_ENDPOINT"
AZURE_COMPUTER_VISION_KEY="$VISION_KEY"

# Flask Configuration
FLASK_SECRET_KEY="$(openssl rand -hex 32)"
FLASK_ENV="development"
PORT="5000"
EOF

echo ".env file created successfully!"
```

## Step 6: Install Dependencies

```bash
# Create virtual environment
python -m venv venv

# Activate virtual environment
# On Windows:
.\venv\Scripts\activate
# On Linux/Mac:
source venv/bin/activate

# Install dependencies
pip install -r requirements.txt
```

## Step 7: Run the Application

```bash
# Development mode
python app.py

# Or with Gunicorn (production)
gunicorn --bind 0.0.0.0:5000 --workers 4 app:app
```

The application will be available at http://localhost:5000

## Step 8: Deploy to Azure (Optional)

### Option A: Deploy to Azure App Service

```bash
# Create App Service Plan
az appservice plan create \
  --name diagram-analyzer-plan \
  --resource-group $RESOURCE_GROUP \
  --location $LOCATION \
  --sku B1 \
  --is-linux

# Create Web App
az webapp create \
  --name diagram-analyzer-app-$(date +%s) \
  --resource-group $RESOURCE_GROUP \
  --plan diagram-analyzer-plan \
  --runtime "PYTHON:3.11"

# Configure environment variables
az webapp config appsettings set \
  --name diagram-analyzer-app \
  --resource-group $RESOURCE_GROUP \
  --settings \
    AZURE_STORAGE_CONNECTION_STRING="$STORAGE_CONNECTION_STRING" \
    AZURE_STORAGE_CONTAINER_NAME="$CONTAINER_NAME" \
    AZURE_COMPUTER_VISION_ENDPOINT="$VISION_ENDPOINT" \
    AZURE_COMPUTER_VISION_KEY="$VISION_KEY" \
    FLASK_SECRET_KEY="$(openssl rand -hex 32)"

# Deploy code
az webapp up \
  --name diagram-analyzer-app \
  --resource-group $RESOURCE_GROUP
```

### Option B: Deploy to AKS

```bash
# Build and push Docker image to ACR
az acr create \
  --name diagramanalyzeracr \
  --resource-group $RESOURCE_GROUP \
  --sku Basic

az acr build \
  --registry diagramanalyzeracr \
  --image diagram-analyzer:latest \
  .

# Create AKS cluster (or use existing)
az aks create \
  --name diagram-analyzer-aks \
  --resource-group $RESOURCE_GROUP \
  --node-count 2 \
  --attach-acr diagramanalyzeracr

# Get AKS credentials
az aks get-credentials \
  --name diagram-analyzer-aks \
  --resource-group $RESOURCE_GROUP

# Create Kubernetes secret for environment variables
kubectl create secret generic diagram-analyzer-secrets \
  --from-literal=AZURE_STORAGE_CONNECTION_STRING="$STORAGE_CONNECTION_STRING" \
  --from-literal=AZURE_COMPUTER_VISION_KEY="$VISION_KEY"

# Apply Kubernetes manifests (you'll need to create these)
kubectl apply -f k8s/
```

## Cleanup Resources

When you're done, delete the resource group to avoid charges:

```bash
az group delete --name $RESOURCE_GROUP --yes --no-wait
```

## Troubleshooting

### Issue: Computer Vision API returns 401 Unauthorized
- Verify the API key is correct
- Check that the endpoint URL is correct
- Ensure the Computer Vision resource is in the same region

### Issue: Storage upload fails
- Verify the connection string is correct
- Check that the container exists
- Ensure network connectivity to Azure Storage

### Issue: Application crashes on startup
- Check all environment variables are set
- Verify Python dependencies are installed
- Check logs for specific error messages

## Security Best Practices

1. **Never commit `.env` files** - Use `.env.template` for reference
2. **Use Managed Identity** when deploying to Azure (instead of connection strings)
3. **Enable HTTPS** for production deployments
4. **Implement authentication** for the web interface
5. **Use Azure Key Vault** for storing secrets in production
6. **Enable CORS** only for trusted domains
7. **Implement rate limiting** to prevent abuse
8. **Monitor and log** all API calls

## Cost Optimization

- Use **Azure Storage Account** Standard tier for development
- Use **Computer Vision** S1 tier or consider F0 (free) tier for testing
- Consider **Azure Functions** consumption plan for serverless deployment
- Use **Azure CDN** for serving static content at scale
- Implement **caching** for frequently accessed results

## Next Steps

1. Set up CI/CD pipeline with Azure DevOps or GitHub Actions
2. Configure Application Insights for monitoring
3. Implement user authentication with Azure AD
4. Add batch processing capabilities
5. Create Azure Function for event-driven processing
6. Set up Azure Monitor alerts for errors

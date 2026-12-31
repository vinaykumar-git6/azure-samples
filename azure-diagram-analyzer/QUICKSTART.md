# Quick Start Guide

This guide will help you get started with the Azure Architecture Diagram Analyzer.

## Prerequisites

Before you begin, ensure you have:
- Python 3.11 or higher installed
- An Azure subscription
- Azure CLI installed (optional, for automated setup)

## Quick Setup (5 minutes)

### Step 1: Clone or Download the Project

```bash
cd azure-diagram-analyzer
```

### Step 2: Create Azure Resources

You have two options:

#### Option A: Automated Setup (Recommended)

Follow the [Azure Setup Guide](AZURE_SETUP.md) for complete automated setup with Azure CLI.

#### Option B: Manual Setup via Azure Portal

1. **Create Storage Account:**
   - Go to Azure Portal → Storage Accounts → Create
   - Note the connection string from "Access keys"

2. **Create Computer Vision Service:**
   - Go to Azure Portal → Cognitive Services → Computer Vision → Create
   - Select pricing tier (S1 recommended, F0 for free tier)
   - Note the endpoint and key

### Step 3: Configure Environment

```bash
# Copy template
cp .env.template .env

# Edit .env with your Azure credentials
# Use your favorite text editor to update:
# - AZURE_STORAGE_CONNECTION_STRING
# - AZURE_COMPUTER_VISION_ENDPOINT
# - AZURE_COMPUTER_VISION_KEY
```

### Step 4: Install Dependencies

```bash
# Create virtual environment
python -m venv venv

# Activate it
# Windows:
.\venv\Scripts\activate
# Linux/Mac:
source venv/bin/activate

# Install packages
pip install -r requirements.txt
```

### Step 5: Run the Application

```bash
# Development mode
python app.py
```

Open your browser to http://localhost:5000

## Using the Application

### 1. Upload a Diagram

- **Drag and drop** your diagram onto the upload zone, OR
- Click **"Browse Files"** to select a diagram
- Supported formats: PNG, JPG, JPEG, GIF, BMP, SVG, WebP
- Maximum size: 16 MB

### 2. Analyze

- Click **"Analyze Diagram"** button
- Watch the real-time progress:
  - 📤 Uploading to Azure Storage
  - 🔍 Analyzing with Computer Vision
  - 📝 Generating Microsoft Agent JSON
  - ✅ Completed

### 3. Review Results

The results page shows:
- **Services Detected** - Number of Azure services found
- **Connections** - Identified relationships between services
- **Confidence Score** - Overall quality of the analysis
- **Service List** - Detailed list of all detected services with types
- **JSON Preview** - Full Microsoft Agent-compatible JSON output

### 4. Download Results

Click **"📥 Download JSON"** to save the analysis results to your computer.

### 5. Analyze Another

Click **"🔄 Analyze Another Diagram"** to start over.

## Sample Diagrams to Test

You can test the application with Azure architecture diagrams from:
- [Azure Architecture Center](https://learn.microsoft.com/azure/architecture/browse/)
- Your own Azure architecture documentation
- Sample diagrams created with tools like Draw.io, Visio, or PowerPoint

## Understanding the Output

The generated JSON includes:

```json
{
  "metadata": {
    "job_id": "unique-id",
    "filename": "original-filename.png",
    "analysis_timestamp": "2024-01-15T10:30:00Z",
    "confidence_score": 0.85
  },
  "diagram_info": {
    "caption": "Architecture Diagram description",
    "detected_text_blocks": 25,
    "detected_objects": 15
  },
  "azure_architecture": {
    "services": [
      {
        "id": "service_1",
        "name": "Azure App Service",
        "type": "Compute",
        "confidence": 0.92
      }
    ],
    "connections": [
      {
        "source": "service_1",
        "target": "service_2",
        "type": "dependency"
      }
    ]
  }
}
```

### Key Fields:

- **metadata**: Job information and overall confidence
- **diagram_info**: Summary of visual analysis
- **azure_architecture.services**: List of detected Azure services
- **azure_architecture.connections**: Relationships between services

## Troubleshooting

### Application won't start

**Error: "Missing environment variables"**
- Check that your `.env` file exists and contains all required variables
- Verify the values are not empty

**Error: "Port 5000 already in use"**
- Change the port in `.env`: `PORT=8000`
- Or stop the process using port 5000

### Upload fails

**Error: "File too large"**
- Maximum file size is 16 MB
- Try compressing your image or reducing resolution

**Error: "Invalid file type"**
- Only image files are supported
- Convert PDFs to images before uploading

### Analysis fails

**Error: "Azure Storage connection failed"**
- Verify your `AZURE_STORAGE_CONNECTION_STRING` is correct
- Check network connectivity to Azure
- Ensure the storage container exists

**Error: "Computer Vision API error"**
- Verify your `AZURE_COMPUTER_VISION_ENDPOINT` and `KEY` are correct
- Check you haven't exceeded API rate limits
- Ensure your Azure subscription is active

### No services detected

**Possible causes:**
- Diagram text is too small or blurry - try higher resolution
- Services use custom icons not recognized
- Text labels don't match Azure service names
- **Solution**: Ensure diagram text clearly indicates Azure service names

## Performance Tips

### For Best Results:

1. **High-quality images**: Use clear, high-resolution diagrams
2. **Clear labels**: Ensure text is readable and uses standard Azure service names
3. **Standard icons**: Use official Azure icons when possible
4. **Clean backgrounds**: Minimize visual noise
5. **Good contrast**: Ensure text stands out from background

### Expected Processing Times:

- Small diagrams (< 1 MB): 10-20 seconds
- Medium diagrams (1-5 MB): 20-40 seconds
- Large diagrams (5-16 MB): 40-60 seconds

## Production Deployment

For production use:

1. **Enable HTTPS** - Never use HTTP in production
2. **Add authentication** - Implement Azure AD or similar
3. **Use managed identity** - Avoid storing connection strings
4. **Enable monitoring** - Set up Application Insights
5. **Configure auto-scaling** - Handle variable load
6. **Set up backups** - Protect analysis results
7. **Implement rate limiting** - Prevent abuse

See [Azure Setup Guide](AZURE_SETUP.md) for deployment instructions.

## API Usage (for Developers)

### Health Check

```bash
curl http://localhost:5000/health
```

### Upload and Analyze

```bash
curl -X POST -F "file=@diagram.png" http://localhost:5000/upload
# Returns: {"job_id": "abc-123"}
```

### Check Status

```bash
curl http://localhost:5000/status/abc-123
# Returns: {"status": "completed", "progress": 100}
```

### Get Results

```bash
curl http://localhost:5000/result/abc-123
# Returns: {full JSON output}
```

### Download JSON

```bash
curl http://localhost:5000/download/abc-123 -o result.json
```

## Next Steps

- Deploy to Azure App Service or AKS (see [AZURE_SETUP.md](AZURE_SETUP.md))
- Integrate with CI/CD pipelines
- Build automation workflows using the JSON output
- Extend service detection with custom keywords
- Add support for additional cloud providers

## Getting Help

- Check the [Azure Setup Guide](AZURE_SETUP.md) for deployment help
- Review [README.md](README.md) for technical details
- Check Azure service health if APIs are failing
- Verify your Azure subscription has sufficient quota

## Cost Estimates

Typical usage costs (approximate, may vary by region):

- **Storage Account**: $0.01 - $0.05 per GB/month
- **Computer Vision**: $1.00 per 1,000 transactions (S1 tier)
- **App Service**: $13 - $75/month (B1-P1 tiers)
- **Total for development**: < $20/month with moderate usage
- **Total for production**: $50 - $200/month depending on scale

Use the free tiers for testing:
- Computer Vision: F0 tier (20 calls/minute, 5,000/month)
- App Service: F1 tier (limited to 60 minutes/day)

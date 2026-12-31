# Azure Architecture Diagram Analyzer

A Python-based web application for analyzing Azure architecture diagrams using Azure AI Vision and storing results in Azure Storage.

## Features

- 🖼️ Modern web UI for uploading Azure architecture diagrams
- ☁️ Automatic upload to Azure Blob Storage
- 🤖 AI-powered extraction of Azure services using Azure Computer Vision
- 📊 JSON output compatible with Microsoft Agent framework
- 🔄 Event-driven architecture using Azure Storage triggers

## Architecture

```
User → Web UI → Flask App → Azure Blob Storage → Event Grid → Azure Function → Computer Vision → JSON Output
```

## Prerequisites

- Python 3.11+
- Azure subscription
- Azure Storage Account
- Azure Computer Vision service
- Azure Event Grid (optional for automatic processing)

## Setup

1. Install dependencies:
```bash
pip install -r requirements.txt
```

2. Configure environment variables in `.env`:
```
AZURE_STORAGE_CONNECTION_STRING=<your-connection-string>
AZURE_STORAGE_CONTAINER_NAME=architecture-diagrams
AZURE_COMPUTER_VISION_ENDPOINT=<your-endpoint>
AZURE_COMPUTER_VISION_KEY=<your-key>
FLASK_SECRET_KEY=<random-secret-key>
```

3. Run the application:
```bash
python app.py
```

4. Access the web UI at `http://localhost:5000`

## Project Structure

```
azure-diagram-analyzer/
├── app.py                      # Main Flask application
├── requirements.txt            # Python dependencies
├── .env                        # Environment configuration
├── static/
│   ├── css/
│   │   └── style.css          # Custom styles
│   └── js/
│       └── app.js             # Frontend logic
├── templates/
│   └── index.html             # Upload UI template
├── services/
│   ├── __init__.py
│   ├── storage_service.py     # Azure Blob Storage operations
│   ├── vision_service.py      # Azure Computer Vision integration
│   └── json_generator.py      # Microsoft Agent JSON generator
└── models/
    └── azure_service_mapping.py  # Azure service icons/keywords mapping
```

## Usage

1. Open the web application in your browser
2. Click "Choose File" and select your Azure architecture diagram
3. Click "Analyze Diagram" to upload and process
4. Wait for the AI analysis to complete
5. Download the generated JSON output

## API Endpoints

- `GET /` - Main upload page
- `POST /upload` - Upload diagram and trigger analysis
- `GET /status/<job_id>` - Check analysis status
- `GET /result/<job_id>` - Get JSON analysis result

## Output Format

The generated JSON follows the Microsoft Agent framework schema:

```json
{
  "diagram_id": "unique-id",
  "timestamp": "2025-11-24T12:00:00Z",
  "detected_services": [
    {
      "service_name": "Azure App Service",
      "service_type": "compute",
      "confidence": 0.95,
      "location": {"x": 100, "y": 200}
    }
  ],
  "connections": [
    {
      "source": "App Service",
      "target": "SQL Database",
      "type": "data_flow"
    }
  ],
  "metadata": {
    "total_services": 5,
    "diagram_type": "web_application"
  }
}
```

## License

MIT

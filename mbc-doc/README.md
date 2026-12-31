# mbc-doc

Extract structured JSON from MBC licensing contracts using **Azure Document Intelligence** (OCR + layout) and **Azure OpenAI** (GPT-4o vision agent).

## Architecture

```
Document (PDF/image)
       │
       ▼
Azure Document Intelligence  ──►  OCR text (Markdown) + page images
       │
       ▼
Azure OpenAI GPT-4o (multimodal)
   System prompt + schema + text + images
       │
       ▼
Structured JSON report  ──►  ./output/<filename>_report.json
```

## Project Structure

```
mbc-doc/
├── main.py                        # CLI entry point & orchestrator
├── config.py                      # Centralised settings from .env
├── requirements.txt
├── .env.example                   # Copy to .env and fill values
├── services/
│   ├── document_intelligence.py   # Azure Document Intelligence client
│   └── agent_service.py           # Azure OpenAI agent with full system prompt
└── output/                        # Generated reports (auto-created)
```

## Setup

```bash
# 1. Create and activate virtual environment
python -m venv .venv
.venv\Scripts\activate          # Windows
# source .venv/bin/activate     # macOS/Linux

# 2. Install dependencies
pip install -r requirements.txt

# 3. Configure environment
copy .env.example .env
# Edit .env with your Azure resource endpoints and keys
```

## Required Azure Resources

| Resource | Purpose |
|---|---|
| Azure Document Intelligence | OCR text + layout extraction |
| Azure OpenAI (`gpt-4o` deployment) | Multimodal contract analysis |

## Usage

### Single document

```bash
# Local PDF
python main.py --input path/to/contract.pdf

# URL
python main.py --input https://example.com/contract.pdf

# Custom output directory
python main.py --input contract.pdf --output-dir ./reports
```

### Batch processing (all PDFs in a folder)

```bash
python main.py --input ./contracts/ --batch
```

## Output

Each run produces a JSON report in `./output/` following the MBC rights schema:

```json
{
  "contractSummary": { ... },
  "titles": [
    {
      "titleSummary": { ... },
      "linearRights": { "FTA": { ... }, "PTV": { ... } },
      "nonLinearRights": { "SVOD": { ... }, "AVOD": { ... }, ... },
      "additionalProperties": { "DMCS": { ... }, "antiPiracy": { ... }, ... }
    }
  ]
}
```

## Environment Variables

| Variable | Required | Description |
|---|---|---|
| `DOCUMENT_INTELLIGENCE_ENDPOINT` | Yes | DI resource endpoint |
| `DOCUMENT_INTELLIGENCE_KEY` | Yes | DI API key |
| `AZURE_OPENAI_ENDPOINT` | Yes | OpenAI resource endpoint |
| `AZURE_OPENAI_API_KEY` | Yes | OpenAI API key |
| `AZURE_OPENAI_DEPLOYMENT` | No | Deployment name (default: `gpt-4o`) |
| `AZURE_OPENAI_API_VERSION` | No | API version (default: `2024-12-01-preview`) |
| `OUTPUT_DIR` | No | Output folder (default: `./output`) |
| `LOG_LEVEL` | No | `DEBUG`/`INFO`/`WARNING` (default: `INFO`) |
| `MAX_TOKENS` | No | Max tokens for model response (default: `8192`) |
| `TEMPERATURE` | No | Model temperature (default: `0`) |

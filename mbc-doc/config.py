"""Centralised configuration loaded from environment / .env file."""
import os
from pathlib import Path
from dotenv import load_dotenv

load_dotenv()


class Config:
    # ── Document Intelligence ─────────────────────────────────
    DOC_INTELLIGENCE_ENDPOINT: str = os.environ["DOCUMENT_INTELLIGENCE_ENDPOINT"]
    DOC_INTELLIGENCE_KEY: str = os.environ["DOCUMENT_INTELLIGENCE_KEY"]

    # ── Azure OpenAI ──────────────────────────────────────────
    AZURE_OPENAI_ENDPOINT: str = os.environ["AZURE_OPENAI_ENDPOINT"]
    AZURE_OPENAI_API_KEY: str = os.environ["AZURE_OPENAI_API_KEY"]
    AZURE_OPENAI_DEPLOYMENT: str = os.getenv("AZURE_OPENAI_DEPLOYMENT", "gpt-4o")
    AZURE_OPENAI_API_VERSION: str = os.getenv("AZURE_OPENAI_API_VERSION", "2024-12-01-preview")

    # ── Output ────────────────────────────────────────────────
    OUTPUT_DIR: Path = Path(os.getenv("OUTPUT_DIR", "./output"))

    # ── Logging ───────────────────────────────────────────────
    LOG_LEVEL: str = os.getenv("LOG_LEVEL", "INFO")

    # ── Agent parameters ─────────────────────────────────────
    MAX_TOKENS: int = int(os.getenv("MAX_TOKENS", "8192"))
    TEMPERATURE: float = float(os.getenv("TEMPERATURE", "0"))


settings = Config()

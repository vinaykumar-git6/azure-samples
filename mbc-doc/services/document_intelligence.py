"""Azure Document Intelligence service.

Extracts:
  - Full markdown/text layout (OCR)
  - Per-page base-64 rendered images (for multimodal LLM input)

Uses the `prebuilt-layout` model which returns paragraphs, tables, key-value
pairs and output in Markdown format – ideal for contract analysis.
"""
from __future__ import annotations

import base64
import logging
from dataclasses import dataclass, field
from pathlib import Path

from azure.ai.documentintelligence import DocumentIntelligenceClient
from azure.ai.documentintelligence.models import (
    AnalyzeDocumentRequest,
    AnalyzeOutputOption,
    DocumentContentFormat,
)
from azure.core.credentials import AzureKeyCredential

from config import settings

logger = logging.getLogger(__name__)


@dataclass
class ExtractionResult:
    """Holds everything extracted from a document."""
    text_content: str = ""                   # Full markdown text from OCR
    page_images_b64: list[str] = field(default_factory=list)  # base-64 PNG per page
    page_count: int = 0
    source_file: str = ""


class DocumentIntelligenceService:
    """Wrapper around Azure Document Intelligence prebuilt-layout model."""

    def __init__(self) -> None:
        self._client = DocumentIntelligenceClient(
            endpoint=settings.DOC_INTELLIGENCE_ENDPOINT,
            credential=AzureKeyCredential(settings.DOC_INTELLIGENCE_KEY),
        )
        logger.info("DocumentIntelligenceClient initialised at %s", settings.DOC_INTELLIGENCE_ENDPOINT)

    # ── public ────────────────────────────────────────────────────────────────

    def analyse_file(self, file_path: str | Path) -> ExtractionResult:
        """Analyse a local PDF/image file and return text + page images."""
        file_path = Path(file_path)
        logger.info("Analysing document: %s", file_path.name)

        with open(file_path, "rb") as fh:
            raw_bytes = fh.read()

        result = self._run_analysis(raw_bytes)
        return self._build_result(result, source_file=file_path.name)

    def analyse_url(self, url: str) -> ExtractionResult:
        """Analyse a document at a publicly reachable URL."""
        logger.info("Analysing document URL: %s", url)
        poller = self._client.begin_analyze_document(
            model_id="prebuilt-layout",
            body=AnalyzeDocumentRequest(url_source=url),
            output_content_format=DocumentContentFormat.MARKDOWN,
            output=[AnalyzeOutputOption.FIGURES],
        )
        result = poller.result()
        return self._build_result(result, source_file=url)

    # ── private ───────────────────────────────────────────────────────────────

    def _run_analysis(self, raw_bytes: bytes):
        """Submit bytes for analysis and wait for the result."""
        poller = self._client.begin_analyze_document(
            model_id="prebuilt-layout",
            body=raw_bytes,
            content_type="application/octet-stream",
            output_content_format=DocumentContentFormat.MARKDOWN,
            output=[AnalyzeOutputOption.FIGURES],
        )
        return poller.result()

    def _build_result(self, result, source_file: str) -> ExtractionResult:
        """Convert raw SDK result into ExtractionResult."""
        text_content = result.content or ""
        page_count = len(result.pages) if result.pages else 0

        # Extract per-page images if available (figures output)
        page_images_b64: list[str] = []
        if hasattr(result, "figures") and result.figures:
            for figure in result.figures:
                try:
                    img_data = self._client.get_analyze_result_figure(
                        model_id="prebuilt-layout",
                        result_id=result.model_id,   # result id carried in result
                        figure_id=figure.id,
                    )
                    b64 = base64.b64encode(img_data).decode("utf-8")
                    page_images_b64.append(b64)
                except Exception as exc:
                    logger.warning("Could not retrieve figure %s: %s", figure.id, exc)
        else:
            logger.debug("No figures extracted from document (figures output not available).")

        logger.info(
            "Extraction complete – pages: %d, text chars: %d, images: %d",
            page_count, len(text_content), len(page_images_b64),
        )
        return ExtractionResult(
            text_content=text_content,
            page_images_b64=page_images_b64,
            page_count=page_count,
            source_file=source_file,
        )

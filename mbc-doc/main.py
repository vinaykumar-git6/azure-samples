"""mbc-doc – Document Intelligence + AI Agent pipeline.

Usage:
    python main.py --input path/to/contract.pdf
    python main.py --input https://example.com/contract.pdf
    python main.py --input ./docs/ --batch          # process all PDFs in a folder

Output:
    JSON report saved to ./output/<filename>.json
"""
from __future__ import annotations

import argparse
import json
import logging
import sys
import time
from pathlib import Path

from config import settings
from services.document_intelligence import DocumentIntelligenceService
from services.agent_service import AgentService

# ── Logging setup ─────────────────────────────────────────────────────────────
logging.basicConfig(
    level=getattr(logging, settings.LOG_LEVEL, logging.INFO),
    format="%(asctime)s  %(levelname)-8s  %(name)s – %(message)s",
    datefmt="%Y-%m-%d %H:%M:%S",
)
logger = logging.getLogger("mbc-doc")


# ── Core pipeline ─────────────────────────────────────────────────────────────

def process_document(
    input_path: str,
    doc_service: DocumentIntelligenceService,
    agent_service: AgentService,
    output_dir: Path,
) -> Path:
    """Run the full pipeline for a single document and return the output path."""
    t0 = time.perf_counter()

    # ── Step 1: Extract with Document Intelligence ────────────────────────────
    logger.info("=" * 60)
    logger.info("STEP 1 – Document Intelligence extraction")
    logger.info("Input: %s", input_path)

    is_url = input_path.startswith("http://") or input_path.startswith("https://")
    if is_url:
        extraction = doc_service.analyse_url(input_path)
        stem = input_path.rstrip("/").split("/")[-1].split(".")[0] or "document"
    else:
        extraction = doc_service.analyse_file(input_path)
        stem = Path(input_path).stem

    logger.info(
        "Extracted %d chars of text across %d pages with %d images",
        len(extraction.text_content),
        extraction.page_count,
        len(extraction.page_images_b64),
    )

    # ── Step 2: Agent extraction ──────────────────────────────────────────────
    logger.info("STEP 2 – AI Agent JSON extraction")
    result_json = agent_service.extract(extraction)

    # ── Step 3: Save report ───────────────────────────────────────────────────
    logger.info("STEP 3 – Saving report")
    output_dir.mkdir(parents=True, exist_ok=True)
    output_path = output_dir / f"{stem}_report.json"

    with open(output_path, "w", encoding="utf-8") as fh:
        json.dump(result_json, fh, ensure_ascii=False, indent=2)

    elapsed = time.perf_counter() - t0
    logger.info("Report saved → %s  (%.1f s)", output_path, elapsed)
    logger.info("=" * 60)
    return output_path


# ── CLI ───────────────────────────────────────────────────────────────────────

def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="mbc-doc",
        description="Extract structured JSON from contracts using Azure Document Intelligence + Azure OpenAI.",
    )
    parser.add_argument(
        "--input", "-i",
        required=True,
        help="Path to a PDF/image file, a folder (with --batch), or a public URL.",
    )
    parser.add_argument(
        "--batch", "-b",
        action="store_true",
        default=False,
        help="Process all PDF/image files in the --input directory.",
    )
    parser.add_argument(
        "--output-dir", "-o",
        default=str(settings.OUTPUT_DIR),
        help=f"Directory to write JSON reports (default: {settings.OUTPUT_DIR}).",
    )
    return parser


def main() -> int:
    parser = build_parser()
    args = parser.parse_args()

    output_dir = Path(args.output_dir)
    doc_service = DocumentIntelligenceService()
    agent_service = AgentService()

    if args.batch:
        input_dir = Path(args.input)
        if not input_dir.is_dir():
            logger.error("--batch requires --input to be a directory. Got: %s", args.input)
            return 1

        extensions = {".pdf", ".png", ".jpg", ".jpeg", ".tiff", ".bmp"}
        files = [f for f in input_dir.iterdir() if f.suffix.lower() in extensions]

        if not files:
            logger.warning("No supported files found in %s", input_dir)
            return 0

        logger.info("Batch mode: processing %d file(s) in %s", len(files), input_dir)
        errors: list[str] = []
        for file in sorted(files):
            try:
                process_document(str(file), doc_service, agent_service, output_dir)
            except Exception as exc:
                logger.error("Failed to process %s: %s", file.name, exc)
                errors.append(file.name)

        if errors:
            logger.error("Batch completed with errors: %s", errors)
            return 1
        logger.info("Batch complete – all files processed successfully.")
        return 0

    else:
        try:
            out = process_document(args.input, doc_service, agent_service, output_dir)
            print(f"\nReport saved: {out}")
            return 0
        except Exception as exc:
            logger.error("Processing failed: %s", exc, exc_info=True)
            return 1


if __name__ == "__main__":
    sys.exit(main())

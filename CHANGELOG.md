# Changelog

## [Unreleased] - dev branch, 1.1.0-beta
- Several PDFs per docling process, so models are loaded once per batch. Batch size
  = ceil(PDFs of a type / (JOBS x BATCHES_PER_JOB)), capped at MAX_BATCH; PDFs spread
  over batches by page count. Log gains a `batch` column.

## [1.0.1] - 2026-12-04
- Parallelism sized on free CPUs (CPUs minus load average) and available RAM, for
  shared multi-user servers.
- docling runs with lower CPU priority (`NICE`, default 10).

## [1.0.0] - 2026-12-04
- First release: native/scan classification, docling conversion (no OCR for native
  PDFs; layout-aware tesseract OCR eng/ita/fra for scans), cleaning of symbols,
  watermarks and accents, reference lists split into `.bib.md`, `INDEX.md`.
- Automatic creation and activation of the `docling` conda environment.

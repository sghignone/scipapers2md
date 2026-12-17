# Changelog

## [1.0.6] - 2026-12-17
- Fixed default output folder `<pdf_folder>/scipapers2md/` instead of a new
  `scipapers2md_<host>_<date-time>/` per run: running again on the same folder converts
  only the new PDFs. Earlier runs are not moved; an explicit output folder works as before.
- The log gains `date` and `host` columns; logs from earlier versions get the new header.

## [1.0.5] - 2026-12-17
- Incremental runs: with an existing run as output folder, PDFs that already have
  `raw/<name>.md` or `clean/<name>.clean.md` are skipped, so new PDFs can be added to a
  folder and converted alone. `FORCE=1` reconverts everything; `ONLY` still reconverts
  the matching PDFs.
- `INDEX.md` is built from every article in `clean/`, so it stays complete when `raw/`
  has been deleted.

## [1.0.4] - 2026-12-08
- Default output folder simplified: runs are written to
  `<pdf_folder>/scipapers2md_<host>_<date-time>/` instead of
  `<pdf_folder>/scipapers_md/<host>_<date-time>/`. Existing runs are not moved;
  an explicit output folder, `ONLY` and `--postprocess` work as before.

## [1.0.3] - 2026-12-05
- Documentation only: README section "Options" listing every variable, including
  `ONLY` and `DRY_RUN`, with examples for converting a subset of PDFs.
- `CITATION.cff` gains an abstract, used by Zenodo as the record description.

## [1.0.2] - 2026-12-04
- Automatic parallelism counts ~2 x THREADS cores per docling process and is capped
  at `MAX_JOBS` (default 6). On a shared 192-CPU server, 4 parallel conversions gave
  31 s/paper (10 papers), the previous uncapped automatic setting 48 s/paper (65 papers).

## [1.0.1] - 2026-12-04
- Parallelism sized on free CPUs (CPUs minus load average) and available RAM, for
  shared multi-user servers.
- docling runs with lower CPU priority (`NICE`, default 10).

## [1.0.0] - 2026-12-04
- First release: native/scan classification, docling conversion (no OCR for native
  PDFs; layout-aware tesseract OCR eng/ita/fra for scans), cleaning of symbols,
  watermarks and accents, reference lists split into `.bib.md`, `INDEX.md`.
- Automatic creation and activation of the `docling` conda environment.

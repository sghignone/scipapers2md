# scipapers2md

[![Platform: Linux](https://img.shields.io/badge/platform-Linux-lightgrey?logo=linux&logoColor=white)](#requirements)
[![Bash](https://img.shields.io/badge/shell-Bash-4EAA25?logo=gnubash&logoColor=white)](scipapers2md_docling.sh)
[![conda-forge](https://img.shields.io/badge/install%20with-conda--forge-green?logo=anaconda)](#requirements)
[![Powered by docling](https://img.shields.io/badge/powered%20by-docling-blue)](https://github.com/docling-project/docling)
[![License: MIT](https://img.shields.io/github/license/sghignone/scipapers2md)](LICENSE)
[![Version](https://img.shields.io/github/v/release/sghignone/scipapers2md)](https://github.com/sghignone/scipapers2md/releases/latest)
[![Last commit](https://img.shields.io/github/last-commit/sghignone/scipapers2md)](https://github.com/sghignone/scipapers2md/commits/main)
[![DOI](https://zenodo.org/badge/DOI/10.5281/zenodo.24834255.svg)](https://doi.org/10.5281/zenodo.24834255)

Turn a collection of scientific-article PDFs into clean, compact Markdown that is cheap
to read, search and feed to a large language model.

`scipapers2md_docling.sh` is a single Bash script built on
[docling](https://github.com/docling-project/docling). For every PDF in a folder it:

1. **classifies** the article as born-digital (native text) or scanned, from the share
   of pages that are full-page images;
2. **converts** it with docling: native PDFs without OCR (exact text, numbers and
   symbols), scans with layout-aware tesseract OCR (English, Italian, French) so that
   two-column layouts are read in the right order; figures become placeholders;
3. **cleans** the Markdown: wrongly decoded symbols (minus sign, B+/B−), OCR slips
   such as "ef al.", detached accents in author names, download watermarks and
   publisher boilerplate;
4. **splits off the reference list** of each article into its own file;
5. **writes `INDEX.md`**: title, year, DOI, keywords, start of the abstract and token
   size of every article, to choose which papers to open.

![scipapers2md at a glance: classify, convert with docling, clean, split references, index](docs/scipapers2md_infographic.png)

## Requirements

- Linux (laptop, workstation or multi-user server), Bash.
- conda (Miniforge, Miniconda or Anaconda).

The script checks for a conda environment called `docling` and, if it is missing,
creates it:

```bash
conda create -y -n docling conda-forge::docling conda-forge::poppler \
                           conda-forge::tesseract conda-forge::tesserocr
```

The environment is activated for the run and deactivated at the end. The embedded
Python cleaning step runs with the environment's interpreter, never the system Python.

## Quick start

```bash
bash scipapers2md_docling.sh -h                         # full help
DRY_RUN=1 bash scipapers2md_docling.sh /path/to/pdfs    # check native/scan classification
bash scipapers2md_docling.sh /path/to/pdfs              # convert everything
```

Other modes:

```bash
# add new PDFs to an existing run: already converted PDFs are skipped
bash scipapers2md_docling.sh /path/to/pdfs /path/to/run

# (re)convert some PDFs into an existing run
ONLY='paper1.pdf,Smith2003*' bash scipapers2md_docling.sh /path/to/pdfs /path/to/run

# redo only cleaning, reference split and index on an existing run
bash scipapers2md_docling.sh --postprocess /path/to/run
```

## Output

Default: `<pdf_folder>/scipapers2md_<host>_<date-time>/`

| Path | Content |
|---|---|
| `raw/` | docling Markdown as produced (can be deleted once `clean/` is checked; `--postprocess` can then no longer re-clean those articles) |
| `clean/<article>.clean.md` | body text, cleaned, without references |
| `clean/<article>.bib.md` | the article's reference list |
| `clean/INDEX.md` | one entry per article |
| `scipapers2md_log.tsv` | native/scan, image-page ratio, seconds and status per PDF |

## Parallelism and shared machines

The number of parallel conversions is computed from the CPUs and RAM that are free when
the run starts (CPUs minus the current load average, `MemAvailable`), counting about
2 × `THREADS` cores per conversion and capped at `MAX_JOBS` (default 6): in benchmarks
on a 192-CPU shared server, more parallel conversions made each one slower without
increasing throughput. docling runs with lower CPU priority (`NICE`, default 10), so the
script can be used on multi-user servers without slowing down other users. All defaults can be overridden,
see [Options](#options).

## Options

Options are environment variables set in front of the command, e.g.
`JOBS=4 OCR_LANG=eng bash scipapers2md_docling.sh /path/to/pdfs`.

| Variable | Default | Meaning |
|---|---|---|
| `ONLY` | all PDFs | Convert only the PDFs whose file name matches one of these comma-separated patterns (shell wildcards `*` and `?`, case-sensitive), e.g. `ONLY='erab388.pdf,Smith2003*,1-s2.0-*'`. |
| `FORCE` | `0` | `1` = reconvert PDFs already converted in the run given as output folder. |
| `DRY_RUN` | `0` | `1` = only classify the PDFs as native or scan, convert nothing. |
| `JOBS` | automatic | Parallel conversions (see above). |
| `MAX_JOBS` | `6` | Upper limit for the automatic `JOBS`. |
| `THREADS` | `8` on ≥ 32 free CPUs, else `4` | Threads per conversion. |
| `GB_PER_JOB` | `4` | Estimated RAM per conversion, used to compute `JOBS`. |
| `SCAN_THRESHOLD` | `0.75` | Share of pages with a page-sized image above which a PDF is treated as a scan. |
| `OCR_LANG` | `eng,ita,fra` | Tesseract languages for scans (must be installed in the env). |
| `NICE` | `10` | CPU priority of docling (0 normal, 19 lowest). |
| `CONDA_ENV` | `docling` | Name of the conda environment to use or create. |

### Adding PDFs to an existing run

Give the run folder as second argument. PDFs that already have `raw/<name>.md` or
`clean/<name>.clean.md` are skipped, the new ones are converted, and `INDEX.md` is
rebuilt listing every article in `clean/` (also those whose `raw/` file was deleted).
Use `FORCE=1` to reconvert everything, e.g. after a docling update. A PDF replaced
by a different one with the same file name is skipped: reconvert it with `ONLY`.

```bash
bash scipapers2md_docling.sh /path/to/pdfs /path/to/run
```

### Converting a subset with `ONLY`

- **Into a new run**: give no output folder; only the matching PDFs are converted.
  ```bash
  ONLY='1-s2.0-*' bash scipapers2md_docling.sh /path/to/pdfs
  ```
- **Into an existing run** (e.g. to redo PDFs that failed or were misclassified): give
  the run folder as second argument. The matching PDFs are converted again, even if
  already done, into
  `raw/` (replacing their previous Markdown), their lines are appended to the log, and
  `clean/` and `INDEX.md` are rebuilt for the **whole** run.
  ```bash
  ONLY='erab388.pdf,1998_Migheli*' bash scipapers2md_docling.sh /path/to/pdfs /path/to/run
  ```
- **Check first** which files a pattern selects, without converting:
  ```bash
  DRY_RUN=1 ONLY='Smith2003*' bash scipapers2md_docling.sh /path/to/pdfs
  ```
- Quote the patterns (`'...'`), otherwise the shell expands `*` before the script sees it.

## Known limits

- Superscripts are flattened ("10 9" for 10⁹, "R 2" for R²).
- Figure captions may interrupt a sentence at column or page breaks.
- Large or rotated tables can end up in a single cell.
- OCR of scans can still misread digits and units: check numbers against the PDF.

## Versions

- `main`: stable releases (tagged `vX.Y.Z`, archived on Zenodo with a DOI).
- `dev`: development version (currently 1.1-beta: several PDFs per docling process).

See [CHANGELOG.md](CHANGELOG.md).

## Citation

If you use this script, please cite it using the metadata in
[CITATION.cff](CITATION.cff) (GitHub shows a "Cite this repository" button).

## License

See [LICENSE](LICENSE).

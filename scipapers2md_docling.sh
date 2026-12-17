#!/usr/bin/env bash
# scipapers2md_docling.sh - turn a collection of scientific-article PDFs into clean,
# compact Markdown that is cheap to read, search and feed to an LLM.
#
# What it does, for every PDF in a folder:
#   1. Classifies it as a born-digital article (native text) or a scanned one
#      (old papers, photocopies, book chapters), by the share of pages that are images.
#   2. Converts it with docling: native PDFs without OCR (exact text, numbers, symbols);
#      scans with layout-aware tesseract OCR in English, Italian and French, so that
#      two-column layouts are read in the right order. Figures become placeholders.
#   3. Cleans the Markdown: fixes symbols that some publishers' fonts decode wrongly
#      (minus sign, B+/B-), OCR slips such as "ef al.", detached accents in author
#      names, and removes download watermarks and publisher boilerplate.
#   4. Moves the reference list of each article into its own file, so the body text
#      can be read without paying for the bibliography.
#   5. Writes INDEX.md: title, year, DOI, keywords, start of the abstract and token
#      size of every article, to choose which papers to open.
#
# Usage (from any folder):
#   scipapers2md_docling.sh <pdf_folder> [output_folder]  # run again to add new PDFs
#   DRY_RUN=1 scipapers2md_docling.sh <pdf_folder>     # only show native/scan classification
#   ONLY='paper1.pdf,Smith2003*' scipapers2md_docling.sh <pdf_folder>
#                                                      # (re)convert some PDFs
#   scipapers2md_docling.sh --postprocess <output>     # redo only steps 3-5 on <output>/raw
#
# Output (default <pdf_folder>/scipapers2md):
#   raw/       docling Markdown as produced (can be deleted once clean/ is checked;
#              --postprocess can then no longer re-clean those articles)
#   clean/     <article>.clean.md   body text, cleaned, without references
#              <article>.bib.md     the article's reference list
#              INDEX.md             one entry per article
#   scipapers2md_log.tsv   native/scan, image-page ratio, seconds, status, date and
#                          host of every conversion
#
# Known limits: superscripts are flattened ("10 9" for 10^9, "R 2" for R^2); figure
# captions may interrupt a sentence; large or rotated tables can end up in one cell;
# OCR of scans can still misread digits and units - check numbers against the PDF.
#
# Requirements and setup:
#   - conda (Miniforge, Miniconda or Anaconda) installed.
#   - A conda env with docling, poppler and tesseract. The script checks that the env
#     exists and, if it is missing, creates it automatically with:
#       conda create -y -n docling conda-forge::docling conda-forge::poppler \
#                                  conda-forge::tesseract conda-forge::tesserocr
#     (to create it by hand, run the same command without -y).
#   - The env is activated for the run and deactivated at the end; the embedded Python
#     cleaning step runs with the env's interpreter, never the system Python.
#   - Parallelism is derived from the machine's CPUs and RAM.
#
# Optional variables:
#   CONDA_ENV       conda environment name                       (default docling)
#   JOBS            parallel conversions                          (default: automatic)
#   MAX_JOBS        upper limit for the automatic JOBS            (default 6)
#   THREADS         threads per conversion
#   GB_PER_JOB      estimated RAM per conversion                  (default 4)
#   SCAN_THRESHOLD  share of pages carrying a page-sized image
#                   above which a PDF is treated as a scan        (default 0.75)
#   OCR_LANG        tesseract languages for scans                 (default eng,ita,fra)
#   NICE            CPU priority of docling (0 normal, 19 lowest)  (default 10)
#   ONLY            comma-separated file-name patterns to convert (default: all PDFs);
#                   matching PDFs are converted even if already done
#   FORCE           1 = reconvert PDFs already converted in the run   (default 0)
#
# Incremental runs: PDFs that already have raw/<name>.md or clean/<name>.clean.md
# in the output folder are skipped, so running again on the same folder converts
# only the new PDFs; INDEX.md always lists every article in clean/.
#
# JOBS is computed from the CPUs and RAM free at start-up (CPUs minus the current
# load average, MemAvailable), counting about 2 x THREADS cores per conversion and
# capped at MAX_JOBS: more parallel conversions make each one slower without
# increasing throughput. docling runs with lower priority (NICE) so that other
# users' jobs on shared machines are not slowed down.

VERSION="1.0.6"

# Re-run with bash when started as "sh script" (dash on Ubuntu).
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"

set -uo pipefail

usage() { sed -n '2,65p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }
[ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ] && usage 0
[ "${1:-}" = "--version" ] && { echo "scipapers2md_docling.sh $VERSION"; exit 0; }
T0=$(date +%s)
[ $# -ge 1 ] || { echo "Error: give the folder containing the PDFs." >&2; echo >&2; usage 1; }

POSTPROCESS_ONLY=0
if [ "$1" = "--postprocess" ]; then
  POSTPROCESS_ONLY=1
  RUN_DIR="$(cd "${2:-}" 2>/dev/null && pwd)" || { echo "Run folder not found: ${2:-}" >&2; exit 1; }
else
  IN_DIR="$(cd "$1" 2>/dev/null && pwd)" || { echo "Folder not found: $1" >&2; exit 1; }
  OUT_DIR="${2:-$IN_DIR/scipapers2md}"
fi
CONDA_ENV="${CONDA_ENV:-docling}"
SCAN_THRESHOLD="${SCAN_THRESHOLD:-0.75}"
OCR_LANG="${OCR_LANG:-eng,ita,fra}"
DRY_RUN="${DRY_RUN:-0}"
GB_PER_JOB="${GB_PER_JOB:-4}"
MAX_JOBS="${MAX_JOBS:-6}"
ONLY="${ONLY:-}"
FORCE="${FORCE:-0}"

# --- conda environment ------------------------------------------------------
# conda is not initialised inside scripts: source conda.sh from the installation found.
CONDA_SH=""
for base in "${CONDA_EXE:+$(dirname "$(dirname "$CONDA_EXE")")}" \
            "$(command -v conda >/dev/null 2>&1 && conda info --base 2>/dev/null)" \
            "$HOME/miniforge3" "$HOME/mambaforge" "$HOME/miniconda3" "$HOME/anaconda3" /opt/conda; do
  [ -n "$base" ] && [ -f "$base/etc/profile.d/conda.sh" ] && { CONDA_SH="$base/etc/profile.d/conda.sh"; break; }
done
[ -n "$CONDA_SH" ] || { echo "conda not found (looked in ~/miniforge3, ~/miniconda3, ~/anaconda3, /opt/conda)" >&2; exit 1; }
# shellcheck disable=SC1090
source "$CONDA_SH"

# Check that the env exists; create it if it is missing.
if ! conda env list | awk '!/^#/ {print $1}' | grep -qx "$CONDA_ENV"; then
  echo "conda env '$CONDA_ENV' not found: creating it (large download, may take several minutes)..."
  conda create -y -n "$CONDA_ENV" conda-forge::docling conda-forge::poppler \
                                   conda-forge::tesseract conda-forge::tesserocr \
    || { echo "Could not create conda env '$CONDA_ENV'" >&2; exit 1; }
fi
conda activate "$CONDA_ENV" || { echo "Cannot activate conda env '$CONDA_ENV'" >&2; exit 1; }
trap 'conda deactivate 2>/dev/null' EXIT

# --- cleaning, bibliography split and index (Python, run with the env's interpreter) --
run_postprocess() {   # $1 = raw folder, $2 = clean folder
python - "$1" "$2" <<'PYTHON'
#!/usr/bin/env python3
"""Clean docling Markdown output, split off bibliographies and build an index.

Called by scipapers2md_docling.sh as: python - <raw_md_dir> <clean_dir>

For every <name>.md in raw_md_dir it writes, in clean_dir (default: <raw_md_dir>/../clean):
    <name>.clean.md  cleaned body text, references removed
    <name>.bib.md    the references section(s), if any were found
and a single INDEX.md listing title, year, DOI, keywords, a short abstract
snippet and the token size of every paper, so a reader can pick files
without opening them all.

Raw files are never modified.
"""
import re
import sys
import unicodedata
from pathlib import Path

# --- cleaning rules -----------------------------------------------------------

# Publisher watermarks / boilerplate that docling pastes into the text flow.
WATERMARKS = [
    # Wiley: "14622920, 2020, 1, Downloaded from https://... by X on [09/01/2026]. See the Terms ... License"
    re.compile(r"\d{7}[\dXx], \d{4}, \d+, Downloaded from \S+ by .*? on \[\d\d/\d\d/\d{4}\]\. "
               r"See the Terms and Conditions \(\S+\) on Wiley Online Library for rules of use; "
               r"OA articles are governed by the applicable Creative Commons License ?"),
    # OUP / T&F style single lines
    re.compile(r"(?m)^.{0,40}Downloaded from https?://\S+ by .{0,80}?\d{4}\s*$"),
    re.compile(r"(?m)^Downloaded by \[.*?\] at .{0,40}\d{4}\s*$"),
]
BOILERPLATE_PARAS = [
    re.compile(r"^This article may be used for research, teaching,? and private study purposes"),
    re.compile(r"^The publisher does not give any warranty express or implied"),
    re.compile(r"^\[?Full terms and conditions of use"),
    re.compile(r"^## PLEASE SCROLL DOWN FOR ARTICLE"),
]

# Spacing diacritics that some PDFs emit as separate glyphs, mapped to combining marks.
SPACING_TO_COMBINING = {"´": "́", "`": "̀", "¨": "̈", "˜": "̃",
                        "ˆ": "̂", "ˇ": "̌", "˚": "̊", "¸": "̧"}
ACCENT_RE = re.compile(r"(\w?) ?([´`¨˜ˆˇ˚¸]) ?(\w?)")


def _compose(base, mark):
    if base == "ı":  # dotless i from the PDF -> normal i before composing
        base = "i"
    c = unicodedata.normalize("NFC", base + mark)
    return c if len(c) == 1 else None


def fix_accents(text):
    """Join detached accents to the letter they belong to: 'R´odena' -> 'Ródena',
    'Ste´phane' -> 'Stéphane', 'G ¨ottingen' -> 'Göttingen'."""
    def repl(m):
        before, acc, after = m.group(1), m.group(2), m.group(3)
        mark = SPACING_TO_COMBINING[acc]
        if after and (c := _compose(after, mark)):     # usually the accent precedes its letter
            return before + c
        if before and (c := _compose(before, mark)):
            return c + after
        return m.group(0)
    return ACCENT_RE.sub(repl, text)


def clean(text):
    for rx in WATERMARKS:
        text = rx.sub("", text)
    # Symbol-font glyphs decoded wrongly by docling in some publishers' PDFs.
    text = text.replace("�", "−")              # '�' is the minus sign (−80 °C, B−, m−2)
    text = re.sub(r"\bB ?þ", "B+", text)                 # 'B þ' = B+ (endobacteria-positive line)
    text = text.replace("þ", "+")
    # Frequent OCR misreadings of "et al."
    text = re.sub(r"\b(?:ef|e¢|el) al\b", "et al", text)
    text = re.sub(r"\betal\.", "et al.", text)
    text = fix_accents(text)
    paras = [p for p in text.split("\n\n")
             if not any(rx.match(p.strip()) for rx in BOILERPLATE_PARAS)]
    text = "\n\n".join(paras)
    return re.sub(r"\n{3,}", "\n\n", text).strip() + "\n"


# --- bibliography split -------------------------------------------------------

REF_HEADING = re.compile(
    r"^#{1,6}\s*(references?( cited)?|literature cited|bibliography|r ?e ?f ?e ?r ?e ?n ?c ?e ?s|"
    r"lavori citati|bibliografia|riferimenti bibliografici|letteratura citata|bibliographie|r[ée]f[ée]rences)\s*:?\s*$",
    re.IGNORECASE)


def looks_like_reference(para):
    p = para.strip()
    if not p or p.startswith("#"):
        return False
    if p[0].islower():               # body text that resumed after a misplaced reference list
        return False
    return bool(re.search(r"(1[89]|20)\d\d", p)) or p.startswith("- ")


NUMBERED_REF = re.compile(r"^(?:- )?\d{1,3}\. [A-Z][\w'’\-]+,? (?:[A-Z]{1,3}\b|[A-Z]\.|[A-Z][a-z])")


def split_numbered_tail(text):
    """Fallback for journals (Nature, PNAS) that print numbered references without a heading:
    the first run of >= 5 consecutive numbered-reference lines is treated as the bibliography."""
    lines = text.split("\n")
    i = 0
    while i < len(lines):
        j, hits = i, 0
        while j < len(lines) and (NUMBERED_REF.match(lines[j].strip()) or not lines[j].strip()):
            hits += bool(lines[j].strip())
            j += 1
        if hits >= 5:
            return "\n".join(lines[:i] + [""] + lines[j:]), "\n".join(lines[i:j]).strip()
        i = j + 1 if j > i else i + 1
    return text, ""


def split_references(text):
    """Return (body, refs). Every references block runs from its heading to the next
    heading or to the first paragraph that does not look like a reference."""
    paras = text.split("\n\n")
    body, refs, in_refs = [], [], False
    for p in paras:
        s = p.strip()
        if REF_HEADING.match(s):
            in_refs = True
            refs.append(s)
            continue
        if in_refs and looks_like_reference(s):
            refs.append(p)
            continue
        in_refs = False
        body.append(p)
    body = "\n\n".join(body)
    if not refs:
        body, tail = split_numbered_tail(body)
        return body.strip() + "\n", ("## References\n\n" + tail + "\n") if tail else ""
    return body.strip() + "\n", "\n\n".join(refs).strip() + "\n"


# --- index --------------------------------------------------------------------

SKIP_HEADINGS = re.compile(
    r"^(original article|research article|article|brief report|review|editorial|short communication|"
    r"abstract|summary|introduction|keywords?.*|edited by:?|reviewed by:?|\*?correspondence:?|"
    r"specialty section:?|citation:?|open access|research|letter|methods?|results?)$", re.IGNORECASE)


def extract_meta(text, name):
    heads = [re.sub(r"^Blackwell (?:Publishing|Science),? Ltd\.? ", "",
                    re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", h)).strip()
             for h in re.findall(r"(?m)^#{1,3}\s+(.+)$", text)[:12]]
    cands = [h for h in heads if not SKIP_HEADINGS.match(h) and len(h) > 25
             and not re.match(r"\d+(\.\d+)*\.? ", h)
             and len(h.split()) >= 6                          # journal names are shorter than titles
             and not re.match(r"(\w ){4,}", h)                # letter-spaced banners: 'S P E C I A L'
             and not re.search(r"(?i)\bjournal\b|proceedings of the|\bvolume\b", h)]
    title = cands[0] if cands else "?"
    doi = re.search(r"10\.\d{4,9}/[^\s\)\]>,;]+", text)
    doi = doi.group(0).rstrip(".") if doi else "?"
    head = text[:6000]
    Y = r"((?:19[5-9]|20[0-3])\d)"
    year = "?"
    for rx in (r"(?:©|Copyright)\s*(?:The Author\(s\)\s*)?" + Y,
               r"(?:Published|Accepted|Received|Available online)[^\n]{0,40}?" + Y,
               r"\(" + Y + r"\)\s*\d"):                      # journal header '120 (2005) 343'
        m = re.search(rx, head)
        if m:
            year = m.group(1)
            break
    else:
        m = re.match(r"\D*" + Y, name)                         # year in the file name
        year = m.group(1) if m else "?"
    kw = re.search(r"(?im)^(?:#+\s*)?key ?words?\s*[:\-–—]?\s*(.+)$", text)
    keywords = re.sub(r"\s+", " ", kw.group(1))[:200] if kw else ""
    keywords = re.sub(r"\s*(A ?B ?S ?T ?R ?A ?C ?T|Abstract)\s*$", "", keywords)
    ab = re.search(r"(?is)(?:^#+\s*(?:abstract|summary)\s*\n+|ABSTRACT\s*[-–—:]\s*)(.+?)(?:\n\n|$)", text, re.M)
    snippet = " ".join(ab.group(1).split()[:35]) + "…" if ab else ""
    return title, year, doi, keywords, snippet


def tokens(s):
    return len(s) // 4   # rough estimate for English scientific text


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    raw = Path(sys.argv[1]).resolve()
    out = Path(sys.argv[2]).resolve() if len(sys.argv) > 2 else raw.parent / "clean"
    out.mkdir(parents=True, exist_ok=True)
    for f in sorted(raw.glob("*.md")):
        if f.name.endswith((".bib.md", ".clean.md")) or f.name == "INDEX.md":
            continue
        text = clean(f.read_text(encoding="utf-8", errors="replace"))
        body, refs = split_references(text)
        if refs:
            body = body.rstrip() + f"\n\n<!-- references moved to {f.stem}.bib.md -->\n"
            (out / f"{f.stem}.bib.md").write_text(refs, encoding="utf-8")
        (out / f"{f.stem}.clean.md").write_text(body, encoding="utf-8")

    # The index covers every article in clean/, also those whose raw/ file was deleted.
    rows = []
    for c in sorted(out.glob("*.clean.md")):
        stem = c.name[:-len(".clean.md")]
        body = c.read_text(encoding="utf-8", errors="replace")
        bib = out / f"{stem}.bib.md"
        refs = bib.read_text(encoding="utf-8", errors="replace") if bib.exists() else ""
        title, year, doi, kw, snip = extract_meta(body, stem)
        rows.append((c.name, title, year, doi, kw, snip, tokens(body), tokens(refs)))

    lines = ["# Index of converted papers", "",
             f"{len(rows)} papers. Tokens are estimates (characters/4). "
             "Body = <name>.clean.md; references = <name>.bib.md.", ""]
    for name, title, year, doi, kw, snip, tb, tr in rows:
        lines.append(f"## {title}")
        lines.append(f"- file: `{name}` | year: {year} | doi: {doi} | tokens: body {tb}, refs {tr}")
        if kw:
            lines.append(f"- keywords: {kw}")
        if snip:
            lines.append(f"- abstract: {snip}")
        lines.append("")
    (out / "INDEX.md").write_text("\n".join(lines), encoding="utf-8")
    print(f"clean/ updated -> {out}  (INDEX.md: {len(rows)} articles)")


if __name__ == "__main__":
    main()
PYTHON
}

if [ "$POSTPROCESS_ONLY" = 1 ]; then
  run_postprocess "$RUN_DIR/raw" "$RUN_DIR/clean"
  exit
fi

for cmd in pdfinfo pdfimages; do
  command -v "$cmd" >/dev/null || { echo "$cmd missing in env '$CONDA_ENV': conda install -c conda-forge poppler" >&2; exit 1; }
done
if [ "$DRY_RUN" != 1 ]; then
  command -v docling >/dev/null || { echo "docling not found in env '$CONDA_ENV'" >&2; exit 1; }
fi

OCR_ENGINE=tesseract
python -c "import tesserocr" 2>/dev/null && OCR_ENGINE=tesserocr
# Warn about OCR languages that tesseract does not have.
if command -v tesseract >/dev/null; then
  have=$(tesseract --list-langs 2>/dev/null | tail -n +2)
  for l in ${OCR_LANG//,/ }; do
    grep -qx "$l" <<<"$have" || echo "Warning: tesseract language '$l' is not installed" >&2
  done
fi

# --- parallelism --------------------------------------------------------------
# Beyond ~8 threads docling's models stop getting faster: extra CPUs are used
# by running more conversions at the same time.
# On shared machines size the run on what is free *now*, not on the hardware:
# free CPUs = CPUs - current load (1-minute load average), free RAM = MemAvailable.
CORES=$(nproc)
LOAD=$(awk '{printf "%d", $1 + 0.5}' /proc/loadavg)
FREE_CORES=$(( CORES - LOAD )); [ "$FREE_CORES" -ge 1 ] || FREE_CORES=1
RAM_GB=$(awk '/^MemAvailable:/ {print int($2/1048576)}' /proc/meminfo)
THREADS="${THREADS:-$(( FREE_CORES >= 32 ? 8 : 4 ))}"
if [ -z "${JOBS:-}" ]; then
  # Each docling process runs layout and table models side by side, so it uses about
  # twice THREADS cores. On a 192-CPU shared server, 4 parallel conversions gave
  # 31 s/paper while the previous uncapped automatic setting (about 17) gave 48 s/paper:
  # beyond a few jobs they only slow each other down, hence the MAX_JOBS cap.
  by_cpu=$(( (FREE_CORES - 1) / (2 * THREADS) ))
  by_ram=$(( (RAM_GB - 2) / GB_PER_JOB ))
  JOBS=$(( by_cpu < by_ram ? by_cpu : by_ram ))
  [ "$JOBS" -le "$MAX_JOBS" ] || JOBS=$MAX_JOBS
  [ "$JOBS" -ge 1 ] || JOBS=1
fi

RAW_DIR="$OUT_DIR/raw"
LOG="$OUT_DIR/scipapers2md_log.tsv"
echo "scipapers2md_docling.sh v$VERSION on $(hostname -s) [env: $CONDA_ENV]: $CORES CPUs ($FREE_CORES free, load $LOAD), $RAM_GB GB RAM available -> $JOBS jobs x $THREADS threads, OCR: $OCR_ENGINE ($OCR_LANG)"
echo "PDFs from: $IN_DIR"
if [ "$DRY_RUN" != 1 ]; then
  mkdir -p "$RAW_DIR"
  OUT_DIR="$(cd "$OUT_DIR" && pwd)"; RAW_DIR="$OUT_DIR/raw"; LOG="$OUT_DIR/scipapers2md_log.tsv"
  echo "Output: $OUT_DIR"
  [ -s "$LOG" ] || printf "file\ttype\timage_page_ratio\tseconds\tstatus\tdate\thost\n" > "$LOG"
  head -1 "$LOG" | grep -q 'host$' || sed -i '1s/$/\tdate\thost/' "$LOG"   # log from <= 1.0.5
fi

# --- classification -----------------------------------------------------------
# A PDF is a "scan" when most pages carry an image as large as a page (>= 1 megapixel).
# This also catches scans with a publisher OCR text layer or a native cover page.
# Native papers with many figures stay below ~0.5; real scans are above ~0.9.
classify() {
  local pdf="$1" pages big
  pages=$(pdfinfo "$pdf" 2>/dev/null | awk '/^Pages:/ {print $2}')
  [ -n "$pages" ] && [ "$pages" -gt 0 ] || { echo "error 0"; return; }
  big=$(pdfimages -list "$pdf" 2>/dev/null \
        | awk 'NR>2 && $4*$5 >= 1000000 {print $1}' | sort -u | wc -l)
  awk -v b="$big" -v p="$pages" -v t="$SCAN_THRESHOLD" \
      'BEGIN { r = b/p; printf "%s %.2f\n", (r >= t ? "scan" : "native"), r }'
}

convert_one() {
  local pdf="$1" name stem kind ratio start status
  name="$(basename "$pdf")"; stem="${name%.*}"
  if [ "$FORCE" != 1 ] && [ -z "$ONLY" ] &&
     { [ -s "$RAW_DIR/$stem.md" ] || [ -s "$OUT_DIR/clean/$stem.clean.md" ]; }; then
    echo "[skip] already converted: $name"; return
  fi
  read -r kind ratio < <(classify "$pdf")

  if [ "$DRY_RUN" = 1 ]; then
    printf "%-7s %s  %s\n" "$kind" "$ratio" "$name"; return
  fi
  if [ "$kind" = error ]; then
    printf "%s\t%s\t%s\t0\tunreadable PDF\t%s\t%s\n" "$name" "$kind" "$ratio" "$(date '+%F %R')" "$HOST" >> "$LOG"
    echo "[error] unreadable PDF: $name"; return
  fi

  local common=(--from pdf --to md --image-export-mode placeholder
                --num-threads "$THREADS" --output "$RAW_DIR")
  local opts
  if [ "$kind" = scan ]; then
    opts=(--ocr-mode layout_regions --ocr-engine "$OCR_ENGINE" --ocr-lang "$OCR_LANG"
          --table-structure-engine docling_tableformer_v2)
  else
    opts=(--no-ocr)
  fi

  start=$(date +%s)
  if nice -n "$NICE" docling convert "${common[@]}" "${opts[@]}" "$pdf" >"$OUT_DIR/.log_$stem.txt" 2>&1; then
    status=ok; rm -f "$OUT_DIR/.log_$stem.txt"
  else
    status="ERROR (see .log_$stem.txt)"
  fi
  printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\n" "$name" "$kind" "$ratio" "$(( $(date +%s) - start ))" "$status" "$(date '+%F %R')" "$HOST" >> "$LOG"
  echo "[$kind] $status: $name"
}

export -f classify convert_one
NICE="${NICE:-10}"
HOST="$(hostname -s)"
export NICE OUT_DIR RAW_DIR THREADS SCAN_THRESHOLD DRY_RUN LOG OCR_ENGINE OCR_LANG ONLY FORCE HOST
export OMP_THREAD_LIMIT=1   # one thread per tesseract process: xargs provides the parallelism

# File selection: all PDFs, or only those matching the ONLY patterns.
name_filter=(-iname '*.pdf')
if [ -n "$ONLY" ]; then
  name_filter=(-false)
  IFS=',' read -ra pats <<<"$ONLY"
  for p in "${pats[@]}"; do name_filter+=(-o -name "$p"); done
fi

find "$IN_DIR" -maxdepth 1 -type f \( "${name_filter[@]}" \) -print0 \
  | xargs -0 -r -P "$JOBS" -I{} bash -c 'convert_one "$1"' _ {}

if [ "$DRY_RUN" != 1 ]; then
  run_postprocess "$RAW_DIR" "$OUT_DIR/clean"
  echo "Done in $(( $(date +%s) - T0 )) s wall time (v$VERSION). Log: $LOG"
fi

#!/usr/bin/env bash
# vr.sh --record <base-url>   capture the known-good build as the baseline
# vr.sh --discover <base-url> list linked and sitemap pages that are not in pages.json (changes nothing)
# vr.sh <base-url>            capture the build under test and compare it to the baseline
# vr.sh --login <profile> [--manual] <base-url>   log in once for pages behind a login (see pages.json "auth") and save the session
# The baseline only changes when you --record, so a bad deploy cannot become the new normal.
# The tool's code can live anywhere. A project's data (pages.json, baseline/, .auth/, the run's files and report/) lives in VR_DATA,
# which defaults to the folder this script is in, so a project that keeps the two together needs to set nothing.
set -e
TOOL="$(cd "$(dirname "$0")" && pwd)"
JUDGE="$TOOL/judge-adapter.sh"
DATA="${VR_DATA:-$TOOL}"
if [ ! -d "$DATA" ]; then
  echo "VR_DATA is not a folder: $DATA" >&2
  exit 2
fi
DATA="$(cd "$DATA" && pwd)"
export VR_DATA="$DATA"
export PYTHONDONTWRITEBYTECODE=1     # python would otherwise leave a __pycache__ next to the code
cd "$DATA"
need_pages() {
  if [ ! -f pages.json ]; then
    echo "No pages.json in $DATA. Create one there (see the vr docs), or set VR_DATA to the folder that has it." >&2
    exit 2
  fi
}

if [ "$1" = "--login" ]; then
  [ $# -ge 1 ] && shift
  PROFILE=$1; [ $# -ge 1 ] && shift
  MANUAL=0; if [ "$1" = "--manual" ]; then MANUAL=1; shift; fi
  if [ -z "$PROFILE" ] || [ -z "$1" ]; then
    echo "usage: vr.sh --login <profile> [--manual] <base-url>" >&2
    exit 2
  fi
  need_pages
  PROFILE=$PROFILE MANUAL=$MANUAL BASE_URL=$1 exec node "$TOOL/login.mjs"
fi

RECORD=0; DISCOVER=0
if [ "$1" = "--record" ]; then RECORD=1; shift; elif [ "$1" = "--discover" ]; then DISCOVER=1; shift; fi
if [ -z "$1" ]; then
  echo "usage: vr.sh [--record | --discover] <base-url>   |   vr.sh --login <profile> [--manual] <base-url>" >&2
  exit 2
fi
URL=$1
need_pages

if [ "$DISCOVER" = 1 ]; then
  BASE_URL=$URL exec node "$TOOL/discover.mjs"
fi

if [ "$RECORD" = 1 ]; then
  trap 'rm -rf baseline.new' EXIT
  rm -rf baseline.new
  OUT=baseline.new BASE_URL=$URL node "$TOOL/shoot.mjs"
  rm -rf baseline && mv baseline.new baseline
  echo "baseline recorded: $(ls baseline | wc -l | tr -d ' ') screenshots"
  exit 0
fi

if [ -z "$(ls -A baseline 2>/dev/null)" ]; then
  echo "No baseline. Run 'vr.sh --record <base-url>' against the known-good build first." >&2
  exit 2
fi

rm -rf current changed.json blank.json private.json orphans.json diffs.json report.json warnings.json raw_report.txt raw_report.*.txt recheck.*.txt first.json suspects.json judge_errors.json judge.tmp diff report
OUT=current BASE_URL=$URL node "$TOOL/shoot.mjs"
node "$TOOL/filter.mjs"

if [ "$(tr -d ' \n' < changed.json)" = "[]" ]; then
  echo "[]" > report.json
  echo "[]" > warnings.json
  echo "0 pages compared, nothing changed"
  VR_REPORT_URL=$URL python3 "$TOOL/html_report.py" || echo "(could not write the HTML report)" >&2
  exit 0
fi

# Pass 1: the judge gets a few screenshot pairs per call (VR_BATCH, default 6), because on long lists it has been seen
# to skim past obviously broken pages. Pages behind a login stay out of the list only when their profile says "judge": false. --tools Read leaves the judge no tool but Read (--allowedTools would only pre-approve
# it), so text inside a screenshot cannot make it run anything. judge-adapter.sh isolates the OpenCode path the
# same way (a read-only permission config on a private server). VR_JUDGE picks the tool, VR_MODEL the model.
# The rubric is the project's own if it has one in its data folder, else the tool's.
if [ -f rubric.md ]; then RUBRIC=rubric.md; else RUBRIC="$TOOL/rubric.md"; fi
BATCH=${VR_BATCH:-6}
mkdir judge.tmp
node -e "const p=new Set(require('./private.json')); const f=require('./changed.json').filter(x=>!p.has(x)); if(f.length) console.log(f.join('\n'))" | split -l "$BATCH" - judge.tmp/files_
: > raw_report.txt
n=0
for f in judge.tmp/files_*; do
  [ -s "$f" ] || continue          # empty batch (every changed page is behind a login): split still writes the file
  n=$((n+1))
  list=$(paste -sd' ' "$f")
  "$JUDGE" "Read $RUBRIC. For each of these files: $list -- compare \
baseline/<file> against current/<file> and apply the rubric. Print ONLY a \
JSON array as [{file, verdict, severity, seen, findings}] to stdout — no prose, \
no markdown fences. seen is one short sentence saying what the current page \
shows; write it before you decide the severity. A file present in only one of \
the two folders means a page or section was added or removed: report it." \
    > "raw_report.$n.txt"
  { echo "--- batch $n: $list"; cat "raw_report.$n.txt"; } >> raw_report.txt
done
rm -rf judge.tmp

# Pass 2: a file the judge skipped, did not describe, or passed while a good share of its pixels changed is judged
# again on its own, independently. The second opinion can only raise a severity. See report.py for the rules and caps.
# If a reply has no readable verdict there is nothing to re-check: write the HTML report (it shows the replies) and stop.
rc=0
python3 "$TOOL/report.py" merge || rc=$?
if [ "$rc" != 0 ]; then
  VR_REPORT_URL=$URL python3 "$TOOL/html_report.py" || echo "(could not write the HTML report)" >&2
  exit $rc
fi
n=0
for file in $(python3 "$TOOL/report.py" suspects); do
  n=$((n+1))
  "$JUDGE" "Read $RUBRIC. Compare baseline/$file against current/$file and apply the rubric. \
Look at both images closely; this is an independent second look. Print ONLY a JSON array with one object \
[{file, verdict, severity, seen, findings}] — no prose, no markdown fences. seen is one short sentence \
saying what the current page shows." \
    > "recheck.$n.txt"
done

# Final report: the blank-page guard and warnings (see report.py) are applied here. Exit 1 at severity 3 or above.
# Then the HTML report (report/index.html), which is written whatever the verdict.
python3 "$TOOL/report.py" final || rc=$?
VR_REPORT_URL=$URL python3 "$TOOL/html_report.py" || echo "(could not write the HTML report)" >&2
exit $rc

#!/usr/bin/env bash
# One judge call: run the configured reviewer over the prompt and print its reply verbatim on stdout.
#
#   VR_JUDGE=opencode (default) | claude   which CLI judges
#   VR_MODEL                               model id; defaults to opencode/kimi-k3.1-pro for OpenCode, and to
#                                          the CLI's own default for Claude (e.g. VR_MODEL=sonnet to pin one)
#   OPENCODE_BIN                           path to opencode when it is not on PATH
#
# Both tools are limited to READING: Claude gets --tools Read, and OpenCode gets a project config that
# denies every tool except read, on a private server. Text inside a screenshot must never be able to
# make the judge execute anything — keep that property if a third tool is added.
set -euo pipefail
[ $# -ge 1 ] || { echo "usage: judge-adapter.sh <prompt>" >&2; exit 2; }
PROMPT=$1
JUDGE="${VR_JUDGE:-opencode}"

case "$JUDGE" in
  claude)
    exec claude -p "$PROMPT" --tools Read ${VR_MODEL:+--model "$VR_MODEL"}
    ;;

  opencode)
    BIN="${OPENCODE_BIN:-$(command -v opencode || true)}"
    [ -n "$BIN" ] || BIN="$HOME/.opencode/bin/opencode"
    [ -x "$BIN" ] || { echo "opencode not found — set OPENCODE_BIN, install it, or use VR_JUDGE=claude" >&2; exit 2; }
    MODEL="${VR_MODEL:-opencode/kimi-k3.1-pro}"

    # The judge's files live next to pages.json, but OpenCode reads its config from the working directory.
    # Run it in a scratch folder that links the two screenshot folders (and the project rubric) and holds
    # the read-only config, so nothing is written into the project's data folder.
    WORK="$(mktemp -d)"
    trap 'rm -rf "$WORK"' EXIT
    ln -s "$PWD/current" "$WORK/current"
    ln -s "$PWD/baseline" "$WORK/baseline"
    if [ -f "$PWD/rubric.md" ]; then ln -s "$PWD/rubric.md" "$WORK/rubric.md"; fi
    cat > "$WORK/opencode.json" <<'JSON'
{
  "$schema": "https://opencode.ai/config.json",
  "permissions": [
    { "action": "*", "resource": "*", "effect": "deny" },
    { "action": "read", "resource": "*", "effect": "allow" }
  ]
}
JSON

    # --standalone: a private server, because the shared one ignores the project config.
    # --format json: NDJSON; the answer is the text parts. Prose is fine — report.py finds the array.
    ( cd "$WORK" && "$BIN" run --standalone --format json -m "$MODEL" "$PROMPT" ) | python3 -c '
import json, sys
parts = []
for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    try:
        event = json.loads(line)
    except ValueError:
        continue
    if event.get("type") == "text":
        parts.append(event.get("part", {}).get("text", ""))
sys.stdout.write("\n".join(p for p in parts if p))
'
    ;;

  *)
    echo "unknown VR_JUDGE '$JUDGE' (claude | opencode)" >&2
    exit 2
    ;;
esac

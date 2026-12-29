#!/bin/bash
# Read-only review uses one CLI result, including when policy blocks the PR.
set -euo pipefail
cd "$(dirname "$0")/.."
export GITHUB_ACTION_PATH=$PWD INPUT_WORKING_DIRECTORY=$PWD
export RUNNER_TEMP="$PWD/tests/tmp/review"
mkdir -p "$RUNNER_TEMP"
export GITHUB_OUTPUT="$RUNNER_TEMP/output" GITHUB_STEP_SUMMARY="$RUNNER_TEMP/summary"
export DBLIFT_BIN="$RUNNER_TEMP/dblift" INPUT_SUMMARY=true INPUT_PR_COMMENT=true
cat > "$DBLIFT_BIN" <<'CLI'
#!/bin/bash
echo "$*" >> "$RUNNER_TEMP/calls"
echo private-diagnostic >&2
# Managed replay also writes human-readable output to stdout.
echo private-replay-banner
while [[ $# -gt 0 ]]; do
  if [[ $1 == --output ]]; then
    cp "$RUNNER_TEMP/report" "$2"
    break
  fi
  shift
done
cat "$RUNNER_TEMP/report"
exit "$STATUS"
CLI
chmod +x "$DBLIFT_BIN"

check() {
  export INPUT_COMMAND=$1 STATUS=$2
  cat > "$RUNNER_TEMP/report"
  : > "$GITHUB_OUTPUT"
  : > "$GITHUB_STEP_SUMMARY"
  : > "$RUNNER_TEMP/calls"
  status=0
  bash scripts/run.sh > "$RUNNER_TEMP/log" 2>&1 || status=$?
  [[ $status == "$3" ]] || { echo "Expected status $3 for $1, got $status"; exit 1; }
  grep -qx "exit-code=$3" "$GITHUB_OUTPUT"
  [[ $(wc -l < "$RUNNER_TEMP/calls") -eq 1 ]]
  grep -q " $1 .*--format json" "$RUNNER_TEMP/calls"
  if grep -Eq 'private-|@everyone' "$GITHUB_STEP_SUMMARY" "$GITHUB_OUTPUT" "$RUNNER_TEMP/log"; then exit 1; fi
  cmp "$GITHUB_STEP_SUMMARY" "$(sed -n 's/^review=//p' "$GITHUB_OUTPUT")"
}

check plan 0 0 <<'JSON'
{"command":"plan","success":true,"summary":{"error":0,"warning":1,"info":0},"metadata":{"pending":[{"script":"V2__rename.sql"}],"repeatables_pending":[]},"findings":[{"severity":"warning","code":"rename-column","file":"/private-dir/V2__rename.sql","message":"private-text @everyone"}]}
JSON
grep -qx 'pending-count=1' "$GITHUB_OUTPUT"
grep -q 'rename-column' "$GITHUB_STEP_SUMMARY"
grep -q 'V2__rename.sql' "$GITHUB_STEP_SUMMARY"

INPUT_REHEARSE_ROLLBACK=true check preflight 1 1 <<'JSON'
{"command":"preflight","success":false,"summary":{"error":1,"warning":0,"info":0},"metadata":{"phases":[{"name":"plan","status":"PASS","metadata":{"pending":1,"repeatables_pending":0}},{"name":"replay","status":"FAIL"},{"name":"rollback","status":"SKIPPED"}]},"findings":[{"severity":"error","code":"replay.failed","file":"@everyone","message":"private-text"}]}
JSON
grep -q -- '--rehearse-rollback' "$RUNNER_TEMP/calls"
grep -qi 'replay.*FAIL' "$GITHUB_STEP_SUMMARY"
grep -qi 'rollback.*SKIPPED' "$GITHUB_STEP_SUMMARY"

check preflight 0 0 <<'JSON'
{"command":"preflight","success":true,"summary":{"error":0,"warning":0,"info":0},"metadata":{"phases":[{"name":"plan","status":"PASS","metadata":{"pending":0,"repeatables_pending":1}},{"name":"replay","status":"SKIPPED"}]},"findings":[]}
JSON
grep -qx 'pending-count=1' "$GITHUB_OUTPUT"
grep -qi 'replay.*SKIPPED' "$GITHUB_STEP_SUMMARY"
grep -qi 'rollback.*NOT RUN' "$GITHUB_STEP_SUMMARY"

INPUT_REHEARSE_ROLLBACK=true check preflight 0 0 <<'JSON'
{
  "command":"preflight", "success":true, "summary":{"error":0,"warning":0,"info":0}, "findings":[],
  "metadata":{"replayed_scripts":["V2__rename.sql"], "phases":[
    {"name":"plan","status":"PASS","metadata":{"pending":1,"repeatables_pending":0}},
    {"name":"replay","status":"PASS"},
    {"name":"rollback","status":"PASS","metadata":{"results":[{"migrations":[{"script":"U2__rename.sql"}]}]}}
  ]}
}
JSON
grep -q 'U2__rename.sql' "$GITHUB_STEP_SUMMARY"
grep -qi 'rollback.*PASS' "$GITHUB_STEP_SUMMARY"

check plan 0 2 <<< 'private-invalid'
check preflight 0 2 <<< '{"command":"plan","success":true}'

# A misplaced undo request must never fall through to a migration or preview.
: > "$RUNNER_TEMP/calls"
for mode in prepare-artifact run; do
  status=0
  INPUT_COMMAND=migrate INPUT_REHEARSE_ROLLBACK=true bash scripts/run.sh "$mode" 2>/dev/null || status=$?
  [[ $status == 2 && ! -s "$RUNNER_TEMP/calls" ]]
done

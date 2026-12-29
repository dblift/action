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

# The review uses committed locations even when DBLift runs in a subdirectory.
checkout_dir=$(mktemp -d)
trap 'rm -rf "$checkout_dir"' EXIT
export GITHUB_WORKSPACE=$(cd "$checkout_dir" && pwd -P)
export GITHUB_REPOSITORY=fixture/migrations
mkdir -p "$GITHUB_WORKSPACE/db"
git -C "$GITHUB_WORKSPACE" init -q
printf '%s\n' '-- first line' '-- second line' > "$GITHUB_WORKSPACE/db/V3__change.sql"
git -C "$GITHUB_WORKSPACE" add db/V3__change.sql
git -C "$GITHUB_WORKSPACE" -c user.name=fixture -c user.email=fixture@example.invalid commit -qm fixture
export GITHUB_SHA=$(git -C "$GITHUB_WORKSPACE" rev-parse HEAD)
export INPUT_WORKING_DIRECTORY="$GITHUB_WORKSPACE/db"
export GITHUB_SERVER_URL=https://github.com
check plan 0 0 <<'JSON'
{"command":"plan","success":true,"summary":{"error":0,"warning":2,"info":1},"metadata":{"pending":[{"script":"V3__change.sql"}],"repeatables_pending":[]},"findings":[
{"severity":"warning","code":"rename-column","file":"V3__change.sql","line":2,"message":"private-message"},
{"severity":"warning","code":"pg-missing-lock-timeout","file":"V3__change.sql"},
{"severity":"info","code":"impact.alter.rename","file":"V3__change.sql","details":{"object":"public.items","statement_index":0}}]}
JSON
grep -q 'Plan passed with 2 warnings' "$GITHUB_STEP_SUMMARY"
grep -q 'public.items' "$GITHUB_STEP_SUMMARY"
grep -qi 'cutover' "$GITHUB_STEP_SUMMARY"
grep -qi 'lock wait' "$GITHUB_STEP_SUMMARY"
grep -qi 'Plan only' "$GITHUB_STEP_SUMMARY"
grep -q '<details>' "$GITHUB_STEP_SUMMARY"
grep -Fq "https://github.com/fixture/migrations/blob/$GITHUB_SHA/db/V3__change.sql#L2" "$GITHUB_STEP_SUMMARY"
grep -q '^::warning file=db/V3__change.sql,line=2::.*rename-column' "$RUNNER_TEMP/log"
[[ $(grep -c '^::' "$RUNNER_TEMP/log") == 1 ]]

touch "$GITHUB_WORKSPACE/db/generated.sql" "$RUNNER_TEMP/external.sql"
ln -sf "$RUNNER_TEMP/external.sql" "$GITHUB_WORKSPACE/db/outside.sql"
check plan 1 1 <<'JSON'
{"command":"plan","success":false,"summary":{"error":5,"warning":0,"info":0},"metadata":{"pending":[],"repeatables_pending":[]},"findings":[
{"severity":"error","code":"drop-table","file":"V3__change.sql","line":1},
{"severity":"error","code":"impact.drop.data-loss","file":"generated.sql","line":1},
{"severity":"error","code":"plan.sql_validation_failed","file":"outside.sql","line":1},
{"severity":"error","code":"unknown","file":"V3__change.sql","line":true},
{"severity":"error","code":"rule-unknown","file":"../db/V3__change.sql","line":1}]}
JSON
grep -q 'Plan blocked' "$GITHUB_STEP_SUMMARY"
grep -qi 'data loss\|delete.*rows' "$GITHUB_STEP_SUMMARY"
grep -q '^::error file=db/V3__change.sql,line=1::.*drop-table' "$RUNNER_TEMP/log"
[[ $(grep -c '^::' "$RUNNER_TEMP/log") == 1 ]]

check preflight 1 1 <<'JSON'
{"command":"preflight","success":false,"summary":{"error":1,"warning":0,"info":0},"metadata":{"phases":[{"name":"plan","status":"PASS","metadata":{"pending":1,"repeatables_pending":0}},{"name":"replay","status":"PASS"},{"name":"rollback","status":"FAIL","message":"private-text"}]},"findings":[{"severity":"error","code":"preflight.rollback","message":"private-text"}]}
JSON
grep -q 'Rollback failed' "$GITHUB_STEP_SUMMARY"
grep -qi 'undo script' "$GITHUB_STEP_SUMMARY"
if grep -q '^::' "$RUNNER_TEMP/log"; then exit 1; fi

python3 - <<'PY' > "$RUNNER_TEMP/batch.json"
import json
scripts = [{"script": f"V{i}__item.sql"} for i in range(1, 24)]
print(json.dumps({"command": "plan", "success": True,
    "summary": {"error": 0, "warning": 1, "info": 0},
    "metadata": {"pending": scripts, "repeatables_pending": []},
    "findings": [{"severity": "warning", "code": "rename-column", "file": scripts[-1]["script"]}]}))
PY
check plan 0 0 < "$RUNNER_TEMP/batch.json"
sed '/<details>/,$d' "$GITHUB_STEP_SUMMARY" > "$RUNNER_TEMP/visible"
grep -q '23 pending migrations' "$RUNNER_TEMP/visible"
grep -q 'V23__item.sql' "$RUNNER_TEMP/visible"
if grep -q 'V7__item.sql' "$RUNNER_TEMP/visible"; then exit 1; fi
grep -q 'V7__item.sql' "$GITHUB_STEP_SUMMARY"

check preflight 0 0 <<'JSON'
{"command":"preflight","success":true,"summary":{"error":0,"warning":0,"info":2},"metadata":{"phases":[{"name":"plan","status":"PASS","metadata":{"pending":1,"repeatables_pending":0}},{"name":"replay","status":"PASS"},{"name":"rollback","status":"PASS","metadata":{"results":[{"migrations":[{"script":"U4__item.sql"}]}]}}],"replayed_scripts":["V4__item.sql"]},"findings":[{"severity":"info","code":"plan.pending","file":"V4__item.sql"},{"severity":"info","code":"impact.create.table","file":"V4__item.sql","details":{"object":"public.item"}}]}
JSON
grep -q 'Create table' "$GITHUB_STEP_SUMMARY"
grep -q 'public.item' "$GITHUB_STEP_SUMMARY"
grep -q 'V4__item.sql' "$GITHUB_STEP_SUMMARY"
grep -q 'U4__item.sql' "$GITHUB_STEP_SUMMARY"
if grep -q 'Before merging' "$GITHUB_STEP_SUMMARY"; then exit 1; fi

check plan 0 0 <<'JSON'
{"command":"plan","fail_on":"never","success":true,"summary":{"error":1,"warning":0,"info":1},"metadata":{"pending":[],"repeatables_pending":[]},"findings":[{"severity":"error","code":"drop-table","file":"V3__change.sql","line":3},{"severity":"info","code":"plan.snapshot_provenance","details":{"verified":true,"source":"private-origin"}}]}
JSON
grep -q 'Plan passed with 1 error' "$GITHUB_STEP_SUMMARY"
grep -qi 'Fail-on threshold.*never' "$GITHUB_STEP_SUMMARY"
grep -qi 'Snapshot integrity.*verified' "$GITHUB_STEP_SUMMARY"
if grep -Eq '#L3|✅' "$GITHUB_STEP_SUMMARY" || grep -q '^::' "$RUNNER_TEMP/log"; then exit 1; fi

# A mixed migration and a long run of one warning must preserve the other evidence.
python3 - <<'PYTEST' > "$RUNNER_TEMP/mixed.json"
import json
script = "V3__change.sql"
rules = ["pg-missing-lock-timeout"] * 20 + ["rename-column"]
findings = [{"severity": "warning", "code": rule, "file": script, "line": 1} for rule in rules]
findings.append({"severity": "info", "code": "impact.alter.rename", "file": script})
print(json.dumps({"command": "plan", "success": True,
                  "summary": {"error": 0, "warning": 21, "info": 1},
                  "metadata": {"pending": [{"script": script}], "repeatables_pending": []},
                  "findings": findings}))
PYTEST
check plan 0 0 < "$RUNNER_TEMP/mixed.json"
checks=0
grep -q 'rename-column' "$GITHUB_STEP_SUMMARY" || { echo "Missing distinct warning"; checks=1; }
grep -q '^::warning .*rename-column' "$RUNNER_TEMP/log" || { echo "Missing distinct annotation"; checks=1; }
grep -q 'Rename column' "$GITHUB_STEP_SUMMARY" || { echo "Missing column rename label"; checks=1; }
check plan 0 0 <<'JSON'
{"command":"plan","success":true,"summary":{"error":0,"warning":0,"info":2},"metadata":{"pending":[{"script":"V3__change.sql"}],"repeatables_pending":[]},"findings":[{"severity":"info","code":"impact.create.table","file":"V3__change.sql"},{"severity":"info","code":"impact.alter.add-column","file":"V3__change.sql"}]}
JSON
if grep -q 'Create table' "$GITHUB_STEP_SUMMARY"; then echo "Misleading change label"; checks=1; fi
[[ $checks == 0 ]] || exit 1

# One column rename rule cannot describe two separate rename statements.
check plan 0 0 <<'JSON'
{"command":"plan","success":true,"summary":{"error":0,"warning":1,"info":2},
 "metadata":{"pending":[{"script":"V3__change.sql"}],"repeatables_pending":[]},
 "findings":[{"severity":"warning","code":"rename-column","file":"V3__change.sql"},
             {"severity":"info","code":"impact.alter.rename","file":"V3__change.sql","details":{"statement_index":0}},
             {"severity":"info","code":"impact.alter.rename","file":"V3__change.sql","details":{"statement_index":1}}]}
JSON
if grep -q 'Rename column' "$GITHUB_STEP_SUMMARY"; then echo "Single-change label for two statements"; exit 1; fi
grep -q 'rename-column' "$GITHUB_STEP_SUMMARY"

# A line in the worktree is useful only when the PR commit contains that content.
printf '%s\n' '-- changed locally' >> "$GITHUB_WORKSPACE/db/V3__change.sql"
check plan 0 0 <<'JSON'
{"command":"plan","success":true,"summary":{"error":0,"warning":1,"info":0},"metadata":{"pending":[],"repeatables_pending":[]},"findings":[{"severity":"warning","code":"rename-column","file":"V3__change.sql","line":1}]}
JSON
if grep -q '^::' "$RUNNER_TEMP/log" || grep -q 'https://' "$GITHUB_STEP_SUMMARY"; then exit 1; fi

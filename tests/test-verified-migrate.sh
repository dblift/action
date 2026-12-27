#!/bin/bash
set -euo pipefail

# Exercise the CLI entry point with an isolated installation. A different
# dblift on PATH or in the checkout must never satisfy the capability check.
export GITHUB_ACTION_PATH
GITHUB_ACTION_PATH="$(cd "$(dirname "$0")/.." && pwd)"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export RUNNER_TEMP="$tmp" GITHUB_OUTPUT="$tmp/outputs" GITHUB_STEP_SUMMARY="$tmp/summary"
export INPUT_WORKING_DIRECTORY="$tmp" INPUT_COMMAND=migrate INPUT_ARGS="" INPUT_SUMMARY=true
export DBLIFT_RELEASE_DIR="$tmp/private release"
mkdir "$DBLIFT_RELEASE_DIR"
python3 -c 'import yaml,sys
steps = yaml.safe_load(open(sys.argv[1]))["runs"]["steps"]
print(next(step["run"] for step in steps if step.get("id") == "plan"))' \
  "$GITHUB_ACTION_PATH/action.yml" > "$tmp/plan.sh"

python3 -m venv --without-pip "$tmp/venv"
export PATH="$tmp/venv/bin:$PATH"
package=$(python3 -I -c 'import sysconfig; print(sysconfig.get_path("purelib"))')/dblift
mkdir -p "$package/core/seams" "$package/cli"
cat > "$package/cli/main.py" <<'PY'
import os, pathlib, sys
def main():
    with (pathlib.Path(os.environ["RUNNER_TEMP"]) / "calls").open("a") as log:
        print(*sys.argv[1:], file=log)
    if "info" in sys.argv:
        print('{"migrations": []}')
        return 0
    if os.getenv("EXPECT_BOTH"):
        assert os.environ["DBLIFT_CHECK_DRIFT"] == "true"
        assert "DBLIFT_RELEASE_DIR" in os.environ
    if "DBLIFT_RELEASE_DIR" in os.environ:
        assert pathlib.Path(os.environ["DBLIFT_RELEASE_DIR"]).is_dir()
        print(os.environ["DBLIFT_RELEASE_DIR"])
    else:
        assert os.environ["DBLIFT_CHECK_DRIFT"] == "true"
    if "--mark-as-executed" in sys.argv:
        assert sys.argv.count("--versions") == 1 and "--format" in sys.argv
        print("private message", file=sys.stderr)
        print(os.getenv("TEST_REPORT", ""))
    if "diff" in sys.argv:
        print(os.getenv("TEST_REPORT", ""))
    return int(os.getenv("TEST_EXIT", "0"))
PY
printf 'class Client:\n    supports_verified_migrate = True\ndef resolve_client_class(): return Client\n' > "$tmp/compatible.py"
cat > "$tmp/venv/bin/dblift" <<'STUB'
#!/bin/bash
echo unexpected >> "$RUNNER_TEMP/calls"
STUB
chmod +x "$tmp/venv/bin/dblift"

check_run() {
  local expected=$1 status=0
  shift
  : > "$tmp/calls"
  : > "$GITHUB_OUTPUT"
  : > "$GITHUB_STEP_SUMMARY"
  env "$@" bash "$GITHUB_ACTION_PATH/scripts/run.sh" > "$tmp/log" 2>&1 || status=$?
  if [ "$status" != "$expected" ]; then
    echo "expected status $expected, got $status" >&2
    exit 1
  fi
  grep -qx "exit-code=$expected" "$GITHUB_OUTPUT"
  if grep -qF 'private release' "$GITHUB_STEP_SUMMARY"; then exit 1; fi
}

check_rejected() {
  check_run 2 "$@"
  test ! -s "$tmp/calls"
  if [ "${DBLIFT_RELEASE_DIR+x}" ]; then grep -q 'DBLIFT_RELEASE_DIR' "$tmp/log"; fi
}

check_rejected DBLIFT_RELEASE_DIR=
check_rejected DBLIFT_RELEASE_DIR=relative
check_rejected DBLIFT_RELEASE_DIR="$tmp/missing"
check_rejected INPUT_COMMAND=info
check_rejected INPUT_ARGS=migrate
check_rejected INPUT_PR_COMMENT=true
bash "$tmp/plan.sh"
test ! -s "$tmp/calls"

# Neither an absent extension nor a class with a false capability qualifies.
cp -r "$package" "$tmp/dblift"
cp "$tmp/compatible.py" "$tmp/dblift/core/seams/client_factory.py"
export PYTHONPATH="$tmp"
check_rejected
factory="$package/core/seams/client_factory.py"
sed 's/= True/= False/' "$tmp/compatible.py" > "$factory"
check_rejected
cp "$tmp/compatible.py" "$factory"
check_run 9 TEST_EXIT=9
grep -qx 'pending-count=' "$GITHUB_OUTPUT"
test "$(wc -l < "$tmp/calls" | tr -d ' ')" = 1
check_run 0 INPUT_ENV_NAME=prod INPUT_CONFIG="$DBLIFT_RELEASE_DIR/config.yml"
grep -q 'verified mode' "$GITHUB_STEP_SUMMARY"
grep -q 'migrate --env prod' "$tmp/calls"
grep -qx 'pending-count=0' "$GITHUB_OUTPUT"

# A migration-capable installation alone cannot run a verified diff.
export INPUT_COMMAND=diff
check_rejected
sed 's/verified_migrate/verified_diff/' "$tmp/compatible.py" > "$factory"
check_rejected INPUT_PR_COMMENT=true
check_rejected INPUT_ARGS=diff

clean='DBLift diff: clean (scripts=0, planned=0, drift=0)'
pending='DBLift diff: pending (scripts=1, planned=0, drift=0)'
drift='DBLift diff: drift (scripts=2, planned=1, drift=3)'
for report in "$clean" "$pending" "$drift" 'DBLift diff: unavailable'; do
  code=0
  if [ "$report" = "$drift" ] || [ "$report" = 'DBLift diff: unavailable' ]; then code=1; fi
  check_run "$code" TEST_EXIT="$code" TEST_REPORT="$report" INPUT_ENV_NAME=prod
  grep -q 'diff --env prod' "$tmp/calls"
  test "$(wc -l < "$tmp/calls" | tr -d ' ')" = 1
  grep -qx 'pending-count=' "$GITHUB_OUTPUT"
  grep -qF "$report" "$GITHUB_STEP_SUMMARY"
done

# Never accept a missing, duplicated or inconsistent report, even if the
# CLI returned success or summaries are disabled.
for report in "" "$clean"$'\n'"$drift" "$drift" "$pending injected" \
  'DBLift diff: unavailable' 'DBLift diff: clean (scripts=1, planned=0, drift=0)' \
  'DBLift diff: pending (scripts=0, planned=0, drift=0)'; do
  check_run 2 TEST_REPORT="$report"
  grep -q 'unavailable' "$GITHUB_STEP_SUMMARY"
done
check_run 1 TEST_EXIT=1 TEST_REPORT='DBLift diff: drift (scripts=0, planned=1, drift=3)'
grep -q 'unavailable' "$GITHUB_STEP_SUMMARY"
check_run 2 INPUT_SUMMARY=false
test ! -s "$GITHUB_STEP_SUMMARY"
check_run 9 TEST_EXIT=9 TEST_REPORT="$clean"
grep -q 'unavailable' "$GITHUB_STEP_SUMMARY"

# Without a release the Action forwards diff unchanged, never calls info
# and never renders a migration preview.
unset DBLIFT_RELEASE_DIR
cat > "$tmp/venv/bin/dblift" <<'STUB'
#!/bin/bash
echo "$*" >> "$RUNNER_TEMP/calls"
exit 5
STUB
check_run 5 INPUT_CONFIG=project.yml
grep -q 'diff --config project.yml' "$tmp/calls"
test "$(wc -l < "$tmp/calls" | tr -d ' ')" = 1
grep -qx 'pending-count=' "$GITHUB_OUTPUT"
check_rejected INPUT_PR_COMMENT=true

# An ordinary upgrade still uses the original executable and options,
# including with a client that lacks protected migration support.
check_run 5 INPUT_COMMAND=migrate INPUT_ENV_NAME=prod
grep -q 'migrate --env prod' "$tmp/calls"
grep -q 'info --format json --env prod' "$tmp/calls"

# Stored drift checks use the same isolated client as a verified release.
export INPUT_COMMAND=migrate DBLIFT_CHECK_DRIFT=true
cp "$tmp/compatible.py" "$factory"
check_rejected
grep -q 'DBLIFT_CHECK_DRIFT' "$tmp/log"
sed 's/verified_migrate/drift_check/' "$tmp/compatible.py" > "$factory"
check_rejected DBLIFT_CHECK_DRIFT=
check_rejected DBLIFT_CHECK_DRIFT=false
check_rejected INPUT_ARGS=migrate
check_rejected INPUT_PR_COMMENT=true
bash "$tmp/plan.sh"
test ! -s "$tmp/calls"
check_run 1 TEST_EXIT=1
test "$(wc -l < "$tmp/calls" | tr -d ' ')" = 1
grep -qx 'pending-count=' "$GITHUB_OUTPUT"
check_run 0 INPUT_SCRIPTS=migrations INPUT_CONFIG="$tmp/private release/db.yaml"
grep -q 'verified mode' "$GITHUB_STEP_SUMMARY"
grep -qx 'pending-count=0' "$GITHUB_OUTPUT"
grep -q 'migrate --config .* --scripts migrations' "$tmp/calls"

# Combined migrations require both capabilities, even though the approved
# release takes precedence. Neither a partial install nor a bad setting can
# silently downgrade the request to the other mode.
export DBLIFT_RELEASE_DIR="$tmp/private release"
check_rejected
cp "$tmp/compatible.py" "$factory"
check_run 2
test ! -s "$tmp/calls"
grep -q 'DBLIFT_CHECK_DRIFT' "$tmp/log"

sed 's/supports_verified_migrate = True/supports_verified_migrate = supports_drift_check = True/' "$tmp/compatible.py" > "$factory"
check_rejected DBLIFT_RELEASE_DIR=
for invalid in DBLIFT_CHECK_DRIFT= DBLIFT_CHECK_DRIFT=false INPUT_COMMAND=diff; do
  check_run 2 "$invalid"
  test ! -s "$tmp/calls"
  grep -q 'DBLIFT_CHECK_DRIFT' "$tmp/log"
  grep -qx 'pending-count=' "$GITHUB_OUTPUT"
done
check_run 0 EXPECT_BOTH=1 INPUT_ENV_NAME=prod INPUT_CONFIG=target.yaml
grep -qx 'pending-count=0' "$GITHUB_OUTPUT"
test "$(grep -c 'migrate --env prod --config target.yaml' "$tmp/calls")" = 1
grep -q 'verified mode' "$GITHUB_STEP_SUMMARY"

# A drift-capable installation alone cannot acknowledge manual changes.
unset DBLIFT_RELEASE_DIR DBLIFT_CHECK_DRIFT
export INPUT_VERSIONS=43 INPUT_MARK_AS_EXECUTED=true
check_rejected
sed 's/supports_verified_migrate = True/supports_verified_mark = True/' "$tmp/compatible.py" > "$factory"
check_rejected
sed 's/supports_verified_migrate = True/supports_verified_mark = supports_drift_check = True/' "$tmp/compatible.py" > "$factory"
for bad in INPUT_MARK_AS_EXECUTED=false INPUT_MARK_AS_EXECUTED= INPUT_MARK_AS_EXECUTED=yes \
  INPUT_VERSIONS= INPUT_VERSIONS=43,43 INPUT_VERSIONS=1_2 INPUT_VERSIONS=V43 \
  INPUT_VERSIONS=43,,45 INPUT_VERSIONS=1..2 INPUT_VERSIONS=--help INPUT_VERSIONS=$'43\n45' \
  INPUT_COMMAND=diff INPUT_PR_COMMENT=true INPUT_ARGS=migrate DBLIFT_CHECK_DRIFT=false \
  DBLIFT_CHECK_DRIFT= DBLIFT_RELEASE_DIR="$tmp" INPUT_ENV_NAME=--help INPUT_SCRIPTS=--dry-run \
  INPUT_CONFIG=--version; do
  check_rejected "$bad"
done

# Reject a PR preview before the plan step (even when no artifact was requested).
if INPUT_PR_COMMENT=true bash "$GITHUB_ACTION_PATH/scripts/run.sh" prepare-artifact 2>/dev/null; then exit 1; fi
test ! -s "$tmp/calls"
marked='{"success":true,"dry_run":false,"mark_status":"marked","error":"private message"}'
check_run 0 TEST_REPORT="$marked" INPUT_VERSIONS=43,45.1,46_2A INPUT_ENV_NAME=prod INPUT_CONFIG="private release.yaml" INPUT_SCRIPTS=sql
grep -q 'migrate .*--versions 43,45.1,46_2A --mark-as-executed --format json' "$tmp/calls"
grep -q -- '--env prod --config private release.yaml --scripts sql' "$tmp/calls"
test "$(wc -l < "$tmp/calls" | tr -d ' ')" = 1
grep -qx 'pending-count=' "$GITHUB_OUTPUT"
if grep -q 'private' "$tmp/log" "$GITHUB_OUTPUT" "$GITHUB_STEP_SUMMARY"; then exit 1; fi
check_run 0 DBLIFT_CHECK_DRIFT=true TEST_REPORT="${marked/marked/already_marked}"
grep -q already_marked "$GITHUB_STEP_SUMMARY"
for report in '' '{}' "$marked"$'\n'"$marked" "${marked/marked/dry_run}" "${marked/true/false}" "${marked/false/true}"; do
  check_run 2 TEST_REPORT="$report"
done
for status in committed unknown; do
  check_run 1 TEST_EXIT=1 TEST_REPORT="{\"success\":false,\"mark_status\":\"$status\"}"
  grep -q "$status" "$GITHUB_STEP_SUMMARY"
done

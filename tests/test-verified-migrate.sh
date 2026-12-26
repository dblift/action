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
    assert pathlib.Path(os.environ["DBLIFT_RELEASE_DIR"]).is_dir()
    print(os.environ["DBLIFT_RELEASE_DIR"])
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
  if [ "$expected" = 2 ]; then
    test ! -s "$tmp/calls"
    grep -q 'DBLIFT_RELEASE_DIR' "$tmp/log"
  fi
}

check_run 2 DBLIFT_RELEASE_DIR=
check_run 2 DBLIFT_RELEASE_DIR=relative
check_run 2 DBLIFT_RELEASE_DIR="$tmp/missing"
check_run 2 INPUT_COMMAND=info
check_run 2 INPUT_ARGS=migrate
check_run 2 INPUT_PR_COMMENT=true
bash "$tmp/plan.sh"
test ! -s "$tmp/calls"

# Neither an absent extension nor a class with a false capability qualifies.
cp -r "$package" "$tmp/dblift"
cp "$tmp/compatible.py" "$tmp/dblift/core/seams/client_factory.py"
export PYTHONPATH="$tmp"
check_run 2
factory="$package/core/seams/client_factory.py"
sed 's/= True/= False/' "$tmp/compatible.py" > "$factory"
check_run 2
cp "$tmp/compatible.py" "$factory"
check_run 9 TEST_EXIT=9
grep -qx 'pending-count=' "$GITHUB_OUTPUT"
test "$(wc -l < "$tmp/calls" | tr -d ' ')" = 1
check_run 0 INPUT_ENV_NAME=prod INPUT_CONFIG="$DBLIFT_RELEASE_DIR/config.yml"
grep -q 'verified mode' "$GITHUB_STEP_SUMMARY"
grep -q 'migrate --env prod' "$tmp/calls"
grep -qx 'pending-count=0' "$GITHUB_OUTPUT"

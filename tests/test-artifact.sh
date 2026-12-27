#!/bin/bash
# Exercise both sides of the download boundary without GitHub credentials.
set -euo pipefail

export GITHUB_ACTION_PATH
GITHUB_ACTION_PATH=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export RUNNER_TEMP="$tmp/private files" GITHUB_OUTPUT="$tmp/outputs" GITHUB_STEP_SUMMARY="$tmp/summary"
mkdir "$RUNNER_TEMP"
export INPUT_WORKING_DIRECTORY="$tmp" INPUT_COMMAND=migrate INPUT_ARGS="" INPUT_PR_COMMENT=false INPUT_SUMMARY=true
export DBLIFT_RELEASE_DIR=artifact:123
unset DBLIFT_CHECK_DRIFT DBLIFT_ARTIFACT_DIR
script="$GITHUB_ACTION_PATH/scripts/run.sh"

python3 - "$GITHUB_ACTION_PATH/action.yml" <<'PY'
import sys, yaml
action = yaml.safe_load(open(sys.argv[1]))
steps = action["runs"]["steps"]
by_id = {step["id"]: step for step in steps if "id" in step}
download, = [s for s in steps if s.get("uses", "").startswith("actions/download-artifact@")]
assert steps.index(by_id["artifact"]) < steps.index(download) < steps.index(by_id["dblift"])
assert download.get("id") == "download"
assert "steps.download.outcome == 'failure' && '2'" in action["outputs"]["exit-code"]["value"]
assert download["if"] == "steps.artifact.outputs.id != ''"
assert download["with"] == {
    "artifact-ids": "${{ steps.artifact.outputs.id }}",
    "path": "${{ steps.artifact.outputs.path }}",
    "digest-mismatch": "error",
    "merge-multiple": True,
}
assert by_id["dblift"]["env"]["DBLIFT_ARTIFACT_DIR"] == download["with"]["path"]
for key in ("INPUT_COMMAND", "INPUT_ARGS", "INPUT_PR_COMMENT", "INPUT_VERSIONS", "INPUT_MARK_AS_EXECUTED"):
    assert by_id["artifact"]["env"][key] == by_id["dblift"]["env"][key]
PY

reject() {
  : > "$GITHUB_OUTPUT"
  if "$@" >/dev/null 2>&1; then echo "unexpected success" >&2; exit 1; fi
  grep -qx 'exit-code=2' "$GITHUB_OUTPUT"
  test ! -e "$RUNNER_TEMP/called"
  ! grep -Eq '^(path|id|release-directory|injected)=' "$GITHUB_OUTPUT"
}

for id in '' 0 -1 01 '1,2' '1 2' +3 1.2 '5 ' 9007199254740992 9999999999999999999999999 $'1\ninjected=yes'; do
  reject env DBLIFT_RELEASE_DIR="artifact:$id" bash "$script" prepare-artifact
done
for invalid in INPUT_ARGS=migrate INPUT_PR_COMMENT=true INPUT_COMMAND=info DBLIFT_CHECK_DRIFT=false; do
  reject env "$invalid" bash "$script" prepare-artifact
done
reject env INPUT_VERSIONS=43 INPUT_MARK_AS_EXECUTED=true bash "$script" prepare-artifact
reject env RUNNER_TEMP="$tmp/"$'bad\ninjected=yes' bash "$script" prepare-artifact
reject bash "$script"
DBLIFT_RELEASE_DIR=artifact:9007199254740991 bash "$script" prepare-artifact
grep -qx 'id=9007199254740991' "$GITHUB_OUTPUT"
: > "$GITHUB_OUTPUT"
bash "$script" prepare-artifact
grep -qx 'id=123' "$GITHUB_OUTPUT"
export DBLIFT_ARTIFACT_DIR
DBLIFT_ARTIFACT_DIR=$(sed -n 's/^path=//p' "$GITHUB_OUTPUT")
[[ -d "$DBLIFT_ARTIFACT_DIR" && "$DBLIFT_ARTIFACT_DIR" == "$RUNNER_TEMP"/* ]]
python3 -c 'import os; assert os.stat(os.environ["DBLIFT_ARTIFACT_DIR"]).st_mode & 0o777 == 0o700'
python3 -m venv --without-pip "$tmp/venv"
export PATH="$tmp/venv/bin:$PATH"
package=$(python3 -I -c 'import sysconfig; print(sysconfig.get_path("purelib"))')/dblift
mkdir -p "$package/core/seams" "$package/cli"
cat > "$package/core/seams/client_factory.py" <<'PY'
class Client:
    supports_verified_migrate = supports_verified_diff = True
def resolve_client_class():
    return Client
PY
cat > "$package/cli/main.py" <<'PY'
import os, sys
def main():
    open(os.path.join(os.environ["RUNNER_TEMP"], "called"), "w").close()
    assert os.environ["DBLIFT_RELEASE_DIR"] == os.environ["EXPECTED"]
    if "info" in sys.argv:
        print('{"migrations":[]}')
    else:
        print(os.environ["EXPECTED"])
        print("DBLift diff: clean (scripts=0, planned=0, drift=0)")
PY
reject bash "$script"

release="$DBLIFT_ARTIFACT_DIR/0123456789abcdef0123456789abcdef01234567"
mkdir -p "$release/refs"
touch "$release/approval.json" "$release/review.json"
reject bash "$script"
touch "$release/expected-key"
touch "$DBLIFT_ARTIFACT_DIR/.unexpected"
reject bash "$script"
rm "$DBLIFT_ARTIFACT_DIR/.unexpected"
for bad in .extra second; do
  mkdir "$DBLIFT_ARTIFACT_DIR/$bad"
  reject bash "$script"
  rmdir "$DBLIFT_ARTIFACT_DIR/$bad"
done
mv "$release" "$DBLIFT_ARTIFACT_DIR/invalid"
reject bash "$script"
mv "$DBLIFT_ARTIFACT_DIR/invalid" "$release"
ln -s "$tmp" "$release/refs/indirect"
reject bash "$script"
rm "$release/refs/indirect"

# Resolving a directory does not bypass the installed client capability check.
mv "$package/core/seams/client_factory.py" "$tmp/client_factory.py"
reject bash "$script"
mv "$tmp/client_factory.py" "$package/core/seams/client_factory.py"
for command in migrate diff; do
  : > "$GITHUB_OUTPUT"
  INPUT_COMMAND="$command" EXPECTED="$release" bash "$script" >/dev/null
  test -f "$RUNNER_TEMP/called"
  rm "$RUNNER_TEMP/called"
  grep -Fxq "release-directory=$release" "$GITHUB_OUTPUT"
  grep -q 'verified mode' "$GITHUB_STEP_SUMMARY"
  if grep -qF "$tmp" "$GITHUB_STEP_SUMMARY"; then exit 1; fi
done

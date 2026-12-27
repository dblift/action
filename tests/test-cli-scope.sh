#!/bin/bash
# Only the CLI may inherit the license, including probes and plan rendering.
set -euo pipefail
cd "$(dirname "$0")/.."
unset DBLIFT_LICENSE_KEY DBLIFT_BIN DBLIFT_RELEASE_DIR DBLIFT_CHECK_DRIFT GH_TOKEN INPUT_ARGS
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export GITHUB_ACTION_PATH="$PWD" RUNNER_TEMP="$tmp" INPUT_WORKING_DIRECTORY="$tmp"
export GITHUB_OUTPUT="$tmp/output" GITHUB_STEP_SUMMARY="$tmp/summary" INPUT_SUMMARY=true
export GITHUB_REPOSITORY=fixture/orders GITHUB_EVENT_PATH="$tmp/event" GH_BIN="$tmp/gh"
echo '{"pull_request":{"number":1}}' > "$GITHUB_EVENT_PATH"
python3 - <<'PY' > "$tmp/plan.sh"
import yaml
steps = yaml.safe_load(open("action.yml"))["runs"]["steps"]
for step in steps:
    env = step.get("env", {})
    if step.get("id") in ("plan", "dblift"):
        assert "DBLIFT_LICENSE_KEY" not in env, f"{step['name']} overrides the caller's key"
    else:
        assert env.get("DBLIFT_LICENSE_KEY") == "", f"{step['name']} inherits the caller's key"
print(next(step["run"] for step in steps if step.get("id") == "plan"))
PY

# Record process roles only. Forward helpers to the real tools, never to GitHub.
cat > "$tmp/spy" <<'SH'
#!/bin/bash
set -eu
tool=${0##*/}
if [[ $tool == dblift || ( $tool == python3 && ${2:-} == */verified.py ) ]]; then
    [[ ${DBLIFT_LICENSE_KEY:-} == "$(<"$RUNNER_TEMP/canary")" ]] || exit 91
    case " $* " in
        *" --mark-as-executed "*) role=mark; echo '{"success":true,"dry_run":false,"mark_status":"marked"}' ;;
        *" --dry-run "*) role=plan; echo '{}' > "$RUNNER_TEMP/plan.json" ;;
        *" info "*) role=info; echo '{"migrations":[]}' ;;
        *" diff "*) role=diff; echo 'DBLift diff: clean (scripts=0, planned=0, drift=0)' ;;
        *" validate "*) role=args ;;
        *) role=$tool ;;
    esac
    echo "$role" >> "$RUNNER_TEMP/seen"
    exit 0
fi
if [[ -n ${DBLIFT_LICENSE_KEY:-} ]]; then echo "$tool" >> "$RUNNER_TEMP/leaks"; fi
case "$tool" in
    gh) echo gh >> "$RUNNER_TEMP/seen"; exit 0 ;;
    python3)
        if [[ $1 == -c ]]; then role=parser; else role=${2##*/}; fi
        echo "$role" >> "$RUNNER_TEMP/seen" ;;
    *) echo "$tool" >> "$RUNNER_TEMP/seen" ;;
esac
PATH=$ORIGINAL_PATH exec "$tool" "$@"
SH
chmod +x "$tmp/spy"
for tool in dblift gh jq tee python3 awk; do ln -s "$tmp/spy" "$tmp/$tool"; done
export ORIGINAL_PATH="$PATH" PATH="$tmp:$PATH"
echo "test-$RANDOM-$RANDOM" > "$tmp/canary"
invoke() { DBLIFT_LICENSE_KEY="$(<"$tmp/canary")" bash "$1" >> "$tmp/log" 2>&1; }
for step in "$tmp/plan.sh" scripts/run.sh; do
    status=0
    DBLIFT_BIN="$tmp/dblift" INPUT_COMMAND=migrate invoke "$step" || status=$?
    [[ $status == 2 && ! -e $tmp/seen ]]
done
invoke "$tmp/plan.sh"
INPUT_COMMAND=migrate invoke scripts/run.sh
INPUT_ARGS=validate invoke scripts/run.sh
DBLIFT_RELEASE_DIR="$tmp" INPUT_COMMAND=diff invoke scripts/run.sh
DBLIFT_RELEASE_DIR="$tmp" INPUT_COMMAND=migrate invoke scripts/run.sh
INPUT_COMMAND=migrate INPUT_VERSIONS=43 INPUT_MARK_AS_EXECUTED=true invoke scripts/run.sh
if [[ -s $tmp/leaks ]]; then
    echo "Unexpected license inheritance:" >&2
    sort -u "$tmp/leaks" >&2
    exit 1
fi
if grep -Fqf "$tmp/canary" "$tmp/log" "$GITHUB_OUTPUT" "$GITHUB_STEP_SUMMARY"; then
    echo "Unexpected key in logs or outputs" >&2
    exit 1
fi
for role in dblift mark info plan args diff python3 parser diff-summary.py jq tee gh awk; do
    grep -qx "$role" "$tmp/seen" || { echo "Missing invocation of $role" >&2; exit 1; }
done

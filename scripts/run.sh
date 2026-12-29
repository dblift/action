#!/bin/bash
# Run the requested dblift command and report the result.
#
# INPUT_ARGS, when non-empty, is split like a shell command line (quotes
# supported) and passed to dblift; INPUT_COMMAND is then ignored. Otherwise
# INPUT_COMMAND must name one of migrate, validate, info, diff, plan or preflight.
# There is no default and no composite pipeline: with neither set, this script
# exits 2 rather than guessing at a command that might apply migrations.
#
# dblift is installed by scripts/install.sh in an earlier composite step; this
# script consumes an already-installed dblift and never installs anything.
#
# Reads INPUT_COMMAND, INPUT_ARGS, INPUT_PR_COMMENT, INPUT_WORKING_DIRECTORY, INPUT_ENV_NAME,
# INPUT_CONFIG, INPUT_SCRIPTS and INPUT_SUMMARY from the environment (as set
# by the composite action from its inputs), plus the runner-provided
# GITHUB_OUTPUT, GITHUB_STEP_SUMMARY and RUNNER_TEMP.
#
# Test-only hook, not used in production:
#   DBLIFT_BIN - dblift executable to invoke (default: dblift)
set +x
set -euo pipefail

artifact_id=""
if [[ "${DBLIFT_RELEASE_DIR:-}" == artifact:* ]]; then
  artifact_id=${DBLIFT_RELEASE_DIR#artifact:}
fi

cli=("${DBLIFT_BIN:-dblift}")

# The exit-code and pending-count outputs are part of the Action's contract on
# every path, including the early failures below (bad working-directory, no
# command). Without this trap, `continue-on-error: true` consumers would read
# an empty string instead of a status exactly on the paths where they need it.
outputs_written=0
write_outputs_on_exit() {
  local status=$?
  if [ "$outputs_written" -eq 0 ]; then
    {
      echo "exit-code=${status}"
      echo "pending-count="
    } >> "$GITHUB_OUTPUT"
  fi
}
trap write_outputs_on_exit EXIT

# shellcheck source=cli.sh
source "${BASH_SOURCE[0]%/*}/cli.sh"

# Validate before artifact download or a PR preview, and again in the run step.
rehearse=${INPUT_REHEARSE_ROLLBACK-false}
if [[ "$rehearse" != false && ( "$rehearse" != true || "${INPUT_COMMAND:-}" != preflight ||
      -n "${INPUT_ARGS:-}" || -n "${DBLIFT_RELEASE_DIR+x}${DBLIFT_CHECK_DRIFT+x}" ) ]]; then
  echo "rehearse-rollback requires command: preflight without args or verified migration settings." >&2
  exit 2
fi
mark=${INPUT_MARK_AS_EXECUTED-false}
if [[ "$mark" != false || -n "${INPUT_VERSIONS:-}" ]]; then
  if [[ "$mark" != true || -z "${INPUT_VERSIONS:-}" || "${INPUT_COMMAND:-}" != migrate ||
        -n "${INPUT_ARGS:-}" || "${INPUT_PR_COMMENT:-false}" != false ||
        -n "${DBLIFT_RELEASE_DIR+x}" || "${DBLIFT_CHECK_DRIFT-true}" != true ]]; then
    echo "Use versions with mark-as-executed: true and command: migrate. Do not set args, pr-comment, DBLIFT_RELEASE_DIR or disable drift checks." >&2
    exit 2
  fi
  for value in "${INPUT_ENV_NAME:-}" "${INPUT_CONFIG:-}" "${INPUT_SCRIPTS:-}"; do
    if [[ "$value" == -* || "$value" == *$'\n'* || "$value" == *$'\r'* ]]; then
      echo "Invalid environment, config or scripts input for verified marking." >&2
      exit 2
    fi
  done
  export DBLIFT_CHECK_DRIFT=true
fi
if [[ "${1:-}" == prepare-artifact && "${DBLIFT_RELEASE_DIR:-}" != artifact:* ]]; then
  outputs_written=1
  exit 0
fi

# Even an empty value means the workflow requires a verified command.
if [ "${DBLIFT_RELEASE_DIR+x}" ]; then
  if [[ "$DBLIFT_RELEASE_DIR" == artifact:* ]]; then
    # download-artifact parses IDs as JavaScript numbers.
    if [[ ! "$artifact_id" =~ ^[1-9][0-9]{0,15}$ ]] || (( artifact_id > 9007199254740991 )); then
      echo "DBLIFT_RELEASE_DIR requires one positive artifact ID." >&2
      exit 2
    fi
  elif [[ "$DBLIFT_RELEASE_DIR" != /* || ! -d "$DBLIFT_RELEASE_DIR" ]]; then
    echo "DBLIFT_RELEASE_DIR must name an absolute release directory." >&2
    exit 2
  fi
  if [[ ( "${INPUT_COMMAND:-}" != migrate && "${INPUT_COMMAND:-}" != diff ) || -n "${INPUT_ARGS:-}" || "${INPUT_PR_COMMENT:-false}" != false ]]; then
    echo "DBLIFT_RELEASE_DIR requires command: migrate or diff without args or pr-comment." >&2
    exit 2
  fi
fi
if [ "${DBLIFT_CHECK_DRIFT+x}" ]; then
  if [[ "$DBLIFT_CHECK_DRIFT" != true || "${INPUT_COMMAND:-}" != migrate || -n "${INPUT_ARGS:-}" || "${INPUT_PR_COMMENT:-false}" != false ]]; then
    echo "DBLIFT_CHECK_DRIFT=true requires command: migrate without args or pr-comment." >&2
    exit 2
  fi
fi
if [[ "${1:-}" == prepare-artifact ]]; then
  if [[ "$RUNNER_TEMP" != /* || "$RUNNER_TEMP" == *$'\n'* || "$RUNNER_TEMP" == *$'\r'* ]]; then
    echo "Invalid runner temporary directory." >&2
    exit 2
  fi
  directory=$(mktemp -d "$RUNNER_TEMP/dblift-release.XXXXXXXX")
  printf 'id=%s\npath=%s\n' "$artifact_id" "$directory" >> "$GITHUB_OUTPUT"
  outputs_written=1
  exit 0
fi
if [ -n "$artifact_id" ]; then
  DBLIFT_RELEASE_DIR=$(python3 -I "$GITHUB_ACTION_PATH/scripts/release-directory.py")
  export DBLIFT_RELEASE_DIR
fi
verified="${DBLIFT_RELEASE_DIR+x}${DBLIFT_CHECK_DRIFT+x}"
if [ -n "$verified" ]; then
  cli=(python3 -I "$GITHUB_ACTION_PATH/scripts/verified.py" "$INPUT_COMMAND")
fi

# --- 1. Move into the working directory --------------------------------------

cd "${INPUT_WORKING_DIRECTORY:-}"

# --- 2/3. Build and run the command, streaming and capturing its output -----

capture_file="$RUNNER_TEMP/dblift-run-output.log"
: > "$capture_file"

exit_code=0
ran_commands=""

run_review() {
  local response review_file exit_code=0
  review_file=$(mktemp "$RUNNER_TEMP/dblift-review.XXXXXXXX")
  response=$(mktemp "$RUNNER_TEMP/dblift-report.XXXXXXXX")
  unset GH_TOKEN GITHUB_TOKEN
  invoke_cli "$@" --output "$response" > /dev/null 2>&1 || exit_code=$?
  if ! python3 -I "$GITHUB_ACTION_PATH/scripts/review.py" "$INPUT_COMMAND" "$exit_code" < "$response" > "$review_file" 2>/dev/null; then
    echo "DBLift $INPUT_COMMAND: report unavailable" > "$review_file"
    cat "$review_file" >&2
    if [[ "$exit_code" == 0 ]]; then exit_code=2; fi
  fi
  rm -f "$response"
  printf 'exit-code=%s\nreview=%s\n' "$exit_code" "$review_file" >> "$GITHUB_OUTPUT"
  outputs_written=1
  if [[ "${INPUT_SUMMARY:-}" == true && -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    cat "$review_file" >> "$GITHUB_STEP_SUMMARY"
  fi
  exit "$exit_code"
}

run_dblift() {
  local cmd=("${cli[0]}" "$@")
  if [ -n "${INPUT_ENV_NAME:-}" ]; then
    cmd+=(--env "$INPUT_ENV_NAME")
  fi
  if [ -n "${INPUT_CONFIG:-}" ]; then
    cmd+=(--config "$INPUT_CONFIG")
  fi
  if [ -n "${INPUT_SCRIPTS:-}" ]; then
    cmd+=(--scripts "$INPUT_SCRIPTS")
  fi

  if [ -n "$ran_commands" ]; then
    ran_commands="${ran_commands}
${cmd[*]}"
  else
    ran_commands="${cmd[*]}"
  fi

  # --log-dir routes dblift's own log file into the runner temp directory.
  # The CLI defaults to a relative ./logs, which would leave a stray
  # directory inside the caller's checkout on every run. It is inserted at
  # invocation time so the step summary shows the command the user asked for.
  cmd=("${cli[@]}" --log-dir "$RUNNER_TEMP/dblift-logs" "${cmd[@]:1}")
  case "${#extra_args[@]}:$1" in
    0:plan|0:preflight) run_review "${cmd[@]}" ;;
  esac
  if [[ "$mark" == true ]]; then
    # Never forward private CLI output. Require explicit confirmation of the mark.
    local response status
    response=$(invoke_cli "${cmd[@]}" --versions "$INPUT_VERSIONS" --mark-as-executed --format json 2>/dev/null) || exit_code=$?
    status=$(jq -ser 'select(length == 1) | .[0] |
      if .success == true and .dry_run == false and (.mark_status == "marked" or .mark_status == "already_marked")
      then .mark_status
      elif .success == false and (.mark_status == "unknown" or .mark_status == "committed")
      then .mark_status else empty end' <<< "$response" 2>/dev/null) || status=""
    case "$exit_code:$status" in
      0:marked|0:already_marked) mark_report="DBLift mark: $status" ;;
      *:committed|*:unknown) mark_report="DBLift mark: $status. Inspect the lock, history and receipt before retrying." ;;
      *) mark_report="DBLift mark unconfirmed. Check the installed client, selected versions, reference and target history before retrying." ;;
    esac
    if [[ "$status" != marked && "$status" != already_marked && "$exit_code" == 0 ]]; then exit_code=2; fi
    echo "$mark_report"
    return
  fi
  if [ "${DBLIFT_RELEASE_DIR+x}" ] && [ "$1" = diff ]; then
    # Only a single validated result may reach the summary. A successful
    # process without a valid report cannot certify the comparison.
    invoke_cli "${cmd[@]}" > "$capture_file" || exit_code=$?
    if ! diff_report=$(python3 -I "$GITHUB_ACTION_PATH/scripts/diff-summary.py" "$exit_code" < "$capture_file"); then
      diff_report="DBLift diff: unavailable"
      if [ "$exit_code" -eq 0 ]; then exit_code=2; fi
    fi
    echo "$diff_report"
    return
  fi

  set +e
  invoke_cli "${cmd[@]}" 2>&1 | tee -a "$capture_file"
  exit_code="${PIPESTATUS[0]}"
  set -e
}

# Shell-style tokenization: quoted arguments (e.g. --description "add users
# table") and multi-line values survive intact, and an unbalanced quote fails
# loudly instead of silently corrupting the command line. python3 is guaranteed
# by the setup-python step that precedes this script.
extra_args=()
if [ -n "${INPUT_ARGS:-}" ]; then
  if ! parsed_args=$(printf '%s' "$INPUT_ARGS" | python3 -c '
import shlex, sys
print("\n".join(shlex.split(sys.stdin.read())))
'); then
    echo "run.sh: could not parse 'args' (unbalanced quote?): ${INPUT_ARGS}" >&2
    exit 2
  fi
  if [ -n "$parsed_args" ]; then
    while IFS= read -r arg_token; do
      extra_args+=("$arg_token")
    done <<< "$parsed_args"
  fi
fi

if [ "${#extra_args[@]}" -gt 0 ]; then
  run_dblift "${extra_args[@]}"
else
  case "${INPUT_COMMAND:-}" in
    plan|preflight)
      review_args=("$INPUT_COMMAND" --format json)
      if [[ "$rehearse" == true ]]; then review_args+=(--rehearse-rollback); fi
      run_dblift "${review_args[@]}"
      ;;
    migrate|validate|info|diff)
      if [[ "$INPUT_COMMAND" == diff && "${INPUT_PR_COMMENT:-false}" != false ]]; then
        echo "command: diff does not support pr-comment." >&2
        exit 2
      fi
      run_dblift "$INPUT_COMMAND"
      ;;
    "")
      echo "run.sh: no command given (valid values: migrate, validate, info, diff, plan, preflight); alternatively set 'args' to pass raw arguments to the dblift CLI" >&2
      exit 2
      ;;
    *)
      echo "run.sh: unknown command '${INPUT_COMMAND:-}' (valid values: migrate, validate, info, diff, plan, preflight)" >&2
      exit 2
      ;;
  esac
fi

# --- 4. Compute pending-count, independently of the run above ---------------
# The probe rebuilds its own `dblift info` command from the working directory
# plus --env, --config and --scripts, so it is only run when the command came
# from INPUT_COMMAND: with raw `args` the probe cannot replicate arbitrary
# flags and would silently count against the wrong project. In that case
# pending-count stays empty, which the docs state. Probe failures are reported
# to stderr rather than swallowed -- an empty pending-count must be
# diagnosable from the log.

pending_count=""

if [[ "$mark" == true || ( "${INPUT_COMMAND:-}" == diff && "${#extra_args[@]}" == 0 ) ]]; then
  : # Neither a verified mark nor a comparison needs a second CLI command.
elif [ -n "$verified" ] && [ "$exit_code" -ne 0 ]; then
  echo "run.sh: skipping pending-count after failed verified migration" >&2
elif [ "${#extra_args[@]}" -gt 0 ]; then
  echo "run.sh: pending-count is not computed when 'args' is set (the probe cannot replicate raw arguments)" >&2
else
  probe_cmd=("${cli[@]}" --log-dir "$RUNNER_TEMP/dblift-logs" info --format json)
  if [ -n "${INPUT_ENV_NAME:-}" ]; then
    probe_cmd+=(--env "$INPUT_ENV_NAME")
  fi
  if [ -n "${INPUT_CONFIG:-}" ]; then
    probe_cmd+=(--config "$INPUT_CONFIG")
  fi
  if [ -n "${INPUT_SCRIPTS:-}" ]; then
    probe_cmd+=(--scripts "$INPUT_SCRIPTS")
  fi

  if ! info_json=$(invoke_cli "${probe_cmd[@]}"); then
    echo "run.sh: pending-count probe failed: 'dblift info --format json' exited non-zero" >&2
  elif ! parsed=$(printf '%s' "$info_json" | jq '[.migrations[] | select(.status == "PENDING")] | length' 2>&1); then
    echo "run.sh: pending-count probe failed: could not parse 'dblift info' output as JSON: $parsed" >&2
  else
    pending_count="$parsed"
  fi
fi

# --- 5. Write outputs ---------------------------------------------------------

{
  echo "exit-code=${exit_code}"
  echo "pending-count=${pending_count}"
  if [ -n "$artifact_id" ] && [ "$exit_code" -eq 0 ]; then
    printf 'release-directory=%s\n' "$DBLIFT_RELEASE_DIR"
  fi
} >> "$GITHUB_OUTPUT"
outputs_written=1

# --- 6. Write the step summary -----------------------------------------------

# Reads content on stdin and prints the Markdown fence to wrap it in: one
# backtick longer than the longest run of backticks the content holds, and
# never shorter than three. Per CommonMark a fenced block is only closed by a
# run of backticks at least as long as the one that opened it, so a fixed
# three-backtick fence is broken out of by any content that contains a fence
# of its own -- and both blocks below wrap content this script does not
# control (raw dblift output, and the caller's own `args`).
fence_for() {
  local longest len

  longest=$(awk '
    {
      run = 0
      for (i = 1; i <= length($0); i++) {
        if (substr($0, i, 1) == "`") {
          run++
          if (run > max) max = run
        } else {
          run = 0
        }
      }
    }
    END { print max + 0 }
  ')

  len=3
  if [ "$((longest + 1))" -gt "$len" ]; then
    len=$((longest + 1))
  fi

  printf '%*s' "$len" '' | tr ' ' '`'
}

if [ "${INPUT_SUMMARY:-}" = "true" ] && [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  # A protected invocation may include private paths in flags or output.
  if [ -n "$verified" ]; then
    {
      echo "### dblift $INPUT_COMMAND (verified mode)"
      echo
      echo "**Exit status:** ${exit_code}"
      echo
      if [[ "$mark" == true ]]; then
        echo "$mark_report"
      elif [ "$INPUT_COMMAND" = diff ]; then
        echo "$diff_report"
      else
        echo "See the migration step log for details."
      fi
    } >> "$GITHUB_STEP_SUMMARY"
    exit "$exit_code"
  fi

  command_fence=$(printf '%s\n' "$ran_commands" | fence_for)
  output_fence=$(fence_for < "$capture_file")

  {
    echo "### dblift"
    echo
    echo "**Command:**"
    echo "$command_fence"
    echo "$ran_commands"
    echo "$command_fence"
    echo
    echo "**Exit status:** ${exit_code}"
    echo
    if [ "${INPUT_COMMAND:-}" != diff ] || [ "${#extra_args[@]}" -gt 0 ]; then
      echo "**Pending migrations:** ${pending_count}"
      echo
    fi
    echo "**Output:**"
    echo "$output_fence"
    cat "$capture_file"
    echo "$output_fence"
  } >> "$GITHUB_STEP_SUMMARY"
fi

# --- 7. Exit with the dblift exit status -------------------------------------

exit "$exit_code"

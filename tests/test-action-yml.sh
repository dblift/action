#!/bin/bash
set -euo pipefail

# Test action.yml structure and defaults
repo_root=$(cd "$(dirname "$0")/.." && pwd)

# First, verify YAML parses
python3 -c "import yaml,sys; yaml.safe_load(open('${repo_root}/action.yml'))" || {
  echo "ERROR: action.yml does not parse as valid YAML" >&2
  exit 1
}

# Now validate the structure with Python
python3 << EOF
import yaml
import sys

repo_root = "${repo_root}"

with open(f"{repo_root}/action.yml") as f:
    action = yaml.safe_load(f)

# Expected inputs with their defaults. 'command' maps to None: it must
# declare no default at all, so the Action never runs a destructive command
# the caller did not name.
expected_inputs = {
    'command': None,
    'args': '',
    'versions': '',
    'mark-as-executed': 'false',
    'rehearse-rollback': 'false',
    'packages': '',
    'version': '',
    'extras': 'postgresql',
    'python-version': '3.11',
    'working-directory': '.',
    'env-name': '',
    'config': '',
    'scripts': '',
    'index-url': '',
    'summary': 'true',
    'pr-comment': 'false',
}

# Expected outputs
expected_outputs = {
    'release-directory',
    'exit-code',
    'pending-count',
    'sql',
}

# Verify metadata
if action.get('name') != 'DBLift':
    print("ERROR: name is not 'DBLift'", file=sys.stderr)
    sys.exit(1)

if action.get('author') != 'DBLift':
    print("ERROR: author is not 'DBLift'", file=sys.stderr)
    sys.exit(1)

if action.get('branding', {}).get('icon') != 'database':
    print("ERROR: branding icon is not 'database'", file=sys.stderr)
    sys.exit(1)

if action.get('branding', {}).get('color') != 'blue':
    print("ERROR: branding color is not 'blue'", file=sys.stderr)
    sys.exit(1)

if action.get('runs', {}).get('using') != 'composite':
    print("ERROR: runs.using is not 'composite'", file=sys.stderr)
    sys.exit(1)

# Verify all inputs present and have correct defaults
inputs = action.get('inputs', {})
for input_name, expected_default in expected_inputs.items():
    if input_name not in inputs:
        print(f"ERROR: input '{input_name}' is missing", file=sys.stderr)
        sys.exit(1)

    actual_default = inputs[input_name].get('default')
    if actual_default != expected_default:
        print(
            f"ERROR: input '{input_name}' has default '{actual_default}' but expected '{expected_default}'",
            file=sys.stderr
        )
        sys.exit(1)

# Verify no extra inputs
actual_input_names = set(inputs.keys())
if actual_input_names != set(expected_inputs.keys()):
    extra = actual_input_names - set(expected_inputs.keys())
    if extra:
        print(f"ERROR: unexpected inputs: {', '.join(extra)}", file=sys.stderr)
        sys.exit(1)

# Verify all outputs present
outputs = action.get('outputs', {})
actual_output_names = set(outputs.keys())
if actual_output_names != expected_outputs:
    missing = expected_outputs - actual_output_names
    extra = actual_output_names - expected_outputs
    if missing:
        print(f"ERROR: missing outputs: {', '.join(missing)}", file=sys.stderr)
        sys.exit(1)
    if extra:
        print(f"ERROR: unexpected outputs: {', '.join(extra)}", file=sys.stderr)
        sys.exit(1)

# Verify output values reference the correct step with matching field name
expected_output_steps = {
    'release-directory': 'dblift',
    'exit-code': 'dblift',
    'pending-count': 'dblift',
    'sql': 'plan',
}
for output_name in expected_outputs:
    output = outputs[output_name]
    value = output.get('value', '')
    expected_ref = f'steps.{expected_output_steps[output_name]}.outputs.{output_name}'
    if expected_ref not in value:
        print(
            f"ERROR: output '{output_name}' value does not contain '{expected_ref}' (got: {value})",
            file=sys.stderr
        )
        sys.exit(1)

print("action.yml validation passed")
sys.exit(0)

EOF

# Older Action tags can ignore newer inputs or omit the verification checks.
# Keep the copyable examples pinned to a reviewed, compatible revision.
python3 - "$repo_root/README.md" <<'PYTHON'
import re
import sys
from pathlib import Path
import yaml

examples = re.findall(r"```yaml\n(.*?)```", Path(sys.argv[1]).read_text(), re.S)
for example in examples:
    yaml.safe_load(example)
    if "dblift/action@" in example and "dblift/action@236ff41c8f855cc236584bb91aa45bddb5d1703d" not in example:
        sys.exit("README example must use a compatible Action revision")
PYTHON

# Verify LICENSE is Apache 2.0 text
if ! grep -q "Licensed under the Apache License, Version 2.0" "${repo_root}/LICENSE"; then
  echo "ERROR: LICENSE does not contain Apache 2.0 text" >&2
  exit 1
fi

if ! grep -q "Copyright 2026 DBLift" "${repo_root}/LICENSE"; then
  echo "ERROR: LICENSE does not have correct copyright holder" >&2
  exit 1
fi

exit 0

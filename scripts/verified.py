"""Verify support and run the installed CLI in the same isolated interpreter."""

import os
import re
import sys

command = sys.argv.pop(1)

try:
    from dblift.cli.main import main
    from dblift.core.seams.client_factory import resolve_client_class

    client = resolve_client_class()
except ImportError:
    client = None

for variable, capability in (
    ("DBLIFT_RELEASE_DIR", f"supports_verified_{command}"),
    ("DBLIFT_CHECK_DRIFT", "supports_drift_check"),
):
    if variable in os.environ and getattr(client, capability, False) is not True:
        print(
            f"{variable} requires a DBLift installation that supports verified {command}.",
            file=sys.stderr,
        )
        sys.exit(2)

if "--mark-as-executed" in sys.argv:
    if getattr(client, "supports_verified_mark", False) is not True:
        sys.exit(2)
    versions = os.environ["INPUT_VERSIONS"].split(",")
    # Match the CLI's canonical version identifiers. Numeric segments use dots.
    if len(set(versions)) != len(versions) or any(
        not re.fullmatch(r"[0-9][A-Za-z0-9]*(?:[._][A-Za-z0-9]+)*", v)
        or ("_" in v and not re.search("[A-Za-z]", v))
        for v in versions
    ):
        sys.exit(2)

sys.argv[0] = "dblift"
sys.exit(main())

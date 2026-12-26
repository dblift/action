"""Verify support and run the installed CLI in the same isolated interpreter."""

import os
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

sys.argv[0] = "dblift"
sys.exit(main())

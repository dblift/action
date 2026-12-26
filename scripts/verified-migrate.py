"""Verify support and run the installed CLI in the same isolated interpreter."""

import sys

try:
    from dblift.cli.main import main
    from dblift.core.seams.client_factory import resolve_client_class

    supported = getattr(resolve_client_class(), "supports_verified_migrate", False)
except ImportError:
    supported = False

if supported is not True:
    print(
        "DBLIFT_RELEASE_DIR requires a DBLift installation that supports verified migrations.",
        file=sys.stderr,
    )
    sys.exit(2)

sys.argv[0] = "dblift"
sys.exit(main())

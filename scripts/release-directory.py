"""Resolve the downloaded directory. The verified CLI checks the release itself."""

import os
import re
import sys
from pathlib import Path


def release_directory():
    root = Path(os.environ["DBLIFT_ARTIFACT_DIR"])
    if (
        not root.is_absolute()
        or root.parent != Path(os.environ["RUNNER_TEMP"])
        or root.is_symlink()
        or "\r" in str(root)
        or "\n" in str(root)
    ):
        raise ValueError
    (release,) = root.iterdir()
    if (
        not re.fullmatch(r"[0-9a-f]{40}(?:[0-9a-f]{24})?", release.name)
        or any(entry.is_symlink() for entry in root.rglob("*"))
        or not (release / "refs").is_dir()
        or not all((release / name).is_file() for name in ("approval.json", "review.json", "expected-key"))
    ):
        raise ValueError
    return release


try:
    print(release_directory())
except (KeyError, OSError, ValueError):
    print("DBLIFT_RELEASE_DIR requires one release directory in the artifact.", file=sys.stderr)
    sys.exit(2)

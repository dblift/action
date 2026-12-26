"""Accept one verified result matching the CLI exit code. Discard other log text."""

import re
import sys

reports = [line.rstrip("\n") for line in sys.stdin if line.startswith("DBLift diff:")]
if len(reports) != 1:
    sys.exit(2)

report = reports[0]
exit_code = sys.argv[1]
if report == "DBLift diff: unavailable" and exit_code == "1":
    print(report)
    sys.exit(0)

count = r"(0|[1-9][0-9]*)"
match = re.fullmatch(
    rf"DBLift diff: (clean|pending|drift) \(scripts={count}, planned={count}, drift={count}\)",
    report,
)
if not match:
    sys.exit(2)

status, scripts, planned, drift = match.groups()
if scripts == "0" and planned != "0":
    sys.exit(2)
expected = "drift" if drift != "0" else "pending" if scripts != "0" else "clean"
if status != expected or exit_code != ("1" if status == "drift" else "0"):
    sys.exit(2)

print(report)

"""Render the public fields of one DBLift review report from stdin."""

import json
import os
import re
import sys
from collections import Counter


SEVERITIES = ("error", "warning", "info")
PHASE_STATUSES = ("PASS", "FAIL", "SKIPPED")
TOKEN = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,119}")
DISPLAY_LIMIT = 20


def json_object(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError
    return result


def reject_constant(_):
    raise ValueError


def count(value):
    if type(value) is not int or value < 0:
        raise ValueError
    return value


def rows(value):
    if not isinstance(value, list) or any(not isinstance(item, dict) for item in value):
        raise ValueError
    return value


def append_tokens(lines, label, values, *, basenames=False):
    tokens = {}
    for value in values:
        if isinstance(value, str):
            if basenames:
                value = value.replace("\\", "/").rsplit("/", 1)[-1]
            if TOKEN.fullmatch(value):
                tokens[value] = None
    if tokens:
        visible = ", ".join(f"`{value}`" for value in list(tokens)[:DISPLAY_LIMIT])
        omitted = len(tokens) - DISPLAY_LIMIT
        suffix = f" (+{omitted} more)" if omitted > 0 else ""
        lines.append(f"- {label}: {visible}{suffix}")


def preflight_phases(metadata, success):
    phases = {}
    for phase in rows(metadata["phases"]):
        name, status = phase["name"], phase["status"]
        if not isinstance(name, str) or name in phases or status not in PHASE_STATUSES:
            raise ValueError
        if success and status == "FAIL":
            raise ValueError
        phases[name] = phase
    if success and phases.get("plan", {}).get("status") != "PASS":
        raise ValueError
    return phases


def render_preflight(lines, metadata, findings, success):
    phases = preflight_phases(metadata, success)
    plan = phases.get("plan")
    replay = phases.get("replay", {}).get("status", "NOT RUN")
    rollback = phases.get("rollback", {}).get("status", "NOT RUN")
    if rollback in ("PASS", "FAIL") and replay != "PASS":
        raise ValueError

    pending = None
    if plan is not None:
        planned = plan["metadata"]
        pending = count(planned["pending"]) + count(planned["repeatables_pending"])
    lines.append(f"- Pending migrations: {pending if pending is not None else 'Unavailable'}")
    pending_files = (
        item.get("file")
        for item in findings
        if item.get("code") in ("plan.pending", "plan.repeatable_pending")
    )
    append_tokens(lines, "Pending scripts", pending_files, basenames=True)
    lines.extend((f"- Replay: **{replay}**", f"- Rollback: **{rollback}**"))
    replayed = metadata.get("replayed_scripts", [])
    if not isinstance(replayed, list) or (replayed and replay not in ("PASS", "FAIL")):
        raise ValueError
    append_tokens(lines, "Replayed scripts", replayed, basenames=True)
    undo_results = phases.get("rollback", {}).get("metadata", {}).get("results", [])
    if undo_results and rollback == "SKIPPED":
        raise ValueError
    undo_scripts = (
        migration.get("script")
        for result in rows(undo_results)
        for migration in rows(result.get("migrations", []))
    )
    append_tokens(lines, "Undo scripts", undo_scripts, basenames=True)
    return pending


def render(command, cli_exit):
    report = json.load(sys.stdin, object_pairs_hook=json_object, parse_constant=reject_constant)
    success = cli_exit == 0
    if report["command"] != command or report["success"] is not success:
        raise ValueError
    metadata = report["metadata"]
    if metadata.get("success", success) is not success:
        raise ValueError
    findings = rows(report["findings"])
    totals = Counter(item["severity"] for item in findings)
    if totals.keys() - SEVERITIES:
        raise ValueError
    summary = report["summary"]
    if any(count(summary[severity]) != totals[severity] for severity in SEVERITIES):
        raise ValueError

    verdict = "PASS" if success else "FAIL"
    lines = [f"## DBLift {command}", "", f"**{verdict}**", ""]
    lines.append(f"- Errors: {totals['error']} · Warnings: {totals['warning']}")
    if command == "plan":
        migrations = rows(metadata["pending"]) + rows(metadata["repeatables_pending"])
        scripts = [item["script"] for item in migrations]
        if any(not isinstance(script, str) for script in scripts):
            raise ValueError
        pending = len(scripts)
        lines.append(f"- Pending migrations: {pending}")
        append_tokens(lines, "Pending scripts", scripts, basenames=True)
    else:
        pending = render_preflight(lines, metadata, findings, success)
    # Keep warnings and errors visible even when the report has many informational findings.
    for severity in SEVERITIES:
        codes = (item.get("code") for item in findings if item["severity"] == severity)
        append_tokens(lines, f"{severity.capitalize()} rules", codes)
    return pending, "\n".join(lines)


def main():
    pending, markdown = None, ""
    try:
        command, cli_exit = sys.argv[1:]
        if command not in ("plan", "preflight"):
            raise ValueError
        pending, markdown = render(command, count(int(cli_exit)))
    except (AttributeError, KeyError, OSError, RecursionError, TypeError, ValueError):
        pass

    output = os.environ.get("GITHUB_OUTPUT")
    if output:
        try:
            with open(output, "a", encoding="utf-8") as stream:
                stream.write(f"pending-count={pending if pending is not None else ''}\n")
        except OSError:
            return 2
    if markdown:
        print(markdown)
        return 0
    return 2


if __name__ == "__main__":
    sys.exit(main())

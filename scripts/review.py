"""Render the public fields of one DBLift review report from stdin."""

import json
import os
import re
import subprocess
import sys
from collections import Counter
from functools import lru_cache
from pathlib import Path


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


def token(value):
    return value if isinstance(value, str) and TOKEN.fullmatch(value) else ""


def basename(value):
    return token(value.replace("\\", "/").rsplit("/", 1)[-1]) if isinstance(value, str) else ""


def quantity(number, noun):
    return f"{number} {noun}{'' if number == 1 else 's'}"


def limited(values, limit=DISPLAY_LIMIT):
    result = list(values[:limit])
    if len(values) > limit:
        result.append(f"(+{len(values) - limit} more)")
    return result


def details(title, body):
    return ["", "<details>", f"<summary>{title}</summary>", "", *body, "", "</details>"]


def git(root, *args):
    return subprocess.check_output(
        ["git", "-C", str(root), *args], stderr=subprocess.DEVNULL, text=True
    ).strip()


@lru_cache(maxsize=1)
def checkout():
    root = Path(os.environ["GITHUB_WORKSPACE"]).resolve()
    sha = os.environ["GITHUB_SHA"]
    if not re.fullmatch(r"[0-9a-f]{40}", sha) or git(root, "rev-parse", "HEAD") != sha:
        raise ValueError
    if Path(git(root, "rev-parse", "--show-toplevel")).resolve() != root:
        raise ValueError
    repo = os.getenv("GITHUB_REPOSITORY", "").split("/")
    prefix = ""
    if (len(repo) == 2 and all(token(part) for part in repo)
            and os.getenv("GITHUB_SERVER_URL", "https://github.com") == "https://github.com"):
        prefix = f"https://github.com/{'/'.join(repo)}/blob/{sha}/"
    return root, prefix


@lru_cache(maxsize=DISPLAY_LIMIT * 3)
def source(file):
    # Compare the checked-out file with its committed blob before referring to a PR location.
    if not isinstance(file, str) or not file.lower().endswith(".sql"):
        return None
    try:
        root, prefix = checkout()
        path = Path.cwd() / file
        relative = path.relative_to(root)
        if (path.resolve() != path or len(str(relative)) > 240
                or any(not token(part) for part in relative.parts)):
            return None
        entry = git(root, "ls-tree", "HEAD", "--", str(relative))
        if not entry.startswith(("100644 blob ", "100755 blob ")) or not path.is_file():
            return None
        if entry.split()[2] != git(root, "hash-object", "--no-filters", "--", str(relative)):
            return None
        with path.open("rb") as data:
            line_count = sum(1 for _ in data)
        return relative.as_posix(), prefix + relative.as_posix() if prefix else "", line_count
    except (KeyError, OSError, ValueError, RuntimeError, subprocess.SubprocessError):
        return None


# Only structured rule IDs select public copy. Messages can contain SQL or connection details.
RULES = {
    "rename-column": ("Column rename. Coordinate the application cutover.", "Readers and writers using the old column name will break after the rename."),
    "pg-missing-lock-timeout": ("Set a lock wait limit.", "The check found no earlier lock timeout. A busy table can delay the migration and queue other requests."),
    "drop-table": ("Review the data loss before merging.", "Dropping the table deletes its rows. Confirm the intended change and recovery plan."),
    "impact.drop.data-loss": ("Review the data loss before merging.", "The impact analysis identified a destructive drop. Check which data must be preserved."),
    "plan.sql_validation_failed": ("Resolve the SQL validation findings.", "The planned SQL failed validation. Correct the reported issues and rerun the plan."),
    "preflight.replay": ("Fix the forward migration and rerun preflight.", "The database rehearsal failed during forward replay. Check the script and its prerequisites."),
    "preflight.rollback": ("Fix the undo script and rehearse both directions.", "The rollback rehearsal failed. Check the undo target against the objects created by the forward migration."),
}


def location(file, line=None):
    name = basename(file)
    resolved = source(file) if name else None
    valid_line = resolved and type(line) is int and 0 < line <= resolved[2]
    label = f"`{name}`" if name else ""
    if resolved and valid_line:
        label += f" · line {line}"
    if resolved and resolved[1]:
        anchor = f"#L{line}" if valid_line else ""
        label = f"[{label}]({resolved[1]}{anchor})"
    return label, resolved[0] if resolved and valid_line else None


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


def rehearsal(metadata, findings, success):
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
    scripts = [item.get("file") for item in findings
               if item.get("code") in ("plan.pending", "plan.repeatable_pending")]
    replayed = metadata.get("replayed_scripts", [])
    if not isinstance(replayed, list) or (replayed and replay not in ("PASS", "FAIL")):
        raise ValueError
    results = phases.get("rollback", {}).get("metadata", {}).get("results", [])
    if results and rollback == "SKIPPED":
        raise ValueError
    undos = [migration.get("script") for result in rows(results)
             for migration in rows(result.get("migrations", []))]
    return pending, scripts, {"Replay": (replay, replayed), "Rollback": (rollback, undos)}


def diagnostic(finding):
    code = token(finding.get("code"))
    rule = f"`{code}`" if code else "Unidentified rule"
    generic = (f"Review the {rule} finding.", "Inspect the rule in the DBLift report and rerun the check.")
    action, reason = RULES.get(code, generic)
    file = finding.get("file")
    label, path = location(file, finding.get("line")) if basename(file).lower().endswith(".sql") else ("", None)
    where = f" · {label}" if label else ""
    severity = finding["severity"]
    detail = f"- **{severity.title()}** · {rule}{where} — {reason}"
    annotation = None
    if path:
        annotation = f"::{severity} file={path},line={finding['line']}::{code or 'DBLift'}: {reason} {action}"
    return (f"- {label} — {action}" if label else f"- {action}"), detail, annotation


def distinct_rules_first(pairs):
    first, repeats = {}, []
    for rule, item in pairs:
        if rule in first:
            repeats.append(item)
        else:
            first[rule] = item
    return [*first.values(), *repeats]


def format_findings(findings):
    actions, diagnostics, annotations = [], [], []
    for severity in ("error", "warning"):
        matches = [f for f in findings if f["severity"] == severity]
        category_actions = {}
        ordered = distinct_rules_first((token(f.get("code")), f) for f in matches)
        for finding in ordered[:DISPLAY_LIMIT]:
            action, detail, annotation = diagnostic(finding)
            category_actions[action] = None
            diagnostics.append(detail)
            if annotation:
                annotations.append(((severity, token(finding.get("code"))), annotation))
        actions.extend(limited(list(category_actions), 2))
        if len(matches) > DISPLAY_LIMIT:
            diagnostics.append(f"(+{quantity(len(matches) - DISPLAY_LIMIT, severity)} omitted)")
    return actions, diagnostics, distinct_rules_first(annotations)[:10]


def policy_evidence(report):
    lines = []
    if report.get("fail_on") in ("never", *SEVERITIES):
        lines.append(f"- **CLI fail-on threshold** · `{report['fail_on']}`")
    codes = {}
    for f in report["findings"]:
        if f["severity"] == "info" and token(f.get("code")):
            codes[f["code"]] = None
        if f.get("code") == f"{report['command']}.snapshot_provenance":
            verified = (f.get("details") or {}).get("verified")
            if type(verified) is bool:
                lines.append("- **Snapshot integrity** · " + ("Verified" if verified else "Unverified"))
    if codes:
        lines.append("- **Info** · " + ", ".join(limited([f"`{code}`" for code in codes])))
    return list(dict.fromkeys(lines))


def validate(report, command, success):
    if report["command"] != command or report["success"] is not success:
        raise ValueError
    if report["metadata"].get("success", success) is not success:
        raise ValueError
    totals = Counter(item["severity"] for item in rows(report["findings"]))
    if totals.keys() - SEVERITIES:
        raise ValueError
    if any(count(report["summary"][severity]) != totals[severity] for severity in SEVERITIES):
        raise ValueError


def planned_scripts(metadata):
    migrations = rows(metadata["pending"]) + rows(metadata["repeatables_pending"])
    scripts = []
    for migration in migrations:
        name = migration["script"]
        if not isinstance(name, str):
            raise ValueError
        path = migration.get("path")
        scripts.append(path if path and basename(path) == name else name)
    return scripts


def heading(command, success, totals, phases):
    for phase, (status, _) in phases.items():
        if status == "FAIL":
            return f"### ❌ {phase} failed"
    if not success:
        return f"### ⛔ {command.title()} blocked"
    title = f"{command.title()} passed"
    skip = bool(phases) and phases["Replay"][0] != "PASS"
    issues = [quantity(totals[s], s) for s in ("error", "warning") if totals[s]]
    if issues:
        title += " with " + " and ".join(issues)
    if skip:
        title += " · Replay skipped" if phases["Replay"][0] == "SKIPPED" else " · Replay not run"
    return f"### {'⚠️' if issues or skip else '✅'} {title}"


CHANGE = {
    "rename-column": "Rename column", "drop-table": "Drop table",
    "impact.create.table": "Create table", "impact.create.index": "Create index",
    "impact.create.index-blocking": "Create index", "impact.create.index-concurrent": "Create index",
}


def change_label(findings, pending):
    if pending != 1:
        return ""
    codes = {(token(f.get("code")), f.get("file")) for f in findings if isinstance(f.get("file"), str)}
    labels = set()
    for finding in findings:
        code = token(finding.get("code"))
        if code in CHANGE:
            labels.add(CHANGE[code])
        elif code.startswith("impact."):
            # A generic impact may corroborate a more specific SQL rule for this script.
            sql_rule = {"impact.alter.rename": "rename-column", "impact.drop.data-loss": "drop-table"}.get(code)
            file = finding.get("file")
            if not isinstance(file, str) or (sql_rule, file) not in codes:
                return ""
    return labels.pop() if len(labels) == 1 else ""


def impact_scope(findings, pending):
    objects, per_file = {}, {}
    for finding in findings:
        code = token(finding.get("code"))
        if code.startswith("impact."):
            obj = token((finding.get("details") or {}).get("object"))
            if obj:
                objects[obj] = None
                file = finding.get("file")
                if isinstance(file, str):
                    per_file.setdefault(file, {})[obj] = None
    change = change_label(findings, pending)
    parts = [change] if change else []
    if len(objects) == 1:
        parts.append(f"`{next(iter(objects))}`")
    elif objects:
        parts.append(quantity(len(objects), "affected object"))
    parts.append(quantity(pending, "pending migration") if pending is not None else "Pending count unavailable")
    return " · ".join(parts), per_file


def phase_evidence(phases, findings):
    if not phases:
        return ["**Plan only.** Replay and rollback were not tested."]
    bulk = any(len(files) > 3 for _, files in phases.values())
    lines = ["| Rehearsal | Result | Reported scripts |", "| --- | --- | --- |"]
    evidence = []
    for phase, (status, files) in phases.items():
        names = [f"`{basename(file)}`" for file in files if basename(file)]
        shown = " → ".join(limited(names))
        if bulk and names:
            evidence.append(f"**{phase}** · {shown}")
            shown = quantity(len(files), "script")
        lines.append(f"| {phase} | {status} | {shown or '—'} |")
    if evidence:
        lines += details("Reported rehearsal scripts in order", evidence)
    for phase, (status, _) in phases.items():
        rule = "preflight." + phase.lower()
        if status == "FAIL" and not any(f.get("code") == rule for f in findings):
            lines += ["", f"> {RULES[rule][0]}"]
    return lines


def pending_evidence(pending, scripts, per_file):
    if pending and not any(basename(file) for file in scripts):
        return ["", "Pending script name unavailable."]
    if not scripts:
        return []
    evidence = []
    for file in scripts[:DISPLAY_LIMIT]:
        label = location(file)[0]
        if label:
            names = ", ".join(limited([f"`{obj}`" for obj in per_file.get(file, {})]))
            evidence.append(f"- {label}" + (f" · {names}" if names else ""))
    if len(scripts) > DISPLAY_LIMIT:
        evidence.append(f"(+{len(scripts) - DISPLAY_LIMIT} more)")
    if len(scripts) > 3 or any(len(objs) > 3 for objs in per_file.values()):
        return details("Pending scripts and affected objects", evidence)
    return ["", "**Pending scripts**", "", *evidence]


def render(command, cli_exit):
    report = json.load(sys.stdin, object_pairs_hook=json_object, parse_constant=reject_constant)
    success = cli_exit == 0
    validate(report, command, success)
    findings = report["findings"]
    if command == "plan":
        scripts = planned_scripts(report["metadata"])
        pending, phases = len(scripts), {}
    else:
        pending, scripts, phases = rehearsal(report["metadata"], findings, success)
    totals = report["summary"]
    scope, per_file = impact_scope(findings, pending)
    lines = [heading(command, success, totals, phases), "",
             f"**{scope}** · {quantity(totals['error'], 'error')} · {quantity(totals['warning'], 'warning')}", ""]
    actions, diagnostics, annotations = format_findings(findings)
    if actions:
        lines += ["**Before merging**", "", *actions, ""]
    lines += phase_evidence(phases, findings)
    lines += pending_evidence(pending, scripts, per_file)
    diagnostics += policy_evidence(report)
    if diagnostics:
        title = "Failure details and rule IDs" if not success else "Finding details and rule IDs"
        lines += details(title, diagnostics)
    return pending, "\n".join(lines), annotations


def main():
    pending, markdown = None, ""
    try:
        command, cli_exit, review_file = sys.argv[1:]
        if command not in ("plan", "preflight"):
            raise ValueError
        pending, markdown, annotations = render(command, count(int(cli_exit)))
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
        Path(review_file).write_text(markdown + "\n", encoding="utf-8")
        for annotation in annotations:
            print(annotation)
        return 0
    return 2


if __name__ == "__main__":
    sys.exit(main())

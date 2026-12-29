# Changelog

All notable changes to this project are documented in this file.

The format is based on Keep a Changelog, and this project adheres to
Semantic Versioning.

## [Unreleased]

### Added

- Use `command: plan` or `command: preflight` with a compatible CLI to
  review the report in the job summary and optional PR comment. Set
  `rehearse-rollback: true` with preflight to check undo.
- Show review findings in expandable detail and annotate SQL lines
  when the report and checkout establish the location.

## [1.3.0] - 2026-12-27

### Added

- Record an existing simple index on Oracle or PostgreSQL with
  `command: migrate`, `versions: '43'` and `mark-as-executed: 'true'`.
  The Action requires drift checking and verified marking support before
  invoking the command. A confirmed retry reports `already_marked`.
- Verified marks skip the pending-count probe and keep raw CLI output
  out of logs and summaries.

### Upgrading

Upgrade the Action before adding the new inputs. Versions through
`v1.2.0` can ignore them and run an ordinary migration. For verified
marks, pin the DBLift 5.4.0 core and compatible 5.1.0 client extensions.
Use an approved reference and a window free of external DDL. Ordinary
migration steps require no changes.

## [1.2.0] - 2026-12-27

### Security

- Limit license forwarding to CLI invocations. Existing workflows keep their
  step-level secret. Combining a license with the test-only binary override
  now fails before execution.

### Added

- Use `command: diff` to compare schemas without applying migrations.
  With compatible CLI packages, `DBLIFT_RELEASE_DIR` selects an approved
  reference for `diff` or `migrate`. The Action checks client support
  before running either command.

- Verified `diff` and `migrate` can retrieve one release via
  `DBLIFT_RELEASE_DIR=artifact:<id>` from the current workflow run.
  The `release-directory` output enables reuse in the same job.

- `command: migrate` checks for client support when `DBLIFT_CHECK_DRIFT=true`
  is required on a deployment step.

### Changed

- The default installation includes the CLI extra alongside the selected
  drivers. Explicit `packages` still override the default installation.

## [1.1.0] - 2026-09-01

### Added

- `config` and `scripts` inputs, passed as `--config` and `--scripts`
  (paths relative to `working-directory`) on the real run, the dry-run plan,
  and the `pending-count` probe. Empty omits the flag and keeps default
  discovery. `args` still overrides `command` and still skips the plan and
  `pending-count`.

## [1.0.1] - 2026-08-20

### Changed

- Bumped the bundled actions: `actions/setup-python` 5 → 7 and
  `actions/cache` 4 → 6 (used inside the composite action), and
  `actions/checkout` 5 → 7 in this repository's own workflows.

## [1.0.0] - 2026-08-20

### Added

- Composite GitHub Action that installs the `dblift` Python package and runs
  a migration command against a database you configure. `command` names the
  dblift command to run (`migrate`, `validate`, `info`); `args` passes raw
  dblift CLI arguments instead. `command` has no default, so the Action never
  runs a command the caller did not name; setting neither it nor `args` is an
  error.
- `packages`, `version`, `extras` and `index-url` inputs to control how the
  `dblift` package is installed.
- `working-directory` and `env-name` inputs to select the project and
  environment dblift runs against, and a `python-version` input selecting the
  Python that dblift runs on.
- `exit-code` and `pending-count` outputs, and an optional GitHub step
  summary (`summary` input) reporting the command run, its exit status and
  its output. `exit-code` is written on every path, including early failures;
  `pending-count` is left empty (with a logged reason) when `args` is set or
  the probe fails.
- `sql` output carrying the rendered dry-run migration plan, populated when
  `pr-comment` is enabled and `args` is not set.
- `pr-comment` input to render a dry-run migration plan and post it as a
  sticky pull request comment, updated in place on each push; falls back to
  the step summary when the token cannot post (e.g. pull requests from
  forks) and never fails the job on its own.

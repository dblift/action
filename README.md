# DBLift

Run dblift database migrations in your CI pipeline.

## Quick start

```yaml
name: Database migrations
on: pull_request

jobs:
  migrate:
    runs-on: ubuntu-latest
    env:
      DBLIFT_DB_URL: postgresql+psycopg://dblift:dblift@localhost:5432/dblift
    services:
      postgres:
        image: postgres:16
        env:
          POSTGRES_USER: dblift
          POSTGRES_PASSWORD: dblift
          POSTGRES_DB: dblift
        ports:
          - 5432:5432
        options: >-
          --health-cmd "pg_isready -U dblift -d dblift"
          --health-interval 10s
          --health-timeout 5s
          --health-retries 5
    steps:
      - uses: actions/checkout@v5
      - uses: dblift/action@236ff41c8f855cc236584bb91aa45bddb5d1703d
        with:
          command: migrate
          extras: postgresql
```

Applying the migrations to the ephemeral Postgres service above *is* the
check: dblift's `migrate` validates before it applies, so a bad checksum or a
broken ordering fails the job rather than being written to the database.

## Upgrading an existing workflow

Use `dblift/action@v1.3.0` or the pinned commit above for verified index
marks. Versions through `v1.2.0` can ignore the new inputs and run an
ordinary migration. Upgrade the Action before adding these inputs.

Version `v1.2.0` introduced license scoping, `diff`, verification checks and
artifact transfers. Version `v1.1.0` added `config` and `scripts`.

Keep `command: migrate` and your existing inputs for ordinary upgrades.
For protected steps, set `DBLIFT_PACKAGES` to compatible pinned pip
requirements including the CLI and driver. Set each check on the relevant
step only. An empty environment variable counts as a request for verification.

## Inputs

| Name                | Description                                                                                                    | Default      |
| -------------------- | --------------------------------------------------------------------------------------------------------------- | ------------- |
| `command`            | dblift command to run: `migrate`, `validate`, `info`, `diff`, `plan` or `preflight`. Ignored when `args` is set. | *(none — set this or `args`)* |
| `rehearse-rollback`  | Ask `preflight` to rehearse undo in the disposable database. Requires `command: preflight` without `args`. | `false` |
| `versions`           | Distinct migration versions to mark, separated by commas. Requires `mark-as-executed: true`. | *(empty)* |
| `mark-as-executed`   | Verify and record existing changes without running migration SQL. Requires `command: migrate` and `versions`. | `false` |
| `args`               | Raw arguments passed to the dblift CLI, split like a shell command line (quotes supported). Overrides `command`. When set, no migration plan is rendered for `pr-comment` and `pending-count` is left empty. | *(empty)*     |
| `packages`           | Full pip requirement specifiers to install, space-separated. Overrides `version` and `extras`.                  | *(empty)*     |
| `version`            | Version of the dblift package to install. Empty installs the latest release.                                   | *(empty)*     |
| `extras`             | Database driver extra to install. Valid values: `postgresql`, `mysql`, `mariadb`, `oracle`, `sqlserver`, `db2`, `duckdb`, `cosmosdb`, `mongodb`, `redshift`, `snowflake`, `neon`, `supabase`, `aurora-postgresql`, `alloydb`, `yugabytedb`, `timescaledb`, `citus`, `cockroachdb`, `all`. | `postgresql`  |
| `python-version`     | Python version used to run dblift.                                                                              | `3.11`        |
| `working-directory`  | Directory containing the dblift configuration file.                                                             | `.`           |
| `env-name`           | Environment to select, passed as `--env <name>`.                                                                | *(empty)*     |
| `config`             | Path to the dblift configuration file, relative to `working-directory`, passed as `--config <path>`. Empty uses default discovery. | *(empty)*     |
| `scripts`            | Path to the migrations directory, relative to `working-directory`, passed as `--scripts <path>`. Empty uses default discovery. | *(empty)*     |
| `index-url`          | Alternative pip index URL.                                                                                      | *(empty)*     |
| `summary`            | Write the result to the GitHub step summary.                                                                    | `true`        |
| `pr-comment`         | Post the dry run or review report as one updated PR comment. Incompatible with `command: diff`.                                                              | `false`       |

## Outputs

| Name             | Description                                        |
| ----------------- | ----------------------------------------------------- |
| `exit-code`       | CLI exit status, or the Action's status if it rejects the request or a successful command lacks a valid review or verification report. |
| `release-directory` | Absolute path of the downloaded release after a successful verified command. Empty otherwise. Valid only in this job. |
| `pending-count`   | Number of migrations not yet applied. Empty with `mark-as-executed`, `diff`, `args`, a failed probe or a failed verified migration. |
| `sql`             | SQL that a dry run reported it would execute. Populated for `migrate`, `validate` and `info` when `pr-comment` is enabled and `args` is empty. |

To read `exit-code` in a later step after a failure, set `continue-on-error: true`
on the step that calls this Action.

## Examples

### Validate only, on pull requests touching migrations

```yaml
on:
  pull_request:
    paths:
      - 'migrations/**'

jobs:
  validate:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v5
      - uses: dblift/action@236ff41c8f855cc236584bb91aa45bddb5d1703d
        with:
          command: validate
```

### Review a migration before deployment

Choose `plan` for a snapshot comparison or `preflight` to rehearse the
migrations in a disposable database. Use an Action revision and CLI packages
that support the selected command. The default installation alone does not
provide these commands. For example, with a trusted snapshot and replay
container configured in `ci.yaml`, use these step inputs:

```yaml
with:
  command: preflight
  config: ci.yaml
  packages: ${{ vars.DBLIFT_PACKAGES }}
  rehearse-rollback: true
  pr-comment: true
```

Grant `pull-requests: write` to post a comment. Keep configuration and the
package list under maintainer control. Use a disposable runner with no
production credentials. Never give untrusted PR code a write token or
secrets. For a read-only workflow, omit `pr-comment`
and use the job summary.

The Action runs the command once. It derives `pending-count`, findings and
phase results from the JSON report. Check the replay and rollback statuses
separately. A failed check still fails the step when the comment is posted.
An invalid report from a successful command fails the step with exit 2.
Expand the findings to see rule IDs, affected scripts and suggested
checks. For example, a column rename calls for an application cutover.
The summary distinguishes a failed replay from a failed undo. A skipped
phase provides no rehearsal evidence.

When a finding identifies a line in a matching SQL file in the checkout,
the Action also emits a GitHub warning or error annotation. Review it in
Checks or on a changed line in Files changed. No comment permission is
needed for annotations. Findings without a verified location stay in the
summary. The Action omits raw SQL, database messages and machine paths.

### Post the dry-run SQL as a pull request comment

```yaml
on: pull_request

permissions:
  pull-requests: write

jobs:
  plan:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v5
      - uses: dblift/action@236ff41c8f855cc236584bb91aa45bddb5d1703d
        with:
          command: migrate
          pr-comment: true
```

This requires `permissions: pull-requests: write` on the workflow or job, as
above. On pull requests from forks, the token GitHub provides is read-only,
so the Action cannot post a comment there; it falls back to writing the plan
to the job's step summary instead. Rendering and posting the plan absorbs its
own failures, so it never fails the job.

The plan is rendered before the command runs, so it reports the migrations
that are pending at the start of the job — including for `command: migrate`,
which goes on to apply them.

### Non-default config and migrations directory

```yaml
on: pull_request

permissions:
  pull-requests: write

jobs:
  plan:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v5
      - uses: dblift/action@236ff41c8f855cc236584bb91aa45bddb5d1703d
        with:
          command: migrate
          config: dblift.ci.yaml
          scripts: db/migrations
          pr-comment: true
```

`config` and `scripts` are relative to `working-directory`. Leave either
empty to keep dblift's default discovery. The same flags are passed to the
real command, the dry-run plan, and the `pending-count` probe, so
`pr-comment` and `pending-count` still work. `args` still overrides
`command` and still skips both.

### Checking the installed schema

To check for drift against the database's stored snapshot, set one
environment variable on the deployment step. Pin an Action revision and
CLI packages that support this check. Initialize a trusted snapshot before
enabling it. Keep the same migration command.

```yaml
- uses: dblift/action@236ff41c8f855cc236584bb91aa45bddb5d1703d
  env:
    DBLIFT_CHECK_DRIFT: 'true'
  with:
    command: migrate
    packages: ${{ vars.DBLIFT_PACKAGES }}
```

Use this setting only for `command: migrate`. A missing capability, a value
other than `true`, raw `args` or a PR comment stops the step. Leave the
variable unset to disable this requirement. A failed check skips the
pending-count probe. The summary omits arguments and CLI output.

### Recording a manually created index

Use a trusted checkout. Pin the DBLift 5.4.0 core, your database driver
and the 5.1.0 client extensions in `DBLIFT_PACKAGES`. The installed client
must support both drift checking and verified marking. Supply the license
as a [step-level secret](#license-scope).

Start with a trusted local snapshot and a pinned `snapshot.reference`
containing the approved migration effects. Arrange a window without external
DDL. During that window only, set `exclusive_ddl: true` in the target's
`snapshot.reference` block.
The migration lock only coordinates DBLift clients.

Run this step on its own to record V43 and leave V42 pending. A subsequent
unfiltered migration could apply V42. The Action enables drift checks
automatically.

```yaml
- uses: dblift/action@236ff41c8f855cc236584bb91aa45bddb5d1703d
  with:
    command: migrate
    packages: ${{ vars.DBLIFT_PACKAGES }}
    versions: '43'
    mark-as-executed: 'true'
```

After checking the receipt, remove the one-off step and the window confirmation.

| Request | Result |
| --- | --- |
| Oracle or PostgreSQL, one simple `CREATE INDEX` or `CREATE UNIQUE INDEX` per script, full catalog comparison matches within the supported scope | `marked` |
| Same verified request, latest receipt and history still match, no new drift | `already_marked` |
| Extra changes, incomplete evidence, strict ordering conflict, mixed SQL, unsupported engine or missing window confirmation | Refused |
| Incompatible client, only one mark input, raw `args`, PR comment or `DBLIFT_RELEASE_DIR` | Refused before migration |

For multiple versions use canonical identifiers such as `'43,45.1'` without
spaces or a `V` prefix. Numeric versions use dots. A failed or inconclusive
attempt fails the step. Check the target history, latest receipt and lock
before retrying, especially for `unknown` or `committed`. The Action skips
the pending-count probe and omits raw mark output from logs and summaries.

### Verified migrations

On a protected deployment runner, set `DBLIFT_RELEASE_DIR` to the absolute
path of the independently approved release. Keep the same migration command.

```yaml
- uses: dblift/action@236ff41c8f855cc236584bb91aa45bddb5d1703d
  env:
    DBLIFT_RELEASE_DIR: ${{ vars.DBLIFT_RELEASE_DIR }}
  with:
    command: migrate
    packages: ${{ vars.DBLIFT_PACKAGES }}
```

Use one verification setting per step. If both are set on `migrate`, the
Action requires both capabilities. The CLI uses the approved reference
as the sole basis for its drift check. An empty value,
a missing directory, an unsupported installation, raw `args` or
`pr-comment: true` stops the step before migration. The job summary omits
command arguments and CLI output. Restrict access to the step log.

### Using a release from another job

When jobs run on different machines, keep `command: migrate` or `command: diff`.
Set the following variable on the verified step in a job with `needs: promote`.

```yaml
env:
  DBLIFT_RELEASE_DIR: artifact:${{ needs.promote.outputs.artifact }}
```

The trusted promotion job must upload the parent directory of a **single**
approved revision and expose the upload step’s `artifact-id` as `artifact`.
Keep the revision directory name intact. Upload only the release, excluding
credentials, configuration and the environment’s installation receipt.
Use a private repository and short retention for sensitive schema metadata.

The Action downloads that exact ID from this workflow run into a fresh
temporary directory. A missing ID, multiple revisions or a digest mismatch
stops the step. Approval stays with the protected producer. Never accept an
artifact ID from a pull request or an untrusted job.

To reuse the release after a successful `diff` step with `id: preview`,
set `DBLIFT_RELEASE_DIR: ${{ steps.preview.outputs.release-directory }}` on
the migration step in the same job. The CLI itself takes a local path.

### Compare before migrating

Use `command: diff` with an Action revision and CLI packages that support it.
Keep `DBLIFT_CHECK_DRIFT` scoped to the `migrate` step.
The Action skips the `info` probe, leaves `pending-count` empty and rejects
`pr-comment: true`. Without `DBLIFT_RELEASE_DIR`, the CLI keeps its usual
exit codes, including 1 for differences or a failed comparison.

For a read-only comparison on a protected runner, use the same approved
release directory and pinned packages as the verified migration step.
Set only `DBLIFT_RELEASE_DIR` on this step. A drift flag would reject `diff`.

```yaml
- uses: dblift/action@236ff41c8f855cc236584bb91aa45bddb5d1703d
  env:
    DBLIFT_RELEASE_DIR: ${{ vars.DBLIFT_RELEASE_DIR }}
  with:
    command: diff
    packages: ${{ vars.DBLIFT_PACKAGES }}
```

| Verified result | Exit | Meaning |
| --- | --- | --- |
| `clean` | 0 | The installed schema matches and no scripts are pending. |
| `pending` | 0 | Review the pending scripts. A data-only migration can have zero planned schema changes. |
| `drift` | 1 | The installed schema differs from its approved reference. |
| `unavailable` | 1 | The CLI could not establish the comparison. |

The verified summary reports the status and, when known, counts of pending
scripts, planned schema changes and installed drift. An unsupported installation
or an invalid report from a successful CLI fails the step with exit 2.
Other nonzero CLI exits are preserved. The subsequent `migrate` step still
runs its own checks.

### Drafting a migration between snapshots

Use a separate review step with pinned CLI packages that support both
`diff --from` and `--to`. Check out both trusted snapshots with their
matching manifests. Use an offline configuration for the same dialect and
schema, with placeholder connection values and no secret references. Leave
`DBLIFT_RELEASE_DIR` and `DBLIFT_CHECK_DRIFT` unset for this step.

```yaml
- uses: dblift/action@236ff41c8f855cc236584bb91aa45bddb5d1703d
  with:
    packages: ${{ vars.DBLIFT_PACKAGES }}
    config: offline.yaml
    args: 'diff --from V2.json --to V3.json --output-file review/V3__change.sql'
    summary: false
```

Start with an empty review directory. The CLI may split the draft into
ordered SQL files or write nothing when the schema is unchanged. Review
all parts, add business data changes separately and test on a disposable
copy of V2. This step leaves the files on the runner without deploying them.

### Passing raw arguments

```yaml
- uses: dblift/action@236ff41c8f855cc236584bb91aa45bddb5d1703d
  with:
    args: 'baseline --baseline-version 3'
```

`args` is a raw passthrough to the dblift CLI and overrides `command`. It is
split like a shell command line, so quoted values containing spaces survive
intact.

## License scope

If your installation needs a license, supply its secret in the calling step’s
`env` only. Keep it out of workflow and job defaults, CLI arguments and files.
No new input is required. The Action forwards the value to the CLI, including
dry runs and status checks. Setup, package installation, artifact downloads,
caching, reporting and comment helpers do not inherit the value.

Use a trusted runner and pinned packages. Code installed into the CLI runs
with its privileges. The test override `DBLIFT_BIN` is rejected when a key
is present.

## How it works

The Action installs `dblift[cli]` with your database extras, for example
`dblift[cli,postgresql]`. If you set `packages`, include the CLI extra in your
requirements to enable full SQL analysis. The Action passes your package
list to pip unchanged and runs the requested command on the runner.
It reports the result through the job's exit status and outputs, and
optionally the step summary or a pull request comment. It does not start or
manage a database — you supply one — and nothing it does leaves your runner.

## Learn more

[dblift.com](https://dblift.com)

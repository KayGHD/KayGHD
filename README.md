# Hi

## Skipping the post-merge run

`python-test.yml`, `python-lint.yml` and `rust-pyo3.yml` skip a job on a push to the default branch when a green `pull_request` run already tested the same state. Every job of the three workflows decides this for itself.

| Input | Type, default | Contract |
|---|---|---|
| `skip-if-tested` | boolean, `true` | On a push to the default branch, skip the job when a green `pull_request` run of the same caller workflow tested the same state. `false` always runs in full. Recording on `pull_request` runs happens either way. |

The caller needs `actions: read` in its `permissions`:

```yaml
permissions:
  contents: read
  actions: read
```

Without it the job token cannot list the records, and the job runs in full with a summary line that names the missing permission.

### What is compared

A skip needs a record from the PR run that matches on all of these:

- the git tree of the checkout (so a different merge base or a changed file is a different state);
- the shared workflow's repository and commit (a move of `@v2` or of the pinned ref is a different state);
- the job (`<workflow file>:<job id>`);
- the job's `inputs`;
- the matrix leg.

The record is an artifact named `kayghd-tested-<sha256 of the preimage>`, the preimage being the serialized key, kept 14 days. It holds the key as `preimage` (`v`, `selection`, `tree`, `workflow_repository`, `workflow_sha`, `job`, `inputs`, `matrix`), the commit, the run id and attempt, and `reports_artifact_id`. `selection` is `full` for every run these workflows record, and a record without one reads as `full`. Only a `full` record allows a skip: a record that tested a partial selection of tests never does.

The record must come from a same-repository `pull_request` run of the same caller workflow file, and from that run's latest attempt. The lookup checks the five newest unexpired same-repository records of that name. Both runs serialize the key with `jq`, and `jq` major versions can serialize a number differently (for example `1.0` against `1`); a difference of that kind only changes the key, so the cost is a full run, never a wrong skip.

`python-test.yml` also re-publishes the PR run's `reports` artifact (coverage and pyright reports) from the skipped job, so consumers of that artifact read it unchanged.

### The summary

A skipped job writes `Skipped: this state passed on a pull request` to its job summary, with a link to the PR run, the tree and commit, and the test merge commit of that run. A job that runs in full on a push to the default branch writes `Ran in full:` and the reason: `skip-if-tested` is false, a tool missing from the runner, the tested-state key could not be computed, the token cannot read Actions, no matching record (a direct push, a base that moved before the merge, a shared-workflow move, or an expired record), a lookup API failure, records found but none from a same-repository `pull_request` run of the caller workflow, a record that does not match, a missing `reports` artifact on the PR run, or a failed download.

### Fail-open

Every step of the lookup, download and recording is `continue-on-error`, and every problem ends in a full run: a skip happens only when the record is found, downloaded and matches. A pull request job that fails records nothing. A failed record or upload on a pull request never fails that job; the cost is a later full run.

A skipped job still pays for the workspace checkout and the shared-scripts checkout, because the tree is read from the checkout. A skipped push saves no cache on GitHub-hosted runners.

### Self-hosted runners

Skips need `curl`, `jq`, `git` and `sha256sum` on the runner `PATH`. Without them the job runs in full and says which tool is missing. The skip also needs the runner to provide `job.workflow_sha` and `job.workflow_repository`: without them `python-lint.yml` and a `python-test.yml` call without native inputs check out no shared scripts and run in full, while `rust-pyo3.yml` and a `python-test.yml` call that sets `native-package` or `native-module` fail at their `Locate this workflow's commit` step, as before.

## Rust + PyO3 + maturin: rust-pyo3.yml

A reusable workflow with two jobs. `rust` runs `cargo fmt --check`, `cargo clippy` (all targets, warnings denied) and optionally `cargo test` for each manifest you list, on a pinned toolchain. `python` builds a maturin project into a fresh venv, optionally checks that the native module imports, and runs pytest. Building wheels and publishing them stay in the caller's own workflows.

A minimal caller:

```yaml
jobs:
  rust-pyo3:
    uses: KayGHD/KayGHD/.github/workflows/rust-pyo3.yml@v2
    with:
      check-manifests: |
        core/Cargo.toml
        bindings/python/Cargo.toml
      test-manifests: core/Cargo.toml
      python-project: bindings/python
      native-module: my_ext
      pytest-args: bindings/python/tests -q
```

### Inputs

| Input | Type, default | Contract |
|---|---|---|
| `runs-on` | string, `'["ubuntu-latest"]'` | JSON label list for both jobs. |
| `rust-runs-on` | string, `''` | JSON label list for the `rust` job; empty uses `runs-on`. |
| `python-runs-on` | string, `''` | JSON label list for the `python` job; empty uses `runs-on`. |
| `check-manifests` | string, **required** | Newline list of `Cargo.toml` paths; each gets `cargo fmt --check` and `cargo clippy --locked --all-targets -- -D warnings`. |
| `test-manifests` | string, `''` | Newline list; each gets `cargo test --locked`. Name pyo3-free crates here; a binding crate is clippy-only and is tested through pytest. |
| `cargo-debug` | string, `'0'` | Value of `CARGO_PROFILE_DEV_DEBUG` and `CARGO_PROFILE_TEST_DEBUG`, e.g. `line-tables-only` for backtraces. |
| `python-version` | string, `'3.12'` | Interpreter for the `python` job, which needs 3.11 or later, and `PYO3_PYTHON` for the `rust` job. |
| `python-project` | string, `''` | Directory of the maturin `pyproject.toml`, relative to the repository root. Empty skips the `python` job. |
| `python-install` | string, `'pip'` | `pip` is the only supported value: `uv venv`, then `uv pip install` of the project with its extras. A uv-locked project calls `python-test.yml` with `native-package` instead (see below). |
| `python-extras` | string, `'test'` | Comma-separated extras installed with the project. |
| `native-module` | string, `''` | Dotted module imported before pytest; the job fails if it does not import. |
| `pytest-args` | string, `''` | Appended verbatim to pytest, which runs from the repository root. |
| `timeout-minutes` | number, `60` | Timeout for each job. |

There are no outputs; gate on the job result with `needs:`.

### Caller contract

- A root `rust-toolchain.toml` with an exact `channel` and the components the checks need:

  ```toml
  [toolchain]
  channel = "1.100.1"
  profile = "minimal"
  components = ["clippy", "rustfmt"]
  ```

- A committed `Cargo.lock` for every manifest. Cargo runs with `--locked`, so a stale lockfile fails the job.
- A maturin `pyproject.toml` (when `python-project` is set) whose extras install pytest.
- Dependabot with `package-ecosystem: rust-toolchain` to bump the pinned channel.

### GitHub-hosted runners

On GitHub-hosted runners both jobs restore and save `Swatinem/rust-cache` over the
workspaces of `check-manifests` and `test-manifests`, saving only on the default branch.
Each job caches under its own key. The `python` job's entry holds the release-profile
build artifacts of those workspaces' dependencies (what maturin and the caller's tests
compiled). The workspace crates themselves are rebuilt each run, since rust-cache never
caches them. Under uv's isolated PEP 517 build the pyo3 crates are rebuilt each run too,
since maturin hands cargo a fresh build-env interpreter every time.

### Self-hosted runners

The toolchain lives under the runner's own tool cache (`$RUNNER_TOOL_CACHE/rust`), one writer per home. There is no Rust cache step on self-hosted runners. Send this workflow to full runners only, never to a lint-only (light) runner. The runner `PATH` needs `cc` (rustc links through it), plus `curl` and `sha256sum` for the self-hosted toolchain install.

### Testing a change before `v2` moves

A caller may pin `rust-pyo3.yml@<branch or sha>`. The helper scripts are checked out from that same commit, so the branch under test is exercised as a whole.

### A uv-locked project with an extension

Call `python-test.yml` with `native-package: <dist name>` and `native-module: <module>` for the Python suite with its coverage floor and pyright ratchet, and `rust-pyo3.yml` with `python-project: ''` for fmt, clippy and cargo test. The same caller contract applies: a root `rust-toolchain.toml` and committed `Cargo.lock` files. The self-hosted runner requirements above apply to `native-package` as well.

| `python-test.yml` input | Type, default | Contract |
|---|---|---|
| `native-package` | string, `''` | Distribution name of a maturin package that `uv sync --locked` builds (a path or workspace dependency of the caller's project). Sets up the pinned Rust toolchain and names the package for reinstall, so the build always uses the current Rust source. |
| `native-module` | string, `''` | Dotted module imported from the job venv after the install and before the pyright ratchet; the job fails if it does not import. Usable without `native-package`. |

Testing both backends in one job is the caller's pytest suite, with a CI-only guard that fails when the extension is missing.

## Python tests: python-test.yml

### pytest-testmon selection

`python-test.yml` can run only the tests that a pull request affects, using pytest-testmon. The selection is opt-in: a caller that sets none of the inputs below runs the same steps as before.

| `python-test.yml` input or output | Type, default | Contract |
|---|---|---|
| `testmon` (input) | boolean, `false` | Turns testmon on. `schedule` and `workflow_dispatch` runs run the whole suite and record; `pull_request` runs restore the newest record and run only the affected tests; every other event, `push` included, runs as without testmon. |
| `testmon-data-paths` (input) | string, `''` | Newline-separated globs of non-Python files the tests read. A pull request that changes any of them runs the whole suite. Setting it without `testmon` fails the job. |
| `testmon-always-run` (input) | string, `''` | Newline-separated paths or globs of test files that testmon cannot select (tests that read source as text, tests that run code only in a child process), relative to the repository root and without a leading `./`. On a selected run they run in a second pytest pass without testmon; on every other run they run with the suite when it collects them, so keep them under the caller's `testpaths`. Bash pattern rules: `*` also matches `/`, and a directory names the test files under it. Setting it without `testmon` fails the job; a line that matches no tracked test file fails the job on every event. |
| `testmon-selected` (output) | `'true'` or `'false'` | `'true'` when pytest ran a selection (a subset of the tests). `'false'` on every other run, and for every caller without `testmon`. |
| `testmon-line-coverage` (output) | `'true'` or `'false'` | `'true'` when `coverage.json` is line-only and the floor was not enforced (record and selected runs): skip the floor ratchet. `'false'` on every other run, and for every caller without `testmon`. |

Behaviour per event:

- **Record** (`schedule`, `workflow_dispatch`): the whole suite runs with `--testmon-noselect`; when `coverage` is on, it measures line coverage only and the coverage floor is not enforced. When the job succeeds, `.testmondata` is saved to the Actions cache under a key that carries the date.
- **Select** (`pull_request`): the newest record for the same workflow inputs is restored. If one exists, is at most 8 days old, and the pull request changes no force-full path, pytest runs with `--testmon-forceselect`, so only the affected tests that also match the caller's `-m` run. The always-run files are left out of that selection (`--ignore`) and run afterwards in a second pytest pass with `--no-testmon` (and `--cov-append` when `coverage` is on); a failure in either pass fails the job, and the summary lists the files. When `coverage` is on, coverage is line-only, measured with a config derived from `pyproject.toml` (`--cov-config=$RUNNER_TEMP/kayghd-testmon/coverage.toml`), and the floor is off (`--cov-fail-under=0`); diff coverage still applies. Without such a record, when a force-full path changed, or when the line-only coverage config cannot be derived, the whole suite runs as without testmon.
- **Full** (every other event): the whole suite runs, with no testmon option.

Caller contract:

- `pytest-testmon` is in the locked `dev` extra; the job fails when it cannot be imported from the job venv.
- The caller workflow has a weekly `schedule:` and a `workflow_dispatch:` trigger, so a record exists.
- The calling job's `cache-mode` is not below `write`.
- Pass `testmon-line-coverage` to `coverage-gates.yml`: when it is `'true'` (record and selected runs), the gate skips its ratchet and keeps diff coverage.
- Testmon runs measure line coverage only, because pytest-testmon refuses branch coverage, and do not enforce the floor; every other run keeps branch coverage and the floor.
- With `coverage` on, each package named in `[tool.coverage.run] source` or `source_pkgs` must import from the job venv to a directory inside the repository, as the editable install of `uv sync` gives. Testmon runs name it by that directory, because pytest-testmon drops the lines of a source named by package. A package that does not resolve that way turns selection off and fails a record run, and so does a dotted submodule. This includes a top-level module at the repository root of a project that is not installed.
- When `testmon-always-run` is set, `pytest-args` holds options only: a test path in it would widen the second pass to that path, so its tests could run twice (not refused, as `-k` with selection is not). Always-run files must match `test_*.py` or `*_test.py`. The second pass takes the caller's `pytest-args` whole, `-m`, `-k` and `-n` included, and the always-run paths follow it, so `pytest-args` must not end with an option that takes an optional value, such as `--cov`: that option would take the first path.
- The record key's prefix hashes every input (`toJSON(inputs)`), so editing the `testmon-always-run` list, like any input change, leaves no matching record: pull requests run the whole suite until the next record run.
- Every coverage setting lives in `pyproject.toml`. A `.coveragerc`, `.coveragerc.toml` or a `coverage:` section in `setup.cfg` or `tox.ini` turns selection off and fails a record run.
- The runner provides `job.workflow_repository` and `job.workflow_sha` (testmon turns on the shared-scripts checkout), `git` able to fetch from `origin`, and `jq` and `sha256sum` on `PATH`. When `testmon-always-run` is set, `git` must also be able to list the workspace's tracked files on every event (the plan step fails otherwise, where without the input a git fault only turns a pull request into a whole-suite run), and `env` must support `--default-signal` (GNU coreutils 8.31 or later), which `testmon-passes.sh` uses on every selected run, not only under the GPU lock.

The 8-day rule: a record older than 8 days is not used, and the run is a whole-suite run. A weekly schedule keeps the newest record at most 7 days old while every scheduled run is green; a second missed or red week turns selection off.

A dependency change that lands on the default branch after the newest record makes testmon re-run every test, while the run still reports a selection (`testmon-selected == 'true'`, line coverage only, floor off), until the next scheduled record. This errs on the side of running more tests.

Force-full rules: the whole suite runs when the pull request changes a path matching a `testmon-data-paths` glob or one of the built-in patterns `pyproject.toml`, `*/pyproject.toml`, `pytest.ini`, `tox.ini`, `setup.cfg`, `.coveragerc`, `uv.lock`, `conftest.py`, `*/conftest.py`, `*.rs`, `Cargo.toml`, `*/Cargo.toml` and `Cargo.lock` (testmon fingerprints Python files only, so it cannot see a change to compiled Rust sources). Patterns follow bash rules: `*` also matches `/`, so `tests/fixtures/*` covers every depth below it. A pull request whose changed-file list cannot be read is also a whole-suite run.

A `-k` expression or a `file.py::test` node id in `pytest-args` combines with the selection by intersection: only a test that both is affected and matches runs.

Self-hosted runners reach the record through GitHub's cache service, as GitHub-hosted runners do.

## Coverage gates: coverage-gates.yml

Reusable workflow that gates a pull request's coverage. It runs one job, `gate`, which reads the `reports` artifact (`coverage.json`) uploaded by a `python-test.yml` job of the same workflow run, and runs the shared `coverage_gate.py` from the same commit as the workflow. It fails when:

- the coverage of the lines the pull request changes is below `diff-threshold` (pull requests only), or
- unless `testmon-line-coverage` is `'true'`, the total is below `fail_under` in `[tool.coverage.report]` of the caller's `pyproject.toml`, or more than `ratchet-slack` points above it (the floor must then be raised).

Contract: the caller runs `python-test.yml` with `coverage` on in an earlier job of the same workflow run, and its `pyproject.toml` holds `[tool.coverage.report] fail_under`. The caller's `contents: read` permission is enough; the workflow has no secrets and no outputs.

| Input | Type, default | Meaning |
|---|---|---|
| `runs-on` | string, `'["ubuntu-latest"]'` | JSON runner label list. |
| `python-version` | string, `'3.12'` | The interpreter the script runs on; 3.11 or later, because the script imports `tomllib`. |
| `testmon-line-coverage` | string, **required** | A testmon caller passes `python-test.yml`'s `testmon-line-coverage` output; any other caller passes `'false'`. `'true'` skips the floor ratchet; `'false'` or empty runs it. Any other value (`True`, ` true`) fails the step before the script runs. |
| `source-roots` | string, `''` | Newline-separated measured package directories, relative to the repository root. Each non-blank line, trimmed, becomes one `--source-root`. Empty passes none. |
| `diff-threshold` | number, `90` | Minimum coverage, in percent, of the lines a pull request changes. |
| `ratchet-slack` | number, `0.5` | Points the total may rise above the floor before the floor must be raised. |
| `timeout-minutes` | number, `15` | Job timeout. |

Check name: a caller job with id `coverage-gates` calling this workflow reports the check as `coverage-gates / gate`. Required-check lists and branch-protection rules name that string.

Exit codes of the script, and so of the `Coverage gates` step: `0` pass, `1` a gate failed, `2` an input could not be read (a missing `coverage.json` because the test job uploaded no `reports`, an unreadable `pyproject.toml`, a missing `fail_under` on a run that ratchets). The step itself also exits `1`, before the script runs, when `testmon-line-coverage` is not `'true'`, `'false'` or empty.

`--no-ratchet` on testmon runs: when `testmon-line-coverage` is `'true'` (record and selected runs), the report is line-only, so the step passes `--no-ratchet`. The script then neither reads `fail_under` nor checks the floor, the summary shows the floor as `not checked`, and diff coverage still runs. A `pyproject.toml` that cannot be read as TOML is still an input error. Every other run keeps the floor check.

Caller job:

```yaml
  coverage-gates:
    needs: test
    if: ${{ !cancelled() && needs.test.result != 'skipped' }}
    uses: KayGHD/KayGHD/.github/workflows/coverage-gates.yml@v2
    with:
      runs-on: '["self-hosted","remote-gpu"]'
      # a testmon caller; every other caller passes 'false' (rules below)
      testmon-line-coverage: ${{ needs.test.outputs.testmon-line-coverage }}
      source-roots: |
        src/<package>
```

Rules for the caller:

- **Call it at `@v2`**, like the other shared workflows. A pin to a SHA works too, if that commit has `coverage-gates.yml`.
- **`testmon-line-coverage`.** A caller without testmon passes `'false'` literally; that works on any `python-test.yml` pin. A caller with testmon passes `${{ needs.test.outputs.testmon-line-coverage }}` and pins `python-test.yml` at `b7a642e` or later: before it, a testmon run's line report drops most executed lines, so diff coverage would be gated on a broken report.
- **Keep the `if`** (`!cancelled() && needs.test.result != 'skipped'`), so the gate still reports when the suite failed and does not run when `test` never did. Do not add a `testmon-line-coverage != 'true'` clause: the gate keeps diff coverage on testmon runs.
- **`source-roots`** carries the caller's measured package directories, one per line. A caller with none passes none.
- **Leave `diff-threshold` and `ratchet-slack` at their defaults** unless the repository's policy differs.
- **Rename the required check** from `coverage-gates` to `coverage-gates / gate` in every required-check list and branch-protection rule.
- `runs-on` is the caller's: pass the labels of the runner the job should use.

Callers of `python-test.yml`, `python-lint.yml` and `rust-pyo3.yml` that do not call `coverage-gates.yml` see no change.

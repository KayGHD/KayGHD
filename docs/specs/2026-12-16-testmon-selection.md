---
Date: 2026-12-16
Last revised: 2026-12-17 (line-coverage correction: package sources named by directory, see 2026-12-17-testmon-coverage-source.md)
Status: Plan-ready
Branch: feat/21-testmon-selection
Roadmap: KayGHD/KayGHD#21 (companion: #20, skip the post-merge run)
Effort: about 2.5 days, plus about 1.5 days for the Q-D amendment and the #20 reconcile (see §8)
Depends on: #20, merged as `841d844` on `main`; this branch merges `origin/main` in and reconciles per §4.9; caller verification needs a marginalia scratch branch (§5.3)
Origin: issue #21, research brief, questions Q-A/Q-B/Q-C/Q-D and orchestrator rulings (scratch dir `~/.local/state/kayghd-orchestration/KayGHD/21/`)
closes: ["#21"]
---

# Opt-in pytest-testmon selection in python-test.yml

## 1. Overview

`python-test.yml` gains an opt-in input `testmon` (default `false`). When a caller sets it, the
`test` job does one of three things, decided by the triggering event:

- **Record** (`schedule`, `workflow_dispatch`): run the whole suite with
  `--testmon-noselect` from an empty testmon database, measuring line coverage only with the
  floor off (§4.5), and on success save `.testmondata` to the Actions cache under a key that
  carries the date.
- **Select** (`pull_request`): restore the newest recorded database for the same inputs. If one
  exists, is at most 8 days old, and the PR touches no force-full path, run pytest with
  `--testmon-forceselect`, so only the affected tests that also match the caller's `-m` run.
  The run measures line coverage only, so diff coverage counts changed statements without
  branch arcs. It drops the coverage floor (`--cov-fail-under=0`) and reports itself as
  selected. Otherwise run the full suite exactly as today.
  **Correction:** a testmon run's line coverage is only usable because the derived config
  names every package-name `source`/`source_pkgs` entry by its directory. pytest-testmon hands
  each test's lines back to pytest-cov through `forward_lines`, which keeps a file only when
  `cov._should_trace(file, None)` traces it. With no frame, coverage.py cannot match a package
  name, so every line run inside a test body was dropped (marginalia: 7,030 of 25,325 lines
  covered instead of 24,691). See `docs/specs/2026-12-17-testmon-coverage-source.md`.
- **Full** (every other event, `push` included): run exactly as today with no testmon flags.

pytest-testmon refuses to run beside branch coverage (§3.3), and every candidate caller sets
`branch = true`. So every run that passes a testmon flag, record or select, gets a derived
coverage config: the repo's `[tool.coverage]` with `run.branch = false`, written under
`$RUNNER_TEMP` (§4.3a). Push runs and every other whole-suite run pass no testmon flag. They
keep branch coverage and the floor.

The workflow exposes two `workflow_call` outputs, each `true` or `false`. `testmon-selected`
says a testmon selection ran (a subset of tests). `testmon-line-coverage` says the report is
line-only and the floor was not enforced, which is true on record and selected runs. The
caller's `coverage-gates` job skips its ratchet when `testmon-line-coverage` is `true`. It also exposes a step
output `selection` (`full` or `partial`), which #20's tested-tree record reads after the
re-merge. A second new input, `testmon-data-paths`, takes a newline-separated list of globs; a
PR that touches any of them runs the full suite. A caller that sets neither input runs exactly
the steps it runs today.

## 2. Why this exists

Every caller runs its whole pytest suite on every PR. The slow callers take 15–25 minutes a run
(issue #21; one sampled green job each in the research brief §1: penstock 23m18s, parsim 14m31s,
plant-peeper 25m35s, drawesome 10m35s, one sample each, not medians). Most PRs touch a few
functions. pytest-testmon records which code blocks each test executed and re-runs only the
tests whose blocks changed.

Its blind spots make a backstop necessary. It fingerprints only Python files that git tracks
(`stores.py:335-366`, `process_code.py:287-315` in the 2.4.2 sdist, per brief §1), and only
blocks executed while a test runs (`process_code.py:75`: the module-level block "is in every
fingerprint" of a file the test executed). So data files, pytest configuration and
collection-time hooks are invisible to it, and so is Rust source behind a native extension
(the built-in force-full list in §4.3 covers the configuration files, `uv.lock` and the Rust
sources and manifests). The design answers those gaps three ways: a
recorded database older than 8 days is not used (§4.4), data paths force a full run (§4.3), and
a selected run never counts as a full green run for #20 or for the coverage floor (§4.6, §4.9).

## 3. Current state

All verified this session by Read, grep or a command unless marked otherwise. Line numbers are
at `5bf399f` (`main`, also `v2`).

### 3.1 python-test.yml

- `workflow_call` inputs at `.github/workflows/python-test.yml:11-107`. There is no `testmon`
  input and no `outputs:` block, either on `workflow_call` (`:9-112`) or on job `test`
  (`:115-123`).
- `pytest-args` is appended verbatim (`:37-43`); `coverage` defaults `true` (`:49-53`).
- `actions/checkout@v7` with defaults (`:157`): depth 1. On `pull_request` the checkout is the
  test merge commit. GitHub's docs say `GITHUB_SHA` is "the last merge commit of the pull
  request merge branch" ([events docs](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows)).
- The shared scripts are checked out only when `native-package` or `native-module` is set: the
  steps `Locate this workflow's commit` (`:162-172`) and `Check out the shared scripts`
  (`:174-182`), both with `if: ${{ inputs.native-package != '' || inputs.native-module != '' }}`.
- The pytest step (`:325-439`) builds `cov_args` (`:332-341`): `--cov
  --cov-report=json:coverage.json --cov-report=term-missing:skip-covered` when `coverage` is
  true, after checking that `pytest_cov` imports (`:334-337`, the precedent for an import check
  with a remedy message). pytest is invoked twice: plain (`:343`) and under the GPU queue
  (`:413-416`). Both pass `"${cov_args[@]}" ${{ inputs.pytest-args }}`.
- The floor is the repo's own `fail_under`, enforced by pytest-cov (`:338-339` comment).
  pytest-cov reads `fail_under` from the coverage config only when `--cov-fail-under` was not
  given (`pytest_cov/plugin.py:270-271` in pytest-cov 7.1.0, read this session:
  `if self.options.cov_fail_under is None and hasattr(cov_config, 'fail_under')`). So
  `--cov-fail-under=0` on the command line overrides the repo floor, and a total of 0 still
  passes (`plugin.py:411`: the check runs only when `cov_fail_under > 0`).
- After pytest come `Coverage summary` (`:441-457`, `always() && inputs.coverage`) and the
  upload of the `reports` artifact (`:459-468`, `always()`).
- There is no `actions/cache` step anywhere in the repo (grep). The precedent for a cache saved
  only from the default branch is `rust-pyo3.yml:170,254` (`save-if:`).

### 3.2 Tests and lint

- `tests/run.sh` runs every `tests/test_*.sh` and `tests/check-*.sh`. At `5bf399f`: `all 7
  file(s) passed` (run this session).
- `tests/lib.sh`: `setup_sandbox`, `run_capture`, `assert_*` and a fakebin-first `PATH`
  (`tests/lib.sh:16-32`). Fakes pass through to the real tool for anything they do not script
  (`tests/fakebin/uname:3-7`).
- `tests/test_gpu_lock_inputs.sh:10-35` extracts a step's `run` body from the workflow with
  PyYAML and runs it the way GitHub runs a bash step: the pattern for testing inline step code.
- `tests/check-python-test-additive.sh`: `BASELINE=d6f7814` (`:18`). It fails on any added
  input (assertion 1, `:93-101`), on any added or reordered step (assertion 2, `:140-145`), and
  on a change to any workflow-level or job-level key, `outputs` included (assertion 4,
  `:104-127`). Its header (`:13-14`) says: "The next change to python-test.yml rebaselines
  BASELINE to its own pre-change commit, or retires this check." `git diff d6f7814 5bf399f --
  python-test.yml` is the one-line `Native build env` change the check already allows.
- `tests/check-shared-steps.sh` compares the two shared-script steps across workflows
  "key for key except `if`" (`:1-5` header, `:43` `drop=("if",)`). So widening
  their `if` does not break it.
- Lint: `uvx --from actionlint-py==1.7.12.25 actionlint`; `.github/actionlint.yaml` ignores only
  the `workflow_sha`/`workflow_repository` messages.
- `.github/scripts/import-check.sh <python> <module>` imports a module and exits with the
  interpreter's status (`.github/scripts/import-check.sh:1-19`).

### 3.3 pytest-testmon 2.4.2 (sdist at `/tmp/testmon-src/pytest_testmon-2.4.2/`, read this session)

- Inactive unless a testmon option is given: `_get_notestmon_reasons` returns `"not mentioned"`
  → `TmConf(None, False, False)` (`testmon/configure.py:24-40,124-125`). Having the package in
  the venv changes nothing for a run without the flags.
- Selection is turned off by `-m`, `-k`, `--lf` or a `file.py::test` argument, unless
  `--testmon-forceselect` is given; `--testmon-noselect` turns it off explicitly
  (`configure.py:65-86`). Every candidate caller passes `-m` (brief §1; marginalia
  `test.yml:37`: `-m "not integration and not slow" -rA -n 8 --ci-tmp-data-dir`).
  `--testmon-forceselect` help: "select only tests affected by changes and satisfying pytest
  selectors at the same time" (`pytest_testmon.py:76-83`).
- With pytest-cov's plugin present, testmon's collection stays on (`configure.py:53-54`).
  However, testmon refuses to run beside pytest-cov when branch coverage is on. When it joins
  the coverage stack it raises `TestmonException("testmon doesn't support simultaneous run with
  pytest-cov when branch coverage is on. Please disable branch coverage.")` if
  `cov.config.branch` is set (`testmon_core.py:916-920`; still present at `:1003` in 2.4.3b4,
  the newest release, per `questions.md` Q-D). The first version of this spec missed this.
  Caller verification hit it: marginalia run 49768525094, pytest exit 3, `INTERNALERROR>
  testmon.testmon_core.TestmonException` (`verify-steps.md` step 2). The candidate callers
  that set `[tool.coverage.run] branch = true` are marginalia, penstock, parsim, plant-peeper,
  memory-arc-mcp and governalia (tracker, Q-D). Spike (this session, a probe project under
  `/tmp/t21cov`; coverage 7.18.0, pytest-cov 7.1.0, pytest-testmon 2.4.2):
  - with `branch = true`, `pytest --cov --testmon-noselect` ends in that `INTERNALERROR`;
  - with a derived config (`--cov-config=<dir outside the project>/coverage.toml`, branch
    false), the run completes with `3 passed`, and `.testmondata` is written;
  - a following `--testmon-forceselect` run after a one-line change gives `1 passed, 2
    deselected`.
  This probe tests the tool's mechanism, not a measurement of any corpus. The real-suite check
  is §5.3 V1/V2.
- The database path is `$TESTMON_DATAFILE`, else `.testmondata` relative to the working
  directory (`testmon_core.py:58,63-64`). SQLite with `journal_mode = WAL` (`db.py:95`); the
  connection is closed at session end (`pytest_testmon.py:470,478`).
- An installed-package or Python-version change deletes the environment's rows, so every test
  re-runs (`db.py:679-723`). `pytest-testmon` itself is excluded from the package string
  (`common.py:77-88`). A data-version mismatch deletes and recreates the file
  (`db.py:102-110`).
- When testmon deselected anything and pytest would exit 5 (no tests collected), it sets the
  exit status to OK (`pytest_testmon.py:689-695`). A PR that changes no traced code is green.
- xdist: the controller sends the selection to the workers (`pytest_testmon.py:488-522`).
- The distribution `pytest-testmon` installs the import package `testmon`, not `pytest_testmon`:
  `top_level.txt` is `testmon`, and the pytest plugin entry point is
  `pytest-testmon = testmon.pytest_testmon` (`entry_points.txt`, both in the sdist's
  `.egg-info`). So the import check (§4.3 plan 2) imports `testmon`, and the remedy names the
  distribution.

### 3.4 pytest

`PYTEST_ADDOPTS` is prepended to the arguments of every pytest started with that environment
(`_pytest/config/__init__.py:1695-1700`, pytest 9.2.0). That includes pytest processes that
tests start themselves. The design therefore passes testmon flags as explicit arguments, not
through the environment (§4.5).

### 3.5 Actions cache (external, fetched this session)

From [Dependency caching reference](https://docs.github.com/en/actions/reference/workflows-and-actions/dependency-caching):
- Scope: "Workflow runs can restore caches created in either the current branch or the
  default branch"; a PR run "can also restore caches created in the base branch". A cache that
  a PR run creates is scoped to `refs/pull/.../merge` and "can only be restored by re-runs of
  the pull request".
- Prefix choice: "If there are multiple partial matches for a restore key, the action returns
  the most recently created cache."
- Immutability: "You cannot change the contents of an existing cache"; create a new key.
- Eviction: entries "not accessed in over 7 days" are removed; 10 GB per repository by default.
- `cache-mode`: when omitted, the triggers `push`, `workflow_dispatch`, `repository_dispatch`,
  `delete`, `registry_package`, `page_build` and `schedule` get `write`. `pull_request` "is not
  affected". The mode carries through reusable workflows: "a called workflow cannot receive
  more cache access than its caller granted"
  ([changelog 2026-09-10](https://blog.github.com/changelog/2026-09-10-control-github-actions-cache-access-with-cache-mode/)).

From `actions/cache` (latest release `v6.1.0`, 2026-06-26; `restore/action.yml` and
`save/action.yml` at the default branch, `gh api` this session): `actions/cache/restore` takes
`path`, `key`, `restore-keys` ("An ordered multiline string listing the prefix-matched keys"),
and outputs `cache-hit` (exact match on `key` only) and `cache-matched-key` ("Key of the cache
that was restored, it could either be the primary key on cache-hit or a partial/complete match
of one of the restore keys"). `actions/cache/save` takes `path` and `key`. v6.0.0 changed only
packaging ("Update packages, migrate to ESM").

### 3.6 Events and contexts (external, fetched this session)

- `schedule`: "Scheduled workflows will only run on the default branch"; `GITHUB_REF` is the
  default branch. `workflow_dispatch`: `GITHUB_REF` is the "Branch or tag that received
  dispatch". Docs: "To trigger the `workflow_dispatch` event, your workflow must be in the
  default branch" ([events](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows),
  [manual run](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/manually-run-a-workflow)).
- In a called workflow "the `github` context is always associated with the caller workflow",
  and the caller's `GITHUB_TOKEN` permissions "can be only downgraded"
  ([reusing workflow configurations](https://docs.github.com/en/actions/reference/workflows-and-actions/reusing-workflow-configurations)).
  So `github.event_name` is the caller's event.
- Reusable-workflow outputs: "The `value` must be set to the value of a job-level output within
  the called workflow"; step outputs are first mapped to job outputs
  ([reuse workflows](https://docs.github.com/en/actions/how-tos/reuse-automations/reuse-workflows)).

### 3.7 The pilot caller, marginalia (`gh api`, this session)

- `.github/workflows/test.yml`: triggers `push` and `pull_request` on `main` only (`:5-9`);
  `permissions: contents: read` (`:15-16`); calls `python-test.yml@v2` on
  `["self-hosted","remote-gpu"]` with `coverage: true` and
  `pytest-args: '-m "not integration and not slow" -rA -n 8 --ci-tmp-data-dir'` (`:19-37`).
- `coverage-gates` (`:42-88`) downloads `reports` and runs `.github/scripts/coverage_gate.py`
  with `--diff-threshold 90 --ratchet-slack 0.5`, adding `--base HEAD^1` on PRs, after a
  `fetch-depth: 0` checkout: "HEAD^1...HEAD is exactly the PR's change" (`:57-58,82-87`). That
  is the precedent for §4.3's changed-file list.
- `coverage_gate.py` docstring: diff coverage (PRs only) and a ratchet (every event) that fails
  "more than `--ratchet-slack` above `fail_under` … or below `fail_under`". `pyproject.toml`
  `fail_under = 96.5`.
- Non-Python files the suite reads: `tests/fixtures/**` and `tests/support/**` (148 non-`.py`
  blobs under `tests/`), `src/marginalia/data/**`, `src/marginalia/storage/migrations/**`
  (git tree listing).
- `pytest-testmon` is not in its lock or `pyproject.toml` (brief §1).

### 3.8 coverage.py and pytest-cov configuration (coverage 7.18.0, pytest-cov 7.1.0 wheels, read this session)

- pytest-cov has no option that turns branch coverage off. `--cov-branch` is
  `action='store_true', default=None` (`pytest_cov/plugin.py:159-164`), and it is passed to
  `coverage.Coverage(branch=...)`, where `None` leaves the config file in charge
  (`pytest_cov/engine.py:236-242`). So the only way to turn it off is a config file:
  `--cov-config` (default `.coveragerc`, `plugin.py:127-133`).
- Config lookup: the specified file first, then `.coveragerc.toml`, `setup.cfg`, `tox.ini`,
  `pyproject.toml`. The first file that yields settings wins (`coverage/config.py:645-675` and
  `read_coverage_config` at `:677`). With no `--cov-config`, the default `.coveragerc` is tried
  first. A specified file that cannot be read raises `ConfigError`.
- A config file whose name ends in `.toml` is parsed as TOML (`config.py:318-321`). For a file
  that is "ours" (specified), `[tool.coverage.<section>]` and bare `[<section>]` are both
  accepted (`coverage/tomlconfig.py:63-64`). So a derived `coverage.toml` written with
  `[tool.coverage.run]`, `[tool.coverage.report]`, `[tool.coverage.paths]` and so on is read
  exactly like the `[tool.coverage.*]` tables of `pyproject.toml`, by the same parser
  (`tomllib`, `tomlconfig.py:11,48`).
- Relative paths are not resolved against the config file's directory. `post_process` only
  applies `expanduser` to `[paths]` entries (`config.py:567-569,618-620`). `source` entries
  are tested with `os.path.isdir(path)` against the working directory (`coverage/inorout.py:228-238`).
  pytest-cov starts coverage from the top directory (`@_ensure_topdir` on `Central.start`, `engine.py:33-45`, which `chdir`s to `topdir`, the working directory at start-up, `engine.py:71`),
  which is the workspace root in this job. Spike (§3.3 probe): `source = ["src/gov"]` (a
  path, like governalia's `src/governalia` and penstock's `scripts/dask_worker`), read from a
  derived file in another directory, measures the same file set as the plain run
  (`['src/gov/__init__.py']` both). **Corrected:** a matching file set is not evidence of a
  usable measurement. It cannot show lines that a testmon run drops (`docs/specs/2026-12-17-testmon-coverage-source.md` §2, §3.7).
- `run.patch = ["subprocess"]` sets `parallel = True` in `post_process` (`config.py:574-575`).
  parsim sets `parallel = true` and `patch = ["subprocess"]` (tracker, Q-D). Spike (§3.3
  probe, with both settings and a test that runs code in a `subprocess`): the plain
  branch run and the derived line-only testmon record run both complete. Both report the
  subprocess-only line as executed (`executed_lines [1..6]`, 100.0 both). This is a toy;
  parsim itself is not run (§7 row 10).
- None of the candidate repos sets `omit`, `include` or `[paths]`, or has a `.coveragerc`,
  `setup.cfg` or `tox.ini` coverage section (tracker, Q-D). Every one has `[tool.coverage.run]
  source` and `branch = true`, and `[tool.coverage.report] fail_under` and `precision = 2`;
  all but governalia have `include_namespace_packages = true`.

## 4. Desired state

### 4.1 Inputs and outputs

Appended after `native-module` in `on.workflow_call.inputs`:

```yaml
      testmon:
        description: >
          Select tests with pytest-testmon. schedule and workflow_dispatch runs run the
          whole suite and record; pull_request runs restore the newest record of at most
          8 days and run only the affected tests. Both measure line coverage only with the
          coverage floor off; every other event runs as without testmon. Needs
          pytest-testmon in the locked dev extra.
        required: false
        type: boolean
        default: false
      testmon-data-paths:
        description: >
          With testmon, newline-separated globs of non-Python files the tests read; a pull
          request that changes any of them runs the whole suite. Bash pattern rules: * also
          matches /.
        required: false
        type: string
        default: ''
```

New `on.workflow_call.outputs` (after `inputs`, before `secrets`):

```yaml
    outputs:
      testmon-selected:
        description: "'true' when pytest ran a testmon selection (a subset of the tests), else 'false'"
        value: ${{ jobs.test.outputs.testmon-selected }}
      testmon-line-coverage:
        description: >
          'true' when coverage.json is line-only and the floor was not enforced (testmon
          record and selected runs): skip the floor ratchet. Else 'false'.
        value: ${{ jobs.test.outputs.testmon-line-coverage }}
```

Job `test` gains, after `timeout-minutes`:

```yaml
    outputs:
      testmon-selected: ${{ steps.testmon-decide.outputs.selected || 'false' }}
      testmon-line-coverage: ${{ steps.testmon-decide.outputs.line-coverage || 'false' }}
```

The `|| 'false'` makes each output `false` whenever the decide step did not run, which covers
every caller without `testmon`. Two outputs, not a changed meaning for one. `testmon-selected`
answers "did a subset run" (it is the #20 `partial` signal and the V2 assertion).
`testmon-line-coverage` answers "is the ratchet comparable", which is also `true` on a
whole-suite record run. Folding both into `testmon-selected` would mark every scheduled run as
selected, which it is not. A spike workflow with exactly these blocks lints clean under
`actionlint-py==1.7.12.25` (this session).

The 8-day limit is a constant in the script (§4.3), not an input. A weekly schedule gives a
record at most 7 days old when every scheduled run is green. One extra day absorbs cron delay
and a re-run, and a second missed or red week turns selection off. One fewer input is one fewer
surface to keep additive.

### 4.2 Steps (order in job `test`)

Unchanged steps keep their positions. Changes:

1. `Locate this workflow's commit` and `Check out the shared scripts`: the `if` becomes
   `${{ inputs.native-package != '' || inputs.native-module != '' || inputs.testmon || inputs.testmon-data-paths != '' }}`.
   Nothing else changes.
2. Three new steps, inserted immediately before `pytest`, after `pyright ratchet`:

```yaml
      # Decides record / select / full for this event; fails on testmon-data-paths
      # without testmon and when pytest-testmon is not in the job venv.
      - name: Testmon plan
        id: testmon-plan
        if: ${{ inputs.testmon || inputs.testmon-data-paths != '' }}
        env:
          TESTMON: ${{ inputs.testmon }}
          DATA_PATHS: ${{ inputs.testmon-data-paths }}
          INPUTS_JSON: ${{ toJSON(inputs) }}
        run: bash .kayghd-ci/.github/scripts/testmon.sh plan

      - name: Restore testmon data
        id: testmon-restore
        if: ${{ inputs.testmon && steps.testmon-plan.outputs.mode == 'select' }}
        uses: actions/cache/restore@v6
        with:
          path: .testmondata
          key: ${{ steps.testmon-plan.outputs.key }}
          restore-keys: ${{ steps.testmon-plan.outputs.prefix }}

      - name: Testmon decide
        id: testmon-decide
        if: ${{ inputs.testmon }}
        env:
          MODE: ${{ steps.testmon-plan.outputs.mode }}
          REASON: ${{ steps.testmon-plan.outputs.reason }}
          PREFIX: ${{ steps.testmon-plan.outputs.prefix }}
          MATCHED: ${{ steps.testmon-restore.outputs.cache-matched-key }}
          COVERAGE: ${{ inputs.coverage }}
        run: bash .kayghd-ci/.github/scripts/testmon.sh decide
```

3. `pytest`: `env` gains `TESTMON_ARGS: ${{ steps.testmon-decide.outputs.pytest-args }}`
   (empty when the step did not run). In `run`, one line after `cov_args=()`:
   `read -ra tm_args <<<"$TESTMON_ARGS"`. Both invocations change from
   `"${cov_args[@]}" ${{ inputs.pytest-args }}` to
   `"${cov_args[@]}" "${tm_args[@]}" ${{ inputs.pytest-args }}`. Spike (this session, bash
   5.3, `bash --noprofile --norc -eo pipefail`, GitHub's step shell): an empty `TESTMON_ARGS`
   gives an empty array that expands to no words (`argc=1` for `"${cov_args[@]}"
   "${tm_args[@]}" -x`). `--testmon-forceselect --cov-fail-under=0` gives two words.
4. One new step appended last, after the `reports` upload:

```yaml
      - name: Save testmon data
        if: ${{ success() && inputs.testmon && steps.testmon-plan.outputs.mode == 'record' }}
        uses: actions/cache/save@v6
        with:
          path: .testmondata
          key: ${{ steps.testmon-plan.outputs.key }}
```

`success()` means that pytest and every gate before it passed. A database exists in the cache
only if a full recording run of the same inputs was green, which is what the 8-day check
(§4.4) relies on.

`TESTMON_DATAFILE` is not set. pytest runs from the workspace root, so the database is
`$GITHUB_WORKSPACE/.testmondata` (`testmon_core.py:63-64`), and `actions/cache` resolves the
relative `path` against the workspace. The WAL is checkpointed when testmon closes its
connection (§3.3); the cache path is the main file only.

Why arguments and not `PYTEST_ADDOPTS`: the environment would reach any pytest that a test
starts as a subprocess (§3.4), which would then select tests or write a database of its own.

### 4.3 The script: `.github/scripts/testmon.sh <plan|decide>`

One file, two subcommands, in the house pattern of `.github/scripts/*.sh` (`set -euo
pipefail`, `::error::` on refusal, run from the shared-scripts checkout). Constants at the top,
each defined only here: `MAX_AGE_DAYS=8`; `FORMAT=v1`; `FORCE_FULL_BUILTIN` (`pyproject.toml`,
`*/pyproject.toml`, `pytest.ini`, `tox.ini`, `setup.cfg`, `.coveragerc`, `uv.lock`,
`conftest.py`, `*/conftest.py`, `*.rs`, `Cargo.toml`, `*/Cargo.toml`, `Cargo.lock`); `SELECTION_FULL=full`, `SELECTION_PARTIAL=partial`.

**`plan`** reads `TESTMON`, `DATA_PATHS`, `INPUTS_JSON` and the runner's `GITHUB_EVENT_NAME`,
`GITHUB_SHA`, `GITHUB_RUN_ID`, `GITHUB_RUN_ATTEMPT`, `RUNNER_OS`, `RUNNER_ARCH`,
`GITHUB_OUTPUT`. It writes `mode`, `reason`, `prefix` and `key` in one append to
`$GITHUB_OUTPUT` as its last action.

1. `TESTMON != true` while `DATA_PATHS` is non-empty → `::error::testmon-data-paths is set but
   testmon is not true`, exit 1. This follows the `gpu-lock-vram-mb` without `gpu-lock`
   precedent (`python-test.yml:135-138`).
2. `bash "$(dirname "$0")/import-check.sh" .venv/bin/python testmon` fails →
   `::error::pytest-testmon is not installed in the job venv: add pytest-testmon to
   [project.optional-dependencies] dev and re-lock`, exit 1 (R-brief-q6; same remedy wording
   as the pytest-cov check, `python-test.yml:334-336`). The existing primitive is reused, not
   copied.
3. `prefix` = `kayghd-testmon-<FORMAT>-<RUNNER_OS>-<RUNNER_ARCH>-<h>-`, where `<h>` is the
   first 16 hex characters of `sha256` over `INPUTS_JSON` canonicalised with `jq -S -c`. The
   caller's inputs (python version, extras, `pytest-args`, `host-matched`, …) are what makes
   two records comparable. A caller job that changes any input starts with no record, which
   means full runs until the next recording. #20 keys on `toJSON(inputs)` the same way (#20
   spec §4.2). Spike (this session): `jq -S -c . | sha256sum` is the same for two key orders.
4. `today` = `date -u +%Y%m%d`; `key` = `<prefix><today>-<GITHUB_RUN_ID>-<GITHUB_RUN_ATTEMPT>`.
   It is unique per run attempt, so a save never meets an existing key (§3.5 immutability), and
   for a `select` run it is never an exact hit, so the restore is always a prefix match.
5. Mode by event:
   - `schedule`, `workflow_dispatch` → `mode=record`, `reason=recording run (<event>)`.
   - `pull_request` → the force-full check (step 6), else `mode=select`.
   - anything else → `mode=full`, `reason=<event> runs the whole suite`.
6. Force-full check (`pull_request` only). Changed files = `git diff --name-only --no-renames
   HEAD^1 HEAD`, after `git fetch --no-tags --depth=2 origin "$GITHUB_SHA"` when `HEAD^1` does
   not resolve. HEAD is the test merge commit (§3.1), so its first parent is the base as merged
   and the diff is exactly the PR's change, as marginalia's `coverage-gates` already relies on
   (§3.7). `--no-renames` lists both sides of a rename. This needs no new permission: the
   checkout's persisted credentials fetch it, under the caller's `contents: read`. The PR-files
   API was rejected: it adds a REST call and a token in the script, and caps at 3000 files.
   Spike (this session, a depth-1 clone of this repo): `git rev-parse HEAD^1` fails, then
   `git fetch --no-tags --depth=2 origin <sha>` succeeds and `git diff --name-only HEAD^1 HEAD`
   lists the three files of `5bf399f`.
   - Each non-empty line of `DATA_PATHS` (leading and trailing blanks trimmed) and each
     `FORCE_FULL_BUILTIN` pattern is matched against each changed path with bash `[[ $path ==
     $glob ]]`. `*` matches `/` too: spike, `tests/fixtures/a/b.pdf` matches `tests/fixtures/*`
     and `*.pdf`, and does not match `src/*`.
   - A match → `mode=full`, `reason=<path> matches testmon data path <glob>` for a data path,
     `reason=<path> matches built-in force-full pattern <glob>` for a built-in. The fetch or the
     diff fails → `mode=full`, `reason=changed files unavailable (<git's message>)`. Fails safe.
   - The built-ins cover the two kinds of change that a selected run would misreport.
     First, pytest and coverage configuration (`pyproject.toml` at any depth, `pytest.ini`,
     `tox.ini`, `setup.cfg`, `.coveragerc`) and collection-time conftest hooks. testmon cannot
     see these (§2: only blocks executed during a test are fingerprinted). The conftest point is
     my reading of `process_code.py:75` and the hook model, not a test. Second, `uv.lock`: a
     dependency change makes testmon drop the environment's rows and re-run every test
     (`db.py:679-723`). Without the built-in, that whole-suite run would still be labelled
     `selected=true`/`partial`, with the floor off and the ratchet skipped. With it, the run is
     full and floor-enforced. Third, Rust: `*.rs`, `Cargo.toml` at any depth and `Cargo.lock`.
     pytest-testmon fingerprints Python files only (§2). A `native-package` build is forced by
     `--reinstall-package` (`python-test.yml`, the `uv sync (locked)` step), which leaves the
     distribution version unchanged, so testmon's package string does not change either
     (§3.3, `db.py:679-723`). Without these patterns, a Rust-only PR would deselect the tests
     that reach the changed Rust. They apply unconditionally: in a pure-Python repo they match
     nothing and cost nothing (bash `*` crosses `/`, so `*.rs` matches at any depth).
     Everything else a suite reads is the caller's `testmon-data-paths` (README, §4.8).

**`decide`** reads `MODE`, `REASON`, `PREFIX`, `MATCHED`, `COVERAGE`, `RUNNER_TEMP`,
`GITHUB_OUTPUT` and `GITHUB_STEP_SUMMARY`. It writes `selected`, `selection`, `line-coverage`
and `pytest-args` in one append as its last action, plus one summary line. On a select path
it never exits non-zero: any doubt is a full run. The one non-zero exit is a record run whose
line-only config cannot be derived (§4.3a). That run is the backstop, so it fails loud rather
than turning into a plain run that saves nothing.

`<cfg>` below is `--cov-config=$RUNNER_TEMP/kayghd-testmon/coverage.toml`, written by §4.3a
just before the append. With `COVERAGE=true`, a testmon run's `pytest-args` gain `<cfg>
--cov-fail-under=0` and `line-coverage=true`. With `COVERAGE=false`, no `--cov` is passed,
pytest-cov never joins testmon's coverage stack, no config is derived, and `line-coverage=false`.

Every row not listed with `line-coverage=true` has `line-coverage=false`.

| Case | `selected` | `selection` | `pytest-args` | Summary line |
|---|---|---|---|---|
| `MODE=record`, `COVERAGE=true` | `false` | `full` | `--testmon-noselect <cfg> --cov-fail-under=0`; `line-coverage=true` | `testmon: recording run, whole suite; line coverage only, coverage floor not enforced` |
| `MODE=record`, `COVERAGE=true`, §4.3a refuses, or `$RUNNER_TEMP` contains whitespace | — | — | — | exit 1 with `::error::testmon: cannot derive a line-only coverage config: <why>` (`<why>` names the whitespace for the second cause) |
| `MODE=record`, `COVERAGE=false` | `false` | `full` | `--testmon-noselect` | `testmon: recording run, whole suite` |
| `MODE=full` | `false` | `full` | (empty) | `testmon: whole suite — <REASON>` |
| `MODE=select`, `MATCHED` empty | `false` | `full` | (empty) | `testmon: whole suite — no recorded data for these inputs` |
| `MODE=select`, `MATCHED` not `<PREFIX><8 digits>-…`, or the date does not parse | `false` | `full` | (empty) | `testmon: whole suite — unreadable record key <MATCHED>` |
| `MODE=select`, age > 8 days | `false` | `full` | (empty) | `testmon: whole suite — record from <date> is <n> days old (limit 8)` |
| `MODE=select`, `.testmondata` absent after restore | `false` | `full` | (empty) | `testmon: whole suite — restored record has no .testmondata` |
| `MODE=select`, age ≤ 8 days, `COVERAGE=true`, §4.3a refuses, or `$RUNNER_TEMP` contains whitespace | `false` | `full` | (empty) | `testmon: whole suite — cannot derive a line-only coverage config: <why>` |
| `MODE=select`, age ≤ 8 days, `COVERAGE=true` | `true` | `partial` | `--testmon-forceselect <cfg> --cov-fail-under=0`; `line-coverage=true` | `testmon: selected run, record from <date> (<n> days old); line coverage only, coverage floor not enforced` |
| `MODE=select`, age ≤ 8 days, `COVERAGE=false` | `true` | `partial` | `--testmon-forceselect` | `testmon: selected run, record from <date> (<n> days old)` |
| `MODE` empty or unknown (the plan step was skipped or crashed) | `false` | `full` | (empty) | `testmon: whole suite — no plan` |

Age = `(epoch(today) − epoch(date)) / 86400` with GNU `date -u -d <YYYYMMDD> +%s`. Spike
(this session): a record dated 20261208 on 20261216 is age 8 → selected; 20261207 is age 9 →
full. A runner without GNU `date` lands in the unparsable row, a full run. `--cov-fail-under`
is added only with `COVERAGE=true`, because the option exists only when pytest-cov is
installed, which the workflow checks only when `coverage` is on (`python-test.yml:333-337`).

Why the record run starts from an empty database: the plan sets `mode=record` without a
restore. With `--testmon-noselect` every test runs, so the saved database holds exactly the
tests of this run and no rows for deleted tests.

### 4.3a The line-only coverage config: `.github/scripts/line-coverage-config.py`

A new stdlib-only primitive. It is used by `decide` and tested on its own:

```
.venv/bin/python .kayghd-ci/.github/scripts/line-coverage-config.py <pyproject.toml> <out.toml>
```

`decide` runs it from the workspace root with the job venv's interpreter, never a system one.
The interpreter has `tomllib`, because pytest-testmon needs Python 3.11 or later (`Requires-Python >=3.11`, sdist `PKG-INFO`, brief §1).
The output goes to `$RUNNER_TEMP/kayghd-testmon/coverage.toml`. `$RUNNER_TEMP` is outside
the checkout and emptied by the runner per job, so nothing lands in the caller's tree, and
`git status` stays clean for tests that walk the tree.

What it does (exit 0 and the file written, or exit 1 and one line on stderr naming why, which
`decide` copies into its summary or `::error::`):

1. Refuse when the repo's coverage settings do not come from `pyproject.toml` for a plain run.
   That is the case when `.coveragerc` or `.coveragerc.toml` exists, or when `setup.cfg` or
   `tox.ini` has a section named `coverage:<anything>` (read with `configparser`). coverage.py
   would read those before or instead of `pyproject.toml` (§3.8 lookup order), so a config
   derived from `pyproject.toml` would not describe what a plain run measures. No candidate has
   one (§3.8). The refusal is a guard, not a supported path.
2. Load `pyproject.toml` with `tomllib` and take `tool.coverage` (an empty table if absent).
   Copy it whole, every table (`run`, `report`, `paths`, `json`, `html`, plugin tables, any
   other) and every key verbatim, then set `run.branch = false` and nothing else. `source`,
   `source_pkgs`, `omit`, `include`, `[paths]`, `precision`, `exclude_lines`, `exclude_also`,
   `partial_branches`, `include_namespace_packages`, `parallel`, `patch`, `concurrency`,
   `plugins` and every other key pass through unchanged. Paths stay relative and resolve
   against the workspace, as they do from `pyproject.toml` (§3.8).
   **Correction:** `source` and `source_pkgs` do not pass through unchanged. Each entry that
   coverage.py treats as a package name is rewritten to its directory, relative to the
   workspace and resolved in the job venv, and an entry that cannot be named that way is
   refused. pytest-testmon's `forward_lines` filters without a frame, and coverage.py can match
   a package name only from the frame's module name. Rule and cases:
   `docs/specs/2026-12-17-testmon-coverage-source.md` §4.1.
3. Serialise to TOML under `[tool.coverage.<table>]` headers (nested tables as dotted headers),
   with every key and every string written as
   `json.dumps(value, ensure_ascii=False).replace("\x7f", "\\u007f")`, a JSON
   string literal that is also a valid TOML basic string: TOML basic strings accept raw
   non-control Unicode, and `ensure_ascii=False` avoids JSON's `\uXXXX` surrogate pairs for
   non-BMP characters, which TOML does not accept. `json.dumps` leaves U+007F (DEL) raw, and
   TOML forbids it in basic strings, so the `.replace` escapes it. Booleans are `true`/`false`, integers and floats by `repr`, arrays element by element.
   Any other value type (a TOML date or time) is refused with its key named.
4. Verify by round-trip: `tomllib.loads(text)["tool"]["coverage"]` must equal the step-2 table
   exactly. Otherwise refuse (`derived config does not round-trip`). This check, not the
   emitter, is what guarantees "verbatim except branch".
5. Create the parent directory and write the file.

Spike (this session, `/tmp/t21cov/derive.py`, the same algorithm): pyproject `[tool.coverage]`
with `source = ["src/gov"]`, `branch`, `fail_under`, `precision`,
`include_namespace_packages`, `exclude_also`, and in a second run `parallel` and `patch`,
round-trips. The derived file drives the §3.3/§3.8 probe runs.

Why TOML and not an INI `.coveragerc`: coverage parses the derived file with the same TOML
reader and the same option table as `pyproject.toml` (§3.8). Copying the TOML values therefore
preserves each option's type and meaning without re-encoding lists, regex lists and `[paths]`
into INI syntax. stdlib has no TOML writer, but the value types coverage accepts from TOML
(strings, booleans, numbers, arrays, tables) have the trivial encoding of step 3, and step 4
proves it.

`pytest-args` carries `--cov-config=<path>` as one word: `decide` treats a `$RUNNER_TEMP`
containing whitespace as one more cause of "cannot derive a line-only coverage config" (the
same two refusal rows of the decide table: select → whole suite, record → exit 1), because the pytest step word-splits
`TESTMON_ARGS` (§4.2 step 3). GitHub's runner temp paths have none.

### 4.4 Backstop (C2) and the age limit

The backstop is enforced by construction, not by API look-ups:
- Only `record` runs save, and only on success (§4.2 step 4). `schedule` runs only on the
  default branch (§3.6), and the cache-mode defaults give `schedule` and `workflow_dispatch`
  `write` (§3.5).
- A PR restores the newest entry under its prefix (§3.5 "most recently created") from its base
  branch or the default branch (§3.5 scope). It selects only if that entry is at most 8 days
  old.
- So a repo whose schedule is missing, red or disabled stops selecting within 8 days and runs
  every PR in full. That is the safe failure. An entry also disappears after 7 days without a
  restore (§3.5 eviction). That too is a full run.
- `workflow_dispatch` records as well. It is a whole-suite run with every gate except the
  coverage floor and ratchet (D1), which push and whole-suite PR runs still enforce, so it meets the
  backstop's definition. It lets an operator seed the cache at adoption or re-seed it after a
  red schedule without waiting a week. A dispatch on a non-default branch saves into that
  branch's scope only, which matters only to PRs based on that branch (used in §5.3).

### 4.5 Coverage on testmon runs (A1 as amended by D1)

- **Testmon runs** (record and selected, `COVERAGE=true`) keep `--cov` and the JSON report.
  They measure line coverage only through the §4.3a config, add `--cov-fail-under=0` (which
  overrides the repo floor, §3.1), and still upload `coverage.json` in `reports`. The report's
  `meta.branch_coverage` is `false` (spike: `rec.json`). `Coverage summary` still prints the
  total against the floor. That line is informational: it does not fail, and the decide
  summary line just above it says "line coverage only, coverage floor not enforced".
  **Correction:** the measurement equals a non-testmon line-only run only with directory
  sources. With a package-name source, pytest-testmon's `forward_lines` drops every line run
  inside a test body, because `cov._should_trace(file, None)` has no frame from which to take
  the module name. So the derived config names package sources by directory
  (`docs/specs/2026-12-17-testmon-coverage-source.md`). Diff coverage on a testmon run (the
  caller contract below) holds only with that rewrite.
- **Every other run** (push, `pull_request` runs that fall back to the whole suite, any event
  without `testmon`) passes no testmon flag and no derived config. It measures branch coverage
  and enforces the floor exactly as today. #20's skip-if-tested record for such a PR run is
  `full`. So the push that #20 skips stood on a branch-coverage, floor-enforced run.
- What the floor loses: on a `testmon` caller, the scheduled run no longer enforces the floor
  (D1). The floor is still enforced on every push to the default branch that #20 does not skip,
  and on every PR that falls back to a whole-suite run.
- **Caller contract**, lives in each adopting caller and is specified here only as a contract.
  `coverage-gates` reads `needs.test.outputs.testmon-line-coverage`. When it is `'true'`, the
  caller runs `coverage_gate.py` without the ratchet (a `--no-ratchet` flag) and keeps diff
  coverage on PRs. That applies to selected PRs and to record runs. A record run is
  `schedule`/`workflow_dispatch`, where `coverage_gate.py` runs no diff coverage (PRs only,
  §3.7), so `coverage-gates` on a record run checks nothing and only writes its summary.
  Without the flag, a line-only total is compared with a floor set on the combined
  statement+branch figure. A line-only total is typically higher than the combined one (spike:
  83.3 line-only vs 75.0 branch on the same tests), so the ratchet's "more than slack above"
  rule fails, or a partial total fails below the floor. Both are loud, not silent.
  `coverage_gate.py` counts arcs only "when the report carries branch data" (marginalia
  docstring, §3.7), so diff coverage on a line-only report counts statements only. The
  marginalia flag and its tests ship with the marginalia adoption follow-up (§6).

### 4.6 Selection marker and the contract with #20 (B3)

Citations in this section are at `841d844` (`origin/main`, #20 merged), read with
`git show origin/main:<path>` this session.

- The step output `steps.testmon-decide.outputs.selection` is the one place in #21's change
  that names the field (`selection`) and its values (`full`, `partial`). Its values are the
  `SELECTION_*` constants in `testmon.sh` (§4.3). Anyone reading it does so as
  `${{ steps.testmon-decide.outputs.selection || 'full' }}`, so a run without testmon reads as
  `full` (tracker: "a record without the field reads as full").
- The tracker's ruling (B3): #20 owns the tested-tree record and its `selection: full|partial`
  field, #20 skips a push only on a `full` record, and #21 writes `partial` on selected runs.
  Merged #20 already uses that name. `preimage()` in `.github/scripts/skip-if-tested.sh`
  (`:89-113`) builds `{v: 1, selection: "full", tree: …}` with `selection` a constant
  (`:108`). `judge` refuses a record unless `(.preimage.selection // "full") == "full"`
  (`:345-346`, "the PR run tested a partial selection"). No field-name reconcile is needed.
- Why the selection cannot go into `find`'s preimage. `Find a PR run that tested this state`
  computes the preimage and outputs `record-name` before `Install uv` (`python-test.yml:194`,
  ahead of `:249`), so before `Testmon decide`. `Upload the tested record` takes
  `name: ${{ steps.tested-find.outputs.record-name }}` (`python-test.yml:565-574`). Left as is,
  a selected PR run would upload a record with `selection: "full"` under the full key, and a
  push of the same tree could skip on a partial run. Line-only coverage (D1) does not change
  this. A selected run is `partial` whatever its coverage mode, and a whole-suite PR fallback
  is `full` with branch coverage (§4.5).
- The reconcile, in the merged tree:
  1. `preimage()` takes `selection` from env `SELECTION`: `partial` when `SELECTION=partial`,
     `full` otherwise (unset, empty or any other value). `find` gets no `SELECTION`, so it keys
     on `full`. That is correct: only a push looks records up, and a push is never selected.
  2. `write_record` already recomputes the preimage (it calls `preimage()`,
     `skip-if-tested.sh:373-391`). The `Record the tested state` step gains `id: tested-record`
     and an env `SELECTION`. In python-test `test` (`python-test.yml:549-563`) the value is
     `${{ steps.testmon-decide.outputs.selection || 'full' }}`. In python-lint `lint`
     (`python-lint.yml:189`) and rust-pyo3 `rust`/`python` (`rust-pyo3.yml:258,484`) it is
     `SELECTION: ''`: actionlint rejects a step id the job lacks, the same reason those jobs
     carry `REPORTS_ID: ''` (`python-lint.yml:202`, `rust-pyo3.yml:271,497`). On a selected run
     the record file carries `preimage.selection: "partial"`. `write_record` also appends
     `record-name=<record_name_of "$PREIMAGE">` (`record_name_of`, `:115-120`) to
     `$GITHUB_OUTPUT` as its last action.
  3. `Upload the tested record`, in all four jobs, takes `name:` and its `record-name != ''`
     test from `steps.tested-record.outputs.record-name` in place of
     `steps.tested-find.outputs.record-name`. A partial record is then uploaded under the
     partial preimage's name, which no push key equals. A failed `record` (it is
     `continue-on-error: true`) leaves the output empty, so the upload is skipped. Today the
     same failure ends in `if-no-files-found: error` under `continue-on-error`, so this
     changes nothing a caller sees.
  4. #20's `decide`/`judge` is unchanged: a record without `selection` reads as full, and a
     `partial` record is a full run (`R-mismatch`, #20 cases D11/D12).
  5. `tests/check-shared-steps.sh`: `PER_JOB_ENV[RECORD]` (`:207`) gains `SELECTION`. The
     python-test value is pinned to the expression in step 2, the way `REPORTS_ID` is pinned
     (`:193,244-246`), and every other job's is `''`. `PINNED_IF[UPLOAD]` (`:186-190`) becomes
     the `steps.tested-record` form. The record step's `id: tested-record` is part of the
     common mapping, so all four jobs must carry it.
  Test additions, in `tests/test_skip_if_tested.sh`:
  - `record` with `SELECTION=partial` writes `preimage.selection == "partial"`, and its
    `record-name` output differs from the one with `SELECTION` unset;
  - `record` with `SELECTION=bogus` writes `full`;
  - `record` with `SELECTION` unset outputs the same `record-name` as `find` on the same
    state, so the upload name is unchanged for every non-testmon run.
- Recording does not depend on push runs, so #20 skipping pushes costs testmon nothing.

### 4.7 The additive check: rebaseline, not retire

Rebaseline `tests/check-python-test-additive.sh` to `BASELINE=5bf399f`, keeping its header rule.
Retiring it would remove the only guard on the published `@v2` surface's "a caller that does not
set testmon runs exactly the steps it ran before". Every difference #21 makes can be stated
exactly, so the check can allow precisely those and nothing else:

1. Inputs = baseline inputs plus exactly `testmon` and `testmon-data-paths`, each equal to its
   §4.1 mapping, after `native-module`. Nothing else is added, removed or changed.
2. Steps = baseline steps with `Testmon plan`, `Restore testmon data` and `Testmon decide`
   inserted immediately before `pytest`, and `Save testmon data` appended last. Each new step
   equals its §4.2 mapping key for key (its `if` included, string-exact). Every `if` of a new
   step contains `inputs.testmon` as a conjunct, or is `inputs.testmon || inputs.testmon-data-paths != ''`.
   So it is false for a caller with both inputs at default.
3. Baseline steps equal their baseline copy except:
   - `Locate this workflow's commit`, `Check out the shared scripts`: only `if`, equal to the
     §4.2 step 1 string.
   - `pytest`: `env` equals the baseline env plus exactly `TESTMON_ARGS` (§4.2 step 3). `run`
     equals the baseline `run` with `cov_args=()\n` → `cov_args=()\nread -ra tm_args
     <<<"$TESTMON_ARGS"\n` (exactly one occurrence) and `"${cov_args[@]}" ${{ inputs.pytest-args }}`
     → `"${cov_args[@]}" "${tm_args[@]}" ${{ inputs.pytest-args }}` (exactly two occurrences),
     and the floor comment line `# which pytest-cov enforces; the workflow never passes its own.`
     → two lines at the same indent, `# which pytest-cov enforces; the workflow passes none of its
     own,` and `# except --cov-fail-under=0 on a testmon run.` (exactly one occurrence; the
     earlier wording "on a testmon-selected run" is replaced, because record runs pass it too).
     The check computes the expected text from the baseline and compares it, with the
     unified-diff report it already prints.
   - The existing `Native build env` allowance is folded into the baseline (it is in `5bf399f`)
     and its special case is deleted.
4. Workflow-level and job-level keys unchanged, except that `on.workflow_call.outputs` equals
   exactly the §4.1 `outputs` mapping (both `testmon-selected` and `testmon-line-coverage`), and
   job `test` gains exactly the §4.1 `outputs` mapping (both entries).

The derived config needs no workflow change beyond the outputs: it is produced inside
`decide` and reaches pytest through `TESTMON_ARGS`. So items 1–3 are unchanged by D1, and the
new script `.github/scripts/line-coverage-config.py` is outside this check.

This section describes the check on this branch before `origin/main` is merged in. After the
merge, the check is #20's `check-skip-additive.sh`, extended per §4.9.

The header's assertion list is rewritten to these four. `tests/check-shared-steps.sh` needs no
change (it drops `if`, §3.2). It still runs, as proof.

### 4.8 README

New section `## Python tests: python-test.yml` → `### pytest-testmon selection`. It holds the
two input rows and the two output rows. It gives the per-event behaviour (§1) and the caller
contract:
- `pytest-testmon` in the locked `dev` extra;
- a weekly `schedule:` and a `workflow_dispatch:` trigger on the caller workflow;
- no `cache-mode` below `write` on the calling job;
- the `coverage-gates` no-ratchet flag on `testmon-line-coverage == 'true'` (record and
  selected runs; §4.5);
- that testmon runs measure line coverage only (pytest-testmon refuses branch coverage) and do
  not enforce the floor, while every other run keeps branch coverage and the floor;
- that the derived config needs every coverage setting in `pyproject.toml` (a `.coveragerc`,
  `.coveragerc.toml` or a `coverage:` section in `setup.cfg`/`tox.ini` refuses selection, and
  fails a record run).

It also states the 8-day rule and the force-full rules (data paths, the built-ins, bash glob
semantics). It notes that `-k` or a `file.py::test` in `pytest-args` combines with selection
(forceselect intersects, R-brief-q6: documented, not refused). On self-hosted runners the cache
goes through GitHub's cache service; the database is small, but its size is measured in §5.3.
The section is overlap-exempt (profile).

### 4.9 Reconcile with merged #20 (`841d844`)

#20 merged as `841d844`. The orchestrator merges `origin/main` into this branch (not a
rebase). The implementer then resolves it to the tree below. Every citation is at `841d844`.

**Files and conflicts**
- `tests/check-python-test-additive.sh`: deleted on `main` (#20 retired it), modified here
  (§4.7). Resolve by deleting it. #21's allowances move into `tests/check-skip-additive.sh`
  (below), which is then the one additive check over python-test.yml.
- `.github/workflows/python-test.yml`: take `main`'s layout and add #21's pieces as below.
  python-lint.yml and rust-pyo3.yml change only in their record/upload steps (§4.6 steps 2–3).
- `.github/scripts/skip-if-tested.sh`, `tests/test_skip_if_tested.sh`,
  `tests/check-shared-steps.sh`: §4.6 steps 1–5.
- `README.md`: both changes add sections; keep both. #21's section (§4.8) sits after #20's.
- `.github/actionlint.yaml`: take `main`'s. #21 adds no entry.

**python-test.yml `test`, resolved order and `if`s.** `G` is #20's guard
`steps.tested.outputs.skip != 'true'`, and "guarded X" is `${{ G && (X) }}`, the form of
`guarded()` in `check-skip-additive.sh:96-103`.
1. `Check GPU lock inputs`, `actions/checkout@v7`: as on `main`.
2. `Locate this workflow's commit`, with `if: ${{ inputs.native-package != '' ||
   inputs.native-module != '' || inputs.testmon || inputs.testmon-data-paths != '' }}`. This is
   §4.2 step 1, not guarded: it precedes `Skip if tested`. It stays fail-loud for testmon,
   because `testmon.sh` and `line-coverage-config.py` live in the shared scripts.
3. `Check out the shared scripts`, with the union `if`: `${{ inputs.native-package != '' ||
   inputs.native-module != '' || inputs.testmon || inputs.testmon-data-paths != '' ||
   (job.workflow_sha != '' && job.workflow_repository != '') }}` (`main` has the native and
   `job.workflow_*` terms at `python-test.yml:185`).
4. #20's `Find a PR run that tested this state`, `Download the PR run's record and reports`,
   `Skip if tested`: as on `main`.
5. `main`'s guarded baseline steps, `Install uv` through `pyright ratchet`, unchanged.
6. `Testmon plan`, `Restore testmon data`, `Testmon decide`, each with the guarded form of its
   §4.2 `if`. For example, `Testmon decide` gets `${{ G && (inputs.testmon) }}`.
7. `pytest`: `main`'s guarded `if` (`${{ G }}`), plus #21's `env.TESTMON_ARGS` and the §4.7
   item 3 `run` edits.
8. `Coverage summary`, `Upload coverage and pyright reports` (`id: reports`): as on `main`.
9. `Save testmon data`, with `if: ${{ G && (success() && inputs.testmon &&
   steps.testmon-plan.outputs.mode == 'record') }}`. It goes after the reports upload and before
   `Re-publish`, inside #20's guard range (after `Skip if tested`, before `Record the tested
   state`). The guard is always true for Save in practice: Save runs only in `record` mode
   (`schedule`/`workflow_dispatch`), and #20 skips only default-branch pushes, so a skipped
   job never saves.
10. `Re-publish the PR run's reports`: as on `main`.
11. `Record the tested state` (gains `id: tested-record` and `env.SELECTION`, §4.6) and
    `Upload the tested record` (name from `steps.tested-record`, §4.6).

Job `outputs` gains the two §4.1 entries, and `on.workflow_call` gains the §4.1 `outputs`
block. Inputs: `testmon` and `testmon-data-paths` go after `native-module`, and
`skip-if-tested` stays last, as `check-skip-additive.sh` requires (`check_inputs`, "is not
last").

**How selection reaches #20's record:** `Testmon decide` outputs `selection`. `Record the
tested state` reads it as `SELECTION` (step 11), and `write_record` builds the preimage with it
and names the record from it (§4.6).

**`tests/check-skip-additive.sh` gains #21's allowances.** Its `BASELINE=5bf399f` is unchanged.
The header rule "the next change … rebaselines BASELINE … or retires this check" is met by
extending the allow-list in the same change. Rebaselining to `841d844` would lose the
three-workflow comparison #20 built. Concretely:
- `check_inputs` (python-test.yml only): `testmon` and `testmon-data-paths`, each equal to its
  §4.1 mapping, are allowed as added. They must sit immediately after `native-module`, and
  `skip-if-tested` still last. python-lint and rust-pyo3 gain no input.
- `expect_python_test`: `TEST_SHARED_IF` (`:58-61`) becomes the union string of item 3 above.
  A new expected `if` for `Locate this workflow's commit` is the item 2 string, compared
  string-exact (`main` leaves it unchanged). In `body`, the three testmon steps go right
  before `pytest`, and `Save testmon data` right after `UPLOAD`. Each of the four is compared
  key for key with its §4.2 mapping, its `if` in guarded form. `pytest`'s expected mapping is
  the guarded baseline with `env.TESTMON_ARGS` added and the §4.7 item 3 `run` text.
- The record-step changes in every job (§4.6 steps 2–3: `id: tested-record`, `env.SELECTION`,
  the upload's `steps.tested-record` name and `if`) need nothing here. This check verifies only
  the names and positions of #20's new steps (header `:15-16`). Their contents are
  `check-shared-steps.sh`'s to check (§4.6 step 5).
- `check_workflow_keys` / job keys (assertion 3): python-test.yml's `on.workflow_call.outputs`
  and job `test`'s `outputs` equal exactly the §4.1 mappings. Every other workflow-level and
  job-level key stays unchanged in all three workflows.
- The header's assertion list (`:1-20`) names these additions.

**Validation of the reconcile:** `bash tests/run.sh` passes, with `check-skip-additive.sh`,
`check-shared-steps.sh`, `test_skip_if_tested.sh` (plus the §4.6 cases) and `test_testmon.sh`
all ok, and `uvx --from actionlint-py==1.7.12.25 actionlint` exits 0. A negative probe, by
hand and not committed: drop `G && ` from `Testmon decide`'s `if`. `check-skip-additive.sh`
then prints a `python-test.yml: (2)` failure naming that step.

## 5. Validation

### 5.1 Unit tests: `tests/test_testmon.sh` (new, `tests/lib.sh` style)

Fakes: a new `tests/fakebin/date` that answers `-u +%Y%m%d` with `$FAKE_TODAY` and execs the
real `date` for anything else, following the `uname` fake pattern (`tests/fakebin/uname:2-7`).
The interpreter stand-in is a stub `.venv/bin/python` in the sandbox. When its argv is the
import-check call (`-c` plus the `import_module` program and the module `testmon`), it answers
by itself. By default it exits 0 and prints `testmon: <sandbox path>/testmon/__init__.py`, so
the check passes on a host without testmon in its system `python3`. With `FAKE_NO_TESTMON=1` it
prints a `ModuleNotFoundError` line and exits 1. Every other call (`line-coverage-config.py`)
is `exec`ed with the host `python3`, which must be 3.11 or later for `tomllib`; the test file
checks that first and fails with a clear message otherwise. Each decide case with
`COVERAGE=true` gets a `pyproject.toml` in `$SANDBOX/ws` holding the D-row's coverage table. Git: a real repo
per case in `$SANDBOX/ws` with a base commit and a two-parent merge commit as HEAD, so
`HEAD^1` resolves without a fetch. Script under test: `$REPO_DIR/.github/scripts/testmon.sh`.
Outputs are read from `$GITHUB_OUTPUT`.

| Id | Setup | Expected |
|---|---|---|
| P1 | `TESTMON=false`, `DATA_PATHS=tests/fixtures/*` | exit 1; output contains `::error::testmon-data-paths is set but testmon is not true` |
| P2 | `TESTMON=true`, `FAKE_NO_TESTMON=1` | exit 1; contains `::error::pytest-testmon is not installed in the job venv` |
| P3 | `schedule`, `FAKE_TODAY=20261216`, run id 42 attempt 1 | exit 0; `mode=record`; `key=<prefix>20261216-42-1`; `prefix` matches `^kayghd-testmon-v1-Linux-X64-[0-9a-f]{16}-$` |
| P4 | `workflow_dispatch` | `mode=record` |
| P5 | `push` | `mode=full`; `reason=push runs the whole suite` |
| P6 | `pull_request`; merge changes `tests/fixtures/a/b.pdf`; `DATA_PATHS=$'  tests/fixtures/*  \n'` | `mode=full`; `reason=tests/fixtures/a/b.pdf matches testmon data path tests/fixtures/*` |
| P7 | `pull_request`; merge changes `pkg/conftest.py` only, `DATA_PATHS` empty | `mode=full`; reason names `*/conftest.py` |
| P7b | `pull_request`; merge changes `uv.lock` only, `DATA_PATHS` empty | `mode=full`; reason names `uv.lock` |
| P7c | `pull_request`; merge changes `sub/pyproject.toml` only | `mode=full`; reason names `*/pyproject.toml` |
| P7d | `pull_request`; merge changes `.coveragerc` only | `mode=full`; reason names `.coveragerc` |
| P7e | `pull_request`; merge changes `src/lib.rs` only, `DATA_PATHS` empty | `mode=full`; `reason=src/lib.rs matches built-in force-full pattern *.rs` |
| P7f | `pull_request`; merge changes `bindings/Cargo.toml` only, then (a second case) `Cargo.lock` only | `mode=full`; reason names `*/Cargo.toml`, then `Cargo.lock` |
| P8 | `pull_request`; merge changes `src/m.py` only | `mode=select`; `key` begins with `prefix` |
| P9 | `pull_request`; single-commit repo, no `origin` remote | `mode=full`; `reason` begins `changed files unavailable` |
| P10 | `INPUTS_JSON='{"a":1,"b":"x"}'` vs `'{"b":"x","a":1}'`, then `'{"a":2,"b":"x"}'` | same `prefix` for the first two; different for the third |
| P11 | `pull_request`; merge renames `tests/fixtures/x.json` → `data/x.json`, `DATA_PATHS=tests/fixtures/*` | `mode=full` (the old side of the rename is listed) |
| D1 | `MODE=record`, `COVERAGE=true`, pyproject `[tool.coverage.run] source=["pkg"]`, `branch=true` | `selected=false`, `selection=full`, `line-coverage=true`, `pytest-args=--testmon-noselect --cov-config=$RUNNER_TEMP/kayghd-testmon/coverage.toml --cov-fail-under=0`; that file parses with `tomllib` to `{"tool":{"coverage":{"run":{"source":["pkg"],"branch":false}}}}`; summary contains `line coverage only` |
| D1b | `MODE=record`, `COVERAGE=false` | `line-coverage=false`, `pytest-args=--testmon-noselect`; no file under `$RUNNER_TEMP/kayghd-testmon` |
| D1c | `MODE=record`, `COVERAGE=true`, a `.coveragerc` in `$SANDBOX/ws` | exit 1; output contains `::error::testmon: cannot derive a line-only coverage config:` and `.coveragerc`; `$GITHUB_OUTPUT` has no `pytest-args` line |
| D1d | `MODE=record`, `COVERAGE=true`, pyproject as D1, `RUNNER_TEMP` a sandbox dir whose name contains a space | exit 1; output contains `::error::testmon: cannot derive a line-only coverage config:` and names the whitespace; `$GITHUB_OUTPUT` has no `pytest-args` line |
| D2 | `MODE=full`, `REASON=push runs the whole suite` | `selected=false`, `selection=full`, `pytest-args=` (empty); summary contains the reason |
| D3 | `MODE=select`, `MATCHED` empty | `selected=false`, `selection=full`, empty args; summary `no recorded data` |
| D4 | `MODE=select`, `MATCHED=<PREFIX>20261208-1-1`, `FAKE_TODAY=20261216`, `.testmondata` present, `COVERAGE=true`, pyproject as D1 | `selected=true`, `selection=partial`, `line-coverage=true`, `pytest-args=--testmon-forceselect --cov-config=$RUNNER_TEMP/kayghd-testmon/coverage.toml --cov-fail-under=0` |
| D5 | as D4 with `20261207` | `selected=false`, `selection=full`; summary `9 days old (limit 8)` |
| D6 | as D4, `COVERAGE=false` | `pytest-args=--testmon-forceselect`; `line-coverage=false` |
| D6b | as D4, `setup.cfg` with a `[coverage:run]` section in `$SANDBOX/ws` | exit 0; `selected=false`, `selection=full`, `line-coverage=false`, empty args; summary contains `cannot derive a line-only coverage config` and `setup.cfg` |
| D6c | as D4, `RUNNER_TEMP` set to a sandbox dir whose name contains a space | `selected=false`, empty args; summary names the whitespace refusal |
| D7 | `MODE=select`, `MATCHED=<PREFIX>notadate-1-1` | `selected=false`; summary `unreadable record key` |
| D8 | as D4, no `.testmondata` in cwd | `selected=false`; summary `restored record has no .testmondata` |
| D9 | `MODE` empty | `selected=false`, `selection=full`, `line-coverage=false`, empty args; summary `no plan` |

`line-coverage-config.py` cases (in `tests/test_testmon.sh`, the script run directly with the
host `python3`, cwd `$SANDBOX/ws`, out file `$SANDBOX/out/coverage.toml`). "Round-trips" means:
`tomllib` on the out file gives exactly the input's `tool.coverage` with `run.branch` set to
`false`.

| Id | Input `pyproject.toml` | Expected |
|---|---|---|
| C1 | marginalia's shape: `run` `source=["marginalia"]`, `branch=true`; `report` `fail_under=96.5`, `precision=2`, `include_namespace_packages=true` | exit 0; round-trips; `report` keys unchanged, `fail_under` still `96.5`. **Corrected:** `source` is now rewritten to `["src/marginalia"]` (and C2's to `["src/parsim"]`); see `docs/specs/2026-12-17-testmon-coverage-source.md` §5.1 |
| C2 | parsim's shape: `run` adds `parallel=true`, `patch=["subprocess"]` | exit 0; round-trips; `parallel` and `patch` unchanged |
| C3 | governalia's shape: `source=["src/governalia"]` and no `include_namespace_packages` | exit 0; round-trips; `source` is the same relative string |
| C4 | every value type the emitter handles: `paths = {src = ["src/", "/ci/*/src/"]}`, `exclude_also = ['if TYPE_CHECKING:', '\.\.\.$', 'raise NotImplementedError\("x"\)']` (backslashes, quotes), a float, a nested plugin table, a key with a dash, a string with a non-BMP character (`"pragma: no cover 🙈"` in `exclude_also`), and a string containing U+007F (DEL) | exit 0; round-trips |
| C5 | no `[tool.coverage]` | exit 0; out file is exactly `run.branch = false` under `tool.coverage` |
| C6 | `run.branch = false` already | exit 0; round-trips (idempotent) |
| C7 | a TOML date value under `report` | exit 1; stderr names the key |
| C8 | `.coveragerc.toml` present beside pyproject | exit 1; stderr names `.coveragerc.toml` |
| C9 | `tox.ini` with only a `[testenv]` section | exit 0 (no `coverage:` section, not refused) |

The C1–C3 inputs follow the tracker's description of those repos' `[tool.coverage]` tables
(Q-D binding input). They are the real repos' settings, copied, not invented values.

Inline-step test, added to `tests/test_testmon.sh` with the `extract_run` pattern of
`tests/test_gpu_lock_inputs.sh:10-35`: extract the `pytest` step's `run`. Put stub
`.venv/bin/pytest` in the sandbox that logs `$*` to `$CALLS_LOG`. Run with `GPU_LOCK=false`
and `COVERAGE=false`:

| Id | Setup | Expected |
|---|---|---|
| S1 | `TESTMON_ARGS=` | calls log is exactly the pytest-args words (no extra empty argument) |
| S2 | `TESTMON_ARGS='--testmon-forceselect --cov-config=/tmp/rt/kayghd-testmon/coverage.toml --cov-fail-under=0'` | calls log is those three words followed by the pytest-args words |

`${{ inputs.pytest-args }}` is substituted by a fixed string before running, as the GPU-lock
test does with its own expressions.

### 5.2 Static checks

Before the merge of `origin/main` (this branch as built):
- `tests/check-python-test-additive.sh` rebaselined (§4.7, now with both outputs) → `ok`. A
  negative probe, run by hand once and not committed: drop `inputs.testmon &&` from the Restore
  step's `if` → the check prints a `(2)` failure naming that step.
- `tests/check-shared-steps.sh` → `ok`, unchanged.
- `uvx --from actionlint-py==1.7.12.25 actionlint` → exit 0, with no new ignore in
  `.github/actionlint.yaml`.
- `bash tests/run.sh` → `tests/run.sh: all 8 file(s) passed`.

After the merge and the §4.9 reconcile:
- `check-python-test-additive.sh` is gone. `check-skip-additive.sh` and
  `check-shared-steps.sh` are ok with the §4.6/§4.9 extensions, and the §4.9 negative probe
  fails as stated.
- actionlint → exit 0.
- `bash tests/run.sh` → `tests/run.sh: all 9 file(s) passed`: the 8 on `841d844`
  (`git ls-tree origin/main tests/`) plus `test_testmon.sh`.

### 5.3 Caller verification on marginalia (real suite, before any merge)

Pilot: marginalia (R-pilot), on its self-hosted `remote-gpu` runner. Load
`penstock:gpu-run-serialization` before the runs: the runner host is shared, although this
suite takes no GPU lock (`gpu-lock: false`). Precondition: `feat/21-testmon-selection` is
pushed to `KayGHD/KayGHD`.

Scratch branch `ci/testmon-pilot` in `KayGHD/marginalia`, never merged. It is rebuilt from
the current `origin/main` right before the runs, not reused from `931bdaf`
(`verify-steps.md`): marginalia `main` has moved since, and every comparison below is between
runs of one scratch tree. The rebuild:
- `pyproject.toml` dev extra gains `pytest-testmon`; `uv lock`.
- `test.yml`: `uses: KayGHD/KayGHD/.github/workflows/python-test.yml@feat/21-testmon-selection`
  (the reconciled head); `testmon: true`; `testmon-data-paths` = `tests/fixtures/*`,
  `tests/support/*`, `src/marginalia/data/*`, `src/marginalia/storage/migrations/*` (§3.7);
  triggers gain `workflow_dispatch:`, and `pull_request.branches` gains `ci/testmon-pilot`.
- `coverage-gates`' `if` gains `&& needs.test.outputs.testmon-line-coverage != 'true'`. The real
  no-ratchet flag (§4.5) is the adoption follow-up's. For verification, skipping the job on
  record and selected runs proves the output is wired.
- A scratch-only job `testmon-outputs` (`needs: test`, `if: ${{ !cancelled() }}`, on the same
  runner labels) with one step:
  `echo "testmon-selected=${{ needs.test.outputs.testmon-selected }} testmon-line-coverage=${{ needs.test.outputs.testmon-line-coverage }}" >> "$GITHUB_STEP_SUMMARY"`.
  The REST job object carries no outputs, so this summary line is how every stage below reads
  the two outputs. Below, "outputs line" means that job's summary line.

Stages, in run order (V4 first: it is the baseline V1 is compared with):

- **V4 baseline: the same tree without testmon.** Branch `ci/testmon-pilot-baseline` off
  `ci/testmon-pilot`. It removes both `testmon` and `testmon-data-paths` from `test.yml`; with
  only `testmon` removed, `Testmon plan` exits 1 by design (case P1). Open a draft PR against
  `ci/testmon-pilot`. Expect:
  - `test` green; no testmon step executed (all four `skipped` in `gh run view --json jobs`);
  - outputs line `testmon-selected=false testmon-line-coverage=false`;
  - `coverage.json` with `meta.branch_coverage == true`; `coverage-gates` running and green.
  Keep its passed/failed/skipped counts (pytest's final line in `gh run view --log`) as the
  baseline. **Corrected:** its `files` key set is no longer a baseline. The line-coverage check
  is the local comparison in V1. It is a branch-coverage whole-suite run of the scratch tree. The only
  differences are the two removed inputs and the scratch job; `pytest-testmon` is installed
  but inactive without its flags (§3.3). Any existing caller run on `@v2` is also unaffected by
  construction (§4.7).
- **V1 recording (schedule-equivalent).** `gh workflow run test.yml -R KayGHD/marginalia --ref
  ci/testmon-pilot`. `workflow_dispatch` stands in for `schedule`: both map to `mode=record`
  through one code path (§4.3 step 5, unit P3/P4), and a scheduled run cannot run on a
  non-default branch (§3.6). Expect:
  - `test` green, with no `TestmonException`. The summary reads `testmon: recording run, whole
    suite; line coverage only, coverage floor not enforced`;
  - the pytest log line `testmon: selection deactivated`, and the pytest command line in the
    log contains `--cov-config=` under `_temp/kayghd-testmon/coverage.toml` and
    `--cov-fail-under=0`;
  - the same passed/failed/skipped counts as V4. The coverage total differs by design
    (line-only vs combined);
  - from the V1 `reports` artifact: `coverage.json` has `meta.branch_coverage == false`;
  - the line-coverage check replaces the earlier `files` key-set comparison, which could not
    see dropped lines. For every file, the testmon record run's `executed_lines` set and
    `summary.covered_lines` equal those of a non-testmon run of the same tree through the same
    derived config, and both runs have the same file set. A plain V4 run is a branch run, so
    the comparison runs on the real suite locally as
    `docs/specs/2026-12-17-testmon-coverage-source.md` §5.3. Any difference: stop and debug;
  - outputs line `testmon-selected=false testmon-line-coverage=true`; `coverage-gates` skipped;
  - `gh api repos/KayGHD/marginalia/actions/caches --jq '.actions_caches[] | select(.key|startswith("kayghd-testmon-"))'`
    lists one entry, with `ref` `refs/heads/ci/testmon-pilot` and the key's date today.
    Record `size_in_bytes` in the PR description; this is the R-brief-q4 measurement.
- **V2 selecting PR.** Branch `ci/testmon-pilot-select` off `ci/testmon-pilot`. Choose the edit
  from V1's `coverage.json`: a module under `src/marginalia/` (not in a data path) and a line
  inside a function body (not a `def`, decorator or module-level line) that V1 lists in
  `executed_lines`. A module-level line is fingerprinted into the module block that every
  importing test depends on, so editing one could select every such test. Change that line behaviour-neutrally, for example a
  reworded log string or an equivalent expression. Open a draft PR against
  `ci/testmon-pilot`. Expect:
  - `test` green, with no `TestmonException`. The summary reads `testmon: selected run, record
    from <V1 date> (0 days old); line coverage only, coverage floor not enforced`;
  - V2's passed count is below V1's (pytest's final line in each log);
  - `coverage.json` with `meta.branch_coverage == false`, and the chosen line in that module's
    `executed_lines` (so the selected tests did run the change);
  - outputs line `testmon-selected=true testmon-line-coverage=true`; `coverage-gates` skipped;
  - the job time recorded beside V1's.
- **V3 data-path PR.** Branch `ci/testmon-pilot-data` off `ci/testmon-pilot`. It changes one
  file under `tests/fixtures/` byte-neutrally, such as a trailing newline on a text fixture
  that its tests normalise. Check before pushing: the fixture's tests pass locally with the
  change. Open a draft PR against `ci/testmon-pilot`. Expect:
  - `test` green, with the summary `testmon: whole suite — tests/fixtures/<file> matches
    testmon data path tests/fixtures/*`;
  - the same passed/failed/skipped counts as V4;
  - `coverage.json` with `meta.branch_coverage == true` (no derived config on a whole-suite run);
  - outputs line `testmon-selected=false testmon-line-coverage=false`; `coverage-gates` running
    and green (floor and ratchet as today).

The runs use the branch head after the §4.9 reconcile, so they also exercise the merged #20
steps on a testmon caller. On V2, the `kayghd-tested-*` record's `preimage.selection` is
`partial` (download the artifact, `jq .preimage.selection`). On V3 and V4 it is `full`.

Close the draft PRs, delete the four branches and delete the scratch cache entry
(`gh cache delete <key> -R KayGHD/marginalia`) after.

## 6. Out of scope

- marginalia adoption PR (the `pytest-testmon` lock entry, `schedule`, `workflow_dispatch`,
  data paths, the `coverage_gate.py --no-ratchet` flag and its tests) and the week-long
  missed-failure measurement against paired full runs. These are a follow-up issue in
  `KayGHD/marginalia` (R-pilot, R-measure).
- Any edit to a caller repo beyond the §5.3 scratch branches.
- #20's skip logic. The §4.6 wiring happens at re-merge (§4.9).
- drawesome's vitest suite.
- `--testmon-nocollect` on selected runs, which would cut tracing overhead. Its interaction
  with forceselect is unspiked; it is a candidate for after the measurement.
- Recording on PR runs or on pushes (rejected in Q-B/Q-C: the record is the backstop run).
- Refusing `-k` or node ids together with testmon (R-brief-q6: documented only).
- Branch coverage on testmon runs: pytest-testmon refuses it (§3.3). Upstream support, or a
  different selection tool (Q-D option D3), is not pursued.
- Deriving a config from `.coveragerc`, `.coveragerc.toml`, `setup.cfg` or `tox.ini` coverage
  sections: refused (§4.3a step 1). No candidate uses them.

## 7. Open design questions

| # | Question | Resolution |
|---|---|---|
| 1 | Does `workflow_dispatch --ref ci/testmon-pilot` work when `main`'s `test.yml` has no `workflow_dispatch` trigger? The docs require the workflow "in the default branch" and do not say which ref's triggers count (§3.6). | Resolved by V1: the dispatch was accepted with no 422 (marginalia run 49768525094, `verify-steps.md` step 1). |
| 2 | Do pytest-cov and testmon together change the coverage result on a recording run? | Superseded by Q-D/D1. They cannot run together under branch coverage at all (§3.3). Testmon runs are line-only by design, so the total is not compared with a branch run. **Corrected:** yes, they do change it. With a package-name `source`, pytest-testmon's `forward_lines` (`cov._should_trace(file, None)`, no frame) drops every line run inside a test body. With directory sources the record run matches a non-testmon line-only run file by file. The check is per-file `executed_lines` and covered counts, not the file set (`docs/specs/2026-12-17-testmon-coverage-source.md` §5.3). |
| 3 | Does testmon's exit-5→0 conversion (§3.3) hold under xdist `-n 8` when zero tests are selected? | `[unspiked — risk]`. It is not on V2's path (V2 selects some tests). If a selected run with zero tests fails with exit 5, the fix is in `decide`/the workflow, as a follow-up finding. |
| 4 | `.testmondata` size on the pilot | Measured in V1 (`size_in_bytes`). The research's 635 MB rust-cache warning (brief §4) is about size, not mechanism. |
| 5 | Field name `selection` vs #20's `suite` | Settled by #20: merged `841d844` ships `selection` (`skip-if-tested.sh:108`, `:345-346`). The remaining reconcile is the record-time selection value (§4.6, §4.9). |
| 6 | Changed-file source | Resolved: `git diff HEAD^1 HEAD` after a depth-2 fetch (§4.3 step 6). |
| 7 | Additive check | Resolved: rebaseline with an exact allow-list (§4.7). |
| 8 | (Resolved by V1: `Locate`/`Check out the shared scripts` passed on remote-gpu, `verify-steps.md` step 2.) Does the marginalia runner on remote-gpu provide `job.workflow_sha`/`job.workflow_repository`? `testmon` turns on `Locate this workflow's commit`, which fails the job when either is empty (`python-test.yml:162-172`). No python-test caller sets native inputs today, so this is unexercised there (#20 spec §4.5 says the same). | `[unspiked — risk]`. V1 shows it: the `Locate` step logs `shared scripts: KayGHD/KayGHD@<40 hex>`. If it fails with `job.workflow_repository='' job.workflow_sha=''`, stop. The remedy is a runner update on remote-gpu that provides the `job` context fields, an operator task. Testmon is not usable on that runner until then, and the spec does not add a fallback. |
| 9 | How do testmon runs measure coverage, given that pytest-testmon refuses branch coverage? | Resolved by the user (Q-D = D1): line-only through a derived config (§4.3a), floor and ratchet off on testmon runs (§4.5), and a second output `testmon-line-coverage` (§4.1). Mechanism spiked (§3.3, §3.8); real-suite check in V1/V2. **Corrected:** the measurement is usable only with the derived config naming package sources by directory (`docs/specs/2026-12-17-testmon-coverage-source.md`). |
| 10 | Does testmon tolerate coverage's `patch = ["subprocess"]` (parsim)? | Toy probe passes (§3.8: both runs complete and record the subprocess-only line). It is not refused. `[unspiked on parsim — risk]`: parsim is not the pilot. Its adoption runs one record run first, and a `TestmonException` or missing subprocess coverage there is a finding for that adoption, not for this change. |
| 11 | Does the derived config reproduce the plain run's measured file set on a real suite? | `[unspiked on a real suite — risk]`. Toy spike matches (§3.8). V1's `files` key-set comparison settles it for marginalia. **Corrected:** the file set matched (164 = 164), but the lines did not. A file-set check cannot see dropped lines. The settling check is the per-file executed-line and covered-count comparison against a non-testmon run through the same derived config (`docs/specs/2026-12-17-testmon-coverage-source.md` §5.3). A probe on marginalia's real suite with a hand-written `source = ["src/marginalia"]` matched: 169 files, 24,691 of 25,325 lines, no per-file difference. The settling check, through the patched script's config, is that spec's §5.3. It ran on marginalia's real suite and passed: a no-testmon run and a `--testmon --testmon-noselect -n 8` run each measured 169 files and 24,721 of 25,343 lines, with identical per-file executed lines. The reference run with the package-name config matched too. |

## 8. Build sequence

| Phase | Work | Size |
|---|---|---|
| 1 | `tests/fakebin/date`; `tests/test_testmon.sh` cases P1–P11 (P7b–P7d included), D1–D9, S1–S2 (red) | 0.5 d |
| 2 | `.github/scripts/testmon.sh` (`plan`, `decide`) to green | 0.5 d |
| 3 | `python-test.yml` edits (§4.1, §4.2); S1–S2 green; actionlint | 0.25 d |
| 4 | Rebaseline `check-python-test-additive.sh` (§4.7); `bash tests/run.sh`; README (§4.8) | 0.5 d |
| 5 | marginalia scratch-branch verification V1–V4 (§5.3) | 0.75 d |

Phases 1–4 are done on this branch (`d0d8222`). The Q-D amendment and the #20 reconcile add:

| Phase | Work | Size |
|---|---|---|
| 6 | `tests/test_testmon.sh`: C1–C9, D1/D1b/D1c/D1d, D4/D6/D6b/D6c and S2 updates (red); the stub `.venv/bin/python` exec-through | 0.25 d |
| 7 | `.github/scripts/line-coverage-config.py` (§4.3a); `decide` builds `<cfg>` and emits `line-coverage` (§4.3); to green | 0.25 d |
| 8 | `python-test.yml`: the `testmon-line-coverage` outputs (§4.1), the `testmon` input description (§4.1) and the pytest comment wording (§4.7 item 3); `check-python-test-additive.sh` allow-list (§4.7 item 4); README contract (§4.8); `bash tests/run.sh`, actionlint | 0.25 d |
| 9 | Orchestrator merges `origin/main`; implementer applies §4.9 (python-test.yml order and guards, `check-skip-additive.sh` allowances, deleting `check-python-test-additive.sh`) and §4.6 (`skip-if-tested.sh` `SELECTION`, the record/upload steps in four jobs, `check-shared-steps.sh`, `test_skip_if_tested.sh` cases); `bash tests/run.sh` → 9 files | 0.5 d |
| 10 | Re-verify V1–V4 on `ci/testmon-pilot` against the reconciled head (§5.3) | 0.25 d |

## Review triage

final-F4: applied — §4.3 step 6

Round 1 (`spec-review-r1/triage.jsonl`, reviewed at `df3d7eb`; s1..s10 = kept rows in order; rulings in `spec-review-r1/design-rulings.md`):

- s1: applied — §4.3 plan 2 imports `testmon`; §3.3 new bullet cites `top_level.txt`/`entry_points.txt`; remedy still names `pytest-testmon`.
- s2: applied — §4.6 reconcile steps 1–4 against `a085ca2`: `record` recomputes the preimage with `SELECTION` from `testmon-decide`, outputs `record-name`, and the upload takes its name from `steps.tested-record`; #20's decide unchanged.
- s3: applied — §3.2 re-cited `check-shared-steps.sh` `:1-5` header, `:43` drop.
- s4: applied — §5.1 stub `.venv/bin/python` passes the `testmon` import by default and fails only with `FAKE_NO_TESTMON=1`.
- s5: applied — §4.6 bullet 2 states #20 already ships `selection` (`skip-if-tested.sh:78-102,338-339` at `a085ca2`); §7 row 5 marked settled by #20.
- s6: applied — §4.3 `FORCE_FULL_BUILTIN` gains `*/pyproject.toml`, `pytest.ini`, `tox.ini`, `setup.cfg`, `.coveragerc`; rationale bullet; §5.1 P7c, P7d.
- s7: applied — §7 row 8 (remote-gpu `job.workflow_*`, shown by V1, operator remedy); §4.9 keeps `Locate` fail-loud for testmon.
- s8: applied — §5.3 V4 removes both `testmon` and `testmon-data-paths`.
- s9: applied — §4.9 places `Save testmon data` after `Upload coverage and pyright reports`, before `Re-publish the PR run's reports`, inside #20's guard, and notes that a skipped push never saves.
- s10: applied — §4.3 `uv.lock` in the built-ins with the package-reset rationale; §5.1 P7b.

Round 2 (`spec-review-r2/triage.jsonl`, reviewed at `a63ed84`):

- r2-n1: applied — §4.9 first bullet says the §4.7 allowances are adapted at re-merge and names Save's position (after `Upload coverage and pyright reports`, before `Re-publish the PR run's reports`), the guarded-`if` comparison, and the union `if` string for `Check out the shared scripts`.

Plan review r1 (`plan-review-r1/triage.jsonl`, reviewed at `3676099`):

- p4: applied — §4.7 item 3 allows a third exact `run` replacement rewording the pytest floor comment to cover `--cov-fail-under=0` on a testmon-selected run.
- p5: applied — §4.9 states that `pytest` has no §4.2 `if` and takes #20's guard as #20 sets it.

Amendment round 2 (user answer Q-D = D1, and #20 merged as `841d844`; orchestrator brief):

- round2-d1-33: applied — §3.3 bullet corrected: testmon raises `TestmonException` beside branch coverage (`testmon_core.py:916-920`; marginalia run 49768525094), plus the line-only probe.
- round2-d1-38: applied — new §3.8 coverage.py/pytest-cov config facts (no `--cov-branch` off switch, lookup order, `.toml` parsing, cwd-relative `source`, `patch`/`parallel`, candidates' settings) with probe results.
- round2-d1-config: applied — new §4.3a `line-coverage-config.py`: stdlib TOML copy of `[tool.coverage]` with only `run.branch = false`, round-trip verified, written to `$RUNNER_TEMP/kayghd-testmon/coverage.toml`, refusals for non-pyproject coverage config.
- round2-d1-42: applied — §4.2/§4.3 decide: `<cfg> --cov-fail-under=0` on record and select runs with `COVERAGE=true`; new `line-coverage` output; record runs fail loud when the config cannot be derived, select runs fall back to the whole suite; summary lines say "line coverage only".
- round2-d1-41: applied — §4.1 second output `testmon-line-coverage` (workflow and job), with the reason for two outputs rather than a changed meaning.
- round2-d1-45: applied — §4.5 rewritten: line-only on testmon runs, floor off on record runs too, branch and floor kept on every other run; caller `coverage-gates` keys `--no-ratchet` on `testmon-line-coverage`, and what a record run's report means for it.
- round2-d1-47: applied — §4.7 item 3 comment wording ("on a testmon run"), item 4 both outputs, and a note that the derived config needs no other workflow change.
- round2-d1-48: applied — §4.8 README contract lines.
- round2-d1-5: applied — §5.1 stub exec-through, D1/D1b/D1c/D4/D6/D6b/D6c/D9/S2, C1–C9; §5.2 before- and after-merge checks; §5.3 V1 file-set equality and `branch_coverage` assertions, V2/V3/V4 line/branch assertions, and `partial`/`full` record checks after the reconcile.
- round2-d1-7: applied — §7 rows 1, 2 and 8 resolved or superseded by `verify-steps.md`; rows 9–11 added (D1, parsim `patch`, file-set reproduction).
- round2-d1-8: applied — §8 phases 6–10; Effort and Status lines.
- round2-20-46: applied — §4.6 re-cited against `841d844` (`skip-if-tested.sh:89-113,108,345-346,373-391,115-120`; `python-test.yml:194,249,549-574`), reconcile steps 1–5 including `check-shared-steps.sh` `PER_JOB_ENV`/`PINNED_IF`.
- round2-20-49: applied — §4.9 rewritten as the concrete reconcile against `841d844`: conflict resolution per file, the resolved python-test.yml step order and guards, where selection enters the record, and the `check-skip-additive.sh` allowances.
- round2-20-front: applied — frontmatter Depends on / Origin / Last revised.

Round 3 (`spec-review-r3/triage.jsonl`, reviewed at `134f809`; rulings in `progress.md` "R3 spec review"):

- round3-r3-1: applied — §5.3 rebuilds `ci/testmon-pilot` from current marginalia `origin/main` before the runs; V4 (same tree, testmon inputs removed, branch coverage) runs first and is the baseline for V1's counts and `files` key set, and for V3's counts.
- round3-r3-2: applied — §5.3 scratch-only `testmon-outputs` job (`needs: test`) echoes both outputs to its step summary; V1–V4 assert that "outputs line"; the `gh api` read wording is gone.
- round3-r3-3: applied — §4.4 `workflow_dispatch` bullet: every gate except the coverage floor and ratchet (D1), which push and whole-suite PR runs still enforce.
- round3-r3-4: applied — §4.1 `testmon` input description: both record and select runs measure line coverage only with the floor off. (It changes the §4.1 mapping the additive allow-list pins, so the workflow and the check change with it.)
- round3-r3-5: applied — §4.3a step 3 `json.dumps(value, ensure_ascii=False)` with the reason; §5.1 C4 adds a non-BMP string.
- round3-r3-6: applied — §4.3 decide table: both refusal rows include `$RUNNER_TEMP` with whitespace; §4.3a whitespace paragraph points at them; §5.1 D1d; §8 phase 6.
- round3-r3-7: applied — §5.3 V2 picks the edited line from V1's `executed_lines` and asserts V2 passed < V1 passed and the line in V2's `executed_lines`, not the presence of "deselected".
- round3-r3-8: applied — §4.8 "the two input rows and the two output rows".

Round 4 (`spec-review-r4/summary.md`, verify-only at `d10ced9`):

- round4-N1: applied — §4.3a step 3 escapes U+007F after `json.dumps(..., ensure_ascii=False)`, with the reason; §5.1 C4 adds a DEL-bearing string.
- round4-N2: applied — §8 phase 8 lists the `testmon` input description edit (§4.1).
- round4-N3: applied — §5.3 V2 picks a line inside a function body (not a `def`, decorator or module-level line) from V1's `executed_lines`.

Final review r2 (ledger `progress.md` "FINAL R2"):

- final-r2-FR2-I1: applied — §4.3 `FORCE_FULL_BUILTIN` gains `*.rs`, `Cargo.toml`, `*/Cargo.toml`, `Cargo.lock` with the "Third, Rust" rationale (Python-only fingerprints; `--reinstall-package` keeps the version); §2 mention; §5.1 P7e (`src/lib.rs`) and P7f.

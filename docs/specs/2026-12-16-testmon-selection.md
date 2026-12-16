---
Date: 2026-12-16
Last revised: 2026-12-16 (spec review r1)
Status: Plan-ready
Branch: feat/21-testmon-selection
Roadmap: KayGHD/KayGHD#21 (companion: #20, skip the post-merge run)
Effort: about 2.5 days (see §8)
Depends on: nothing in code; #20 merges first and this branch re-merges over it (§4.9); caller verification needs a marginalia scratch branch (§5.3)
Origin: issue #21, research brief, questions Q-A/Q-B/Q-C and orchestrator rulings (scratch dir `~/.local/state/kayghd-orchestration/KayGHD/21/`)
closes: ["#21"]
---

# Opt-in pytest-testmon selection in python-test.yml

## 1. Overview

`python-test.yml` gains an opt-in input `testmon` (default `false`). When a caller sets it, the
`test` job does one of three things, decided by the triggering event:

- **Record** (`schedule`, `workflow_dispatch`): run the whole suite with
  `--testmon-noselect` from an empty testmon database, keep every gate (coverage floor
  included), and on success save `.testmondata` to the Actions cache under a key that carries
  the date.
- **Select** (`pull_request`): restore the newest recorded database for the same inputs. If one
  exists, is at most 8 days old, and the PR touches no force-full path, run pytest with
  `--testmon-forceselect`, so only the affected tests that also match the caller's `-m` run.
  The run keeps diff coverage, drops the coverage floor (`--cov-fail-under=0`) and reports
  itself as selected. Otherwise run the full suite exactly as today.
- **Full** (every other event, `push` included): run exactly as today with no testmon flags.

The workflow exposes a `workflow_call` output `testmon-selected` (`true` or `false`) so the
caller's `coverage-gates` job can skip its ratchet on a selected run. It also exposes a step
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
collection-time hooks are invisible to it (the built-in force-full list in §4.3 covers the
configuration files and `uv.lock`). The design answers those gaps three ways: a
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
- With pytest-cov's plugin present, collection stays on (`configure.py:53-54`).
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

## 4. Desired state

### 4.1 Inputs and outputs

Appended after `native-module` in `on.workflow_call.inputs`:

```yaml
      testmon:
        description: >
          Select tests with pytest-testmon. schedule and workflow_dispatch runs run the
          whole suite and record; pull_request runs restore the newest record of at most
          8 days and run only the affected tests, with the coverage floor off; every other
          event runs as without testmon. Needs pytest-testmon in the locked dev extra.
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
        description: "'true' when pytest ran a testmon selection (coverage floor off), else 'false'"
        value: ${{ jobs.test.outputs.testmon-selected }}
```

Job `test` gains, after `timeout-minutes`:

```yaml
    outputs:
      testmon-selected: ${{ steps.testmon-decide.outputs.selected || 'false' }}
```

The `|| 'false'` makes the output `false` whenever the decide step did not run, which covers
every caller without `testmon`. A spike workflow with exactly these blocks lints clean under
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
`conftest.py`, `*/conftest.py`); `SELECTION_FULL=full`, `SELECTION_PARTIAL=partial`.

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
     full and floor-enforced. Everything else a suite reads is the caller's
     `testmon-data-paths` (README, §4.8).

**`decide`** reads `MODE`, `REASON`, `PREFIX`, `MATCHED`, `COVERAGE`, `GITHUB_OUTPUT` and
`GITHUB_STEP_SUMMARY`. It writes `selected`, `selection` and `pytest-args` in one append as its
last action, plus one summary line. It never exits non-zero on a handled path: any doubt is a
full run.

| Case | `selected` | `selection` | `pytest-args` | Summary line |
|---|---|---|---|---|
| `MODE=record` | `false` | `full` | `--testmon-noselect` | `testmon: recording run, whole suite` |
| `MODE=full` | `false` | `full` | (empty) | `testmon: whole suite — <REASON>` |
| `MODE=select`, `MATCHED` empty | `false` | `full` | (empty) | `testmon: whole suite — no recorded data for these inputs` |
| `MODE=select`, `MATCHED` not `<PREFIX><8 digits>-…`, or the date does not parse | `false` | `full` | (empty) | `testmon: whole suite — unreadable record key <MATCHED>` |
| `MODE=select`, age > 8 days | `false` | `full` | (empty) | `testmon: whole suite — record from <date> is <n> days old (limit 8)` |
| `MODE=select`, `.testmondata` absent after restore | `false` | `full` | (empty) | `testmon: whole suite — restored record has no .testmondata` |
| `MODE=select`, age ≤ 8 days | `true` | `partial` | `--testmon-forceselect` plus ` --cov-fail-under=0` when `COVERAGE=true` | `testmon: selected run, record from <date> (<n> days old); coverage floor not enforced` |
| `MODE` empty or unknown (the plan step was skipped or crashed) | `false` | `full` | (empty) | `testmon: whole suite — no plan` |

Age = `(epoch(today) − epoch(date)) / 86400` with GNU `date -u -d <YYYYMMDD> +%s`. Spike
(this session): a record dated 20261208 on 20261216 is age 8 → selected; 20261207 is age 9 →
full. A runner without GNU `date` lands in the unparsable row, a full run. `--cov-fail-under`
is added only with `COVERAGE=true`, because the option exists only when pytest-cov is
installed, which the workflow checks only when `coverage` is on (`python-test.yml:333-337`).

Why the record run starts from an empty database: the plan sets `mode=record` without a
restore. With `--testmon-noselect` every test runs, so the saved database holds exactly the
tests of this run and no rows for deleted tests.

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
- `workflow_dispatch` records as well. It is a whole-suite run with every gate, so it meets the
  backstop's definition. It lets an operator seed the cache at adoption or re-seed it after a
  red schedule without waiting a week. A dispatch on a non-default branch saves into that
  branch's scope only, which matters only to PRs based on that branch (used in §5.3).

### 4.5 Coverage on a selected run (A1)

- Selected runs keep `--cov` and the JSON report, add `--cov-fail-under=0` (overrides the repo
  floor, §3.1), and still upload `coverage.json` in `reports`. `Coverage summary` still prints
  the total against the floor. It does not fail, and the decide summary line says the floor was
  not enforced.
- Every non-selected run, record runs included, keeps the floor exactly as today. Its
  `pytest-args` never contains `--cov-fail-under`.
- Caller contract, which lives in each adopting caller and is specified here only as a
  contract. `coverage-gates` reads `needs.test.outputs.testmon-selected`. When it is `'true'`,
  the caller runs `coverage_gate.py` with diff coverage only (a `--no-ratchet` flag that skips
  the ratchet and keeps diff coverage). Without that change, a selected run's partial total
  fails the ratchet below the floor. That is loud, not silent. The marginalia flag and its
  tests ship with the marginalia adoption follow-up (§6).

### 4.6 Selection marker and the contract with #20 (B3)

- The step output `steps.testmon-decide.outputs.selection` is the one place in #21's change
  that names the field (`selection`) and its values (`full`, `partial`). Its values are the
  `SELECTION_*` constants in `testmon.sh` (§4.3). Anyone reading it does so as
  `${{ steps.testmon-decide.outputs.selection || 'full' }}`, so a run without testmon reads as
  `full` (tracker: "a record without the field reads as full").
- The tracker's ruling (B3): #20 owns the tested-tree record and its `selection: full|partial`
  field, #20 skips a push only on a `full` record, and #21 writes `partial` on selected runs.
  #20 already uses that name and those values. At `a085ca2`, `preimage()` in
  `.github/scripts/skip-if-tested.sh` builds `{v: 1, selection: "full", tree: …}` with
  `selection` a constant (`:78-102`), and `judge` refuses a record unless
  `(.preimage.selection // "full") == "full"` (`:338-339`). That is #20 spec §4.2, §4.4, §4.9 at
  the same commit. No field-name reconcile is needed.
- What the re-merge must change, and why a plain expression in the preimage is not enough.
  #20 computes the preimage and the record name in `find` (`Find a PR run that tested this
  state`), which runs before `Install uv`, so before `Testmon decide`. Its `Upload the tested
  record` step takes `name: ${{ steps.tested-find.outputs.record-name }}` (#20 spec §4.5). A
  selection value is therefore not known when `find` keys the run. Left as is, a selected PR
  run would upload a `full` record under the full key, and a push of the same tree could skip
  on a partial run. The reconcile, specified here against `a085ca2`:
  1. `preimage()` takes `selection` from env `SELECTION`: `partial` when `SELECTION=partial`,
     `full` otherwise (unset, empty or any other value). `find` gets no `SELECTION`, so it keys
     on `full`. That is correct: only a push looks records up, and a push is never selected.
  2. `record` already recomputes the preimage (`write_record` calls `preimage()`,
     `skip-if-tested.sh:366-376`). With the record step's env gaining
     `SELECTION: ${{ steps.testmon-decide.outputs.selection || 'full' }}` (python-test `test`;
     `SELECTION: ''` in python-lint and rust-pyo3, the same parity exception as `REPORTS_ID`,
     because actionlint rejects a step id the job lacks), the record file carries
     `preimage.selection: "partial"` on a selected run. `record` also appends
     `record-name=<record_name_of preimage>` to `$GITHUB_OUTPUT`, and the record step gains
     `id: tested-record`.
  3. `Upload the tested record` takes `name:` and its `record-name != ''` test from
     `steps.tested-record.outputs.record-name` in place of `steps.tested-find.outputs.record-name`.
     A partial record is then uploaded under the partial preimage's name, which no push key
     equals.
  4. #20's `decide`/`judge` is unchanged: a record without `selection` reads as full, and a
     `partial` record is a full run (`R-mismatch`, #20 cases D11/D12).
  Test additions, in #20's `tests/test_skip_if_tested.sh`: `record` with `SELECTION=partial`
  writes `preimage.selection == "partial"` and outputs a `record-name` that differs from the
  one with `SELECTION` unset. `record` with `SELECTION=bogus` writes `full`.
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
     own,` and `# except --cov-fail-under=0 on a testmon-selected run.` (exactly one occurrence).
     The check computes the expected text from the baseline and compares it, with the
     unified-diff report it already prints.
   - The existing `Native build env` allowance is folded into the baseline (it is in `5bf399f`)
     and its special case is deleted.
4. Workflow-level and job-level keys unchanged, except that `on.workflow_call.outputs` equals
   exactly the §4.1 `outputs` mapping and job `test` gains exactly the §4.1 `outputs` mapping.

The header's assertion list is rewritten to these four. `tests/check-shared-steps.sh` needs no
change (it drops `if`, §3.2). It still runs, as proof.

### 4.8 README

New section `## Python tests: python-test.yml` → `### pytest-testmon selection`. It holds the
two input rows and the output row. It gives the per-event behaviour (§1) and the caller
contract:
- `pytest-testmon` in the locked `dev` extra;
- a weekly `schedule:` and a `workflow_dispatch:` trigger on the caller workflow;
- no `cache-mode` below `write` on the calling job;
- the `coverage-gates` diff-only flag on `testmon-selected == 'true'`.

It also states the 8-day rule and the force-full rules (data paths, the built-ins, bash glob
semantics). It notes that `-k` or a `file.py::test` in `pytest-args` combines with selection
(forceselect intersects, R-brief-q6: documented, not refused). On self-hosted runners the cache
goes through GitHub's cache service; the database is small, but its size is measured in §5.3.
The section is overlap-exempt (profile).

### 4.9 Re-merge after #20

#20 merges first (tracker). Its tip retires `check-python-test-additive.sh` for a new
`tests/check-skip-additive.sh` (`BASELINE=5bf399f`, all three workflows). It guards every step
after `Skip if tested` with a skip conjunct, and widens `Check out the shared scripts`' `if`
(#20 spec §4.5, §5.2). When this branch re-merges over it:
- The one surviving additive check is #20's. #21's allowances (§4.7 items 1–4) are adapted to
  #20's layout as they are added, not copied literally. `check-python-test-additive.sh` is not
  resurrected. The adaptations:
  - Position: `Save testmon data` is expected immediately after `Upload coverage and pyright
    reports` and before `Re-publish the PR run's reports`, not appended last. The
    plan/restore/decide steps stay immediately before `pytest`.
  - `if` comparison: each of the four new steps' `if` is compared, string-exact, in #20's
    guarded form of its §4.2 `if` X: `${{ steps.tested.outputs.skip != 'true' && (X) }}`, with
    X the §4.2 expression without its `${{ }}`. `pytest` has no §4.2 `if`: its `if` is #20's guard
    as #20 sets it, and its `env` and `run` allowances (§4.7 item 3) are unchanged.
  - Shared scripts: `Check out the shared scripts`' expected `if` is the union string `${{
    inputs.native-package != '' || inputs.native-module != '' || inputs.testmon ||
    inputs.testmon-data-paths != '' || (job.workflow_sha != '' && job.workflow_repository !=
    '') }}`. `Locate this workflow's commit`'s expected `if` is the §4.2 step 1 string (not
    guarded: it precedes `Skip if tested`).
  - Inputs, workflow `outputs` and job `outputs` (§4.7 items 1 and 4) are added unchanged
    beside #20's `skip-if-tested` input.
- #21's four new steps take #20's skip guard the same way every other post-skip step does
  (the guarded form of their §4.2 `if`: `${{ steps.tested.outputs.skip != 'true' && (X) }}`).
  The three plan/restore/decide steps sit immediately before `pytest`, as in §4.2. `Save testmon
  data` goes immediately after `Upload coverage and pyright reports` and before #20's
  `Re-publish the PR run's reports`. That puts it inside #20's guard range (the steps after
  `Skip if tested` and before `Record the tested state`), so it is guarded like its neighbours.
  The guard is always true for Save in practice: Save runs only in `record` mode
  (`schedule`/`workflow_dispatch`), and #20 skips only default-branch pushes. A skipped job
  never saves. The guard is there for uniformity, so #20's additive check treats it like every
  other post-skip step.
- `Check out the shared scripts`' `if` is the union of both widenings. `Locate this workflow's
  commit` keeps failing loud for testmon: its `if` becomes the native inputs `|| inputs.testmon
  || inputs.testmon-data-paths != ''`, because `testmon.sh` lives in the shared scripts.
  Without them a testmon run cannot plan, and failing beats a silent full run that the caller
  believes is selecting (§7 row 8).
- `selection` is wired into #20's record (§4.6 reconcile steps 1–4).
- `check-shared-steps.sh` follows #20's extension.

This is a reconcile at re-merge, not work for this branch before #20 lands.

## 5. Validation

### 5.1 Unit tests: `tests/test_testmon.sh` (new, `tests/lib.sh` style)

Fakes: a new `tests/fakebin/date` that answers `-u +%Y%m%d` with `$FAKE_TODAY` and execs the
real `date` for anything else, following the `uname` fake pattern (`tests/fakebin/uname:2-7`).
The interpreter stand-in is a stub `.venv/bin/python` in the sandbox. By default it exits 0
and prints `testmon: <sandbox path>/testmon/__init__.py`, so the import check passes on a host
without testmon in its system `python3`. With `FAKE_NO_TESTMON=1` it prints a
`ModuleNotFoundError` line and exits 1 (import fails). The stub never runs a real interpreter. Git: a real repo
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
| P8 | `pull_request`; merge changes `src/m.py` only | `mode=select`; `key` begins with `prefix` |
| P9 | `pull_request`; single-commit repo, no `origin` remote | `mode=full`; `reason` begins `changed files unavailable` |
| P10 | `INPUTS_JSON='{"a":1,"b":"x"}'` vs `'{"b":"x","a":1}'`, then `'{"a":2,"b":"x"}'` | same `prefix` for the first two; different for the third |
| P11 | `pull_request`; merge renames `tests/fixtures/x.json` → `data/x.json`, `DATA_PATHS=tests/fixtures/*` | `mode=full` (the old side of the rename is listed) |
| D1 | `MODE=record` | `selected=false`, `selection=full`, `pytest-args=--testmon-noselect` |
| D2 | `MODE=full`, `REASON=push runs the whole suite` | `selected=false`, `selection=full`, `pytest-args=` (empty); summary contains the reason |
| D3 | `MODE=select`, `MATCHED` empty | `selected=false`, `selection=full`, empty args; summary `no recorded data` |
| D4 | `MODE=select`, `MATCHED=<PREFIX>20261208-1-1`, `FAKE_TODAY=20261216`, `.testmondata` present, `COVERAGE=true` | `selected=true`, `selection=partial`, `pytest-args=--testmon-forceselect --cov-fail-under=0` |
| D5 | as D4 with `20261207` | `selected=false`, `selection=full`; summary `9 days old (limit 8)` |
| D6 | as D4, `COVERAGE=false` | `pytest-args=--testmon-forceselect` |
| D7 | `MODE=select`, `MATCHED=<PREFIX>notadate-1-1` | `selected=false`; summary `unreadable record key` |
| D8 | as D4, no `.testmondata` in cwd | `selected=false`; summary `restored record has no .testmondata` |
| D9 | `MODE` empty | `selected=false`, `selection=full`, empty args; summary `no plan` |

Inline-step test, added to `tests/test_testmon.sh` with the `extract_run` pattern of
`tests/test_gpu_lock_inputs.sh:10-35`: extract the `pytest` step's `run`. Put stub
`.venv/bin/pytest` in the sandbox that logs `$*` to `$CALLS_LOG`. Run with `GPU_LOCK=false`
and `COVERAGE=false`:

| Id | Setup | Expected |
|---|---|---|
| S1 | `TESTMON_ARGS=` | calls log is exactly the pytest-args words (no extra empty argument) |
| S2 | `TESTMON_ARGS='--testmon-forceselect --cov-fail-under=0'` | calls log is `--testmon-forceselect --cov-fail-under=0 <pytest-args words>` |

`${{ inputs.pytest-args }}` is substituted by a fixed string before running, as the GPU-lock
test does with its own expressions.

### 5.2 Static checks

- `tests/check-python-test-additive.sh` rebaselined (§4.7) → `ok`. A negative probe, run by
  hand once and not committed: drop `inputs.testmon &&` from the Restore step's `if` → the
  check prints a `(2)` failure naming that step.
- `tests/check-shared-steps.sh` → `ok`, unchanged.
- `uvx --from actionlint-py==1.7.12.25 actionlint` → exit 0, with no new ignore in
  `.github/actionlint.yaml`.
- `bash tests/run.sh` → `tests/run.sh: all 8 file(s) passed` (7 today + `test_testmon.sh`).

### 5.3 Caller verification on marginalia (real suite, before any merge)

Pilot: marginalia (R-pilot), on its self-hosted `remote-gpu` runner. Load
`penstock:gpu-run-serialization` before the runs: the runner host is shared, although this
suite takes no GPU lock (`gpu-lock: false`). Precondition: `feat/21-testmon-selection` is
pushed to `KayGHD/KayGHD`.

Scratch branch `ci/testmon-pilot` in `KayGHD/marginalia`, from `origin/main`, never merged:
- `pyproject.toml` dev extra gains `pytest-testmon`; `uv lock`.
- `test.yml`: `uses: KayGHD/KayGHD/.github/workflows/python-test.yml@feat/21-testmon-selection`;
  `testmon: true`; `testmon-data-paths` = `tests/fixtures/*`, `tests/support/*`,
  `src/marginalia/data/*`, `src/marginalia/storage/migrations/*` (§3.7); triggers gain
  `workflow_dispatch:` and `pull_request.branches` gains `ci/testmon-pilot`.
- `coverage-gates`' `if` gains `&& needs.test.outputs.testmon-selected != 'true'`. The real
  diff-only flag (§4.5) is the adoption follow-up's. For verification, skipping the job on a
  selected run proves the output is wired.

Stages, each with its assertion:

- **V1 recording (schedule-equivalent).** `gh workflow run test.yml -R KayGHD/marginalia --ref
  ci/testmon-pilot`. `workflow_dispatch` stands in for `schedule`: both map to `mode=record`
  through one code path (§4.3 step 5, unit P3/P4), and a scheduled run cannot run on a
  non-default branch (§3.6). Expect:
  - `test` green, with the summary `testmon: recording run, whole suite`;
  - the pytest log line `testmon: selection deactivated`;
  - the same passed/failed/skipped counts and the same coverage total as the latest green
    `main` run of `test` (from `gh run view --log`). A difference means testmon and
    pytest-cov interact; stop and debug;
  - `gh api repos/KayGHD/marginalia/actions/caches --jq '.actions_caches[] | select(.key|startswith("kayghd-testmon-"))'`
    lists one entry, with `ref` `refs/heads/ci/testmon-pilot` and the key's date today.
    Record `size_in_bytes` in the PR description; this is the R-brief-q4 measurement.
- **V2 selecting PR.** Branch `ci/testmon-pilot-select` off `ci/testmon-pilot`. It changes one
  function body in a module under `src/marginalia/` that is not in a data path. It is a
  behaviour-neutral edit, such as a reworded log string inside that function. Open a draft PR
  against `ci/testmon-pilot`. Expect:
  - `test` green, with the summary `testmon: selected run, record from <V1 date> (0 days old);
    coverage floor not enforced`;
  - pytest reporting deselected tests (`N deselected`) and fewer tests run than V1;
  - `testmon-selected` `true`, so `coverage-gates` is skipped;
  - the job time recorded beside V1's.
- **V3 data-path PR.** Branch `ci/testmon-pilot-data` off `ci/testmon-pilot`. It changes one
  file under `tests/fixtures/` byte-neutrally, such as a trailing newline on a text fixture
  that its tests normalise. Check before pushing: the fixture's tests pass locally with the
  change. Open a draft PR against `ci/testmon-pilot`. Expect:
  - `test` green, with the summary `testmon: whole suite — tests/fixtures/<file> matches
    testmon data path tests/fixtures/*`;
  - the same test count as V1, with no `deselected` from testmon;
  - `coverage-gates` running and green.
- **V4 caller without testmon.** Any existing caller run on `@v2` is unaffected by
  construction (§4.7). In addition, one marginalia PR run on the scratch branch with both `testmon`
  and `testmon-data-paths` removed (with only `testmon` removed, `Testmon plan` exits 1 by
  design, case P1) shows no testmon step executed (all four `skipped` in `gh run view --json jobs`) and
  `testmon-selected` `false`.

Close the draft PRs, delete the three branches and delete the scratch cache entry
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

## 7. Open design questions

| # | Question | Resolution |
|---|---|---|
| 1 | Does `workflow_dispatch --ref ci/testmon-pilot` work when `main`'s `test.yml` has no `workflow_dispatch` trigger? The docs require the workflow "in the default branch" and do not say which ref's triggers count (§3.6). | `[unspiked — risk]`. V1 shows it. If the dispatch API returns 422, stop and ask the user to approve adding `workflow_dispatch:` to marginalia `main`'s `test.yml`. That is a one-line, behaviour-neutral caller edit, and it needs the user's approval because callers are out of scope. |
| 2 | Do pytest-cov and testmon collection together change the coverage total on a recording run? | `[unspiked — risk]`. V1 compares the total with the latest `main` run. |
| 3 | Does testmon's exit-5→0 conversion (§3.3) hold under xdist `-n 8` when zero tests are selected? | `[unspiked — risk]`. It is not on V2's path (V2 selects some tests). If a selected run with zero tests fails with exit 5, the fix is in `decide`/the workflow, as a follow-up finding. |
| 4 | `.testmondata` size on the pilot | Measured in V1 (`size_in_bytes`). The research's 635 MB rust-cache warning (brief §4) is about size, not mechanism. |
| 5 | Field name `selection` vs #20's `suite` | Settled by #20: it ships `selection: full|partial` (`skip-if-tested.sh:97`, `:338` at `a085ca2`). The remaining reconcile is the record-time selection value (§4.6). |
| 6 | Changed-file source | Resolved: `git diff HEAD^1 HEAD` after a depth-2 fetch (§4.3 step 6). |
| 7 | Additive check | Resolved: rebaseline with an exact allow-list (§4.7). |
| 8 | Does the marginalia runner on remote-gpu provide `job.workflow_sha`/`job.workflow_repository`? `testmon` turns on `Locate this workflow's commit`, which fails the job when either is empty (`python-test.yml:162-172`). No python-test caller sets native inputs today, so this is unexercised there (#20 spec §4.5 says the same). | `[unspiked — risk]`. V1 shows it: the `Locate` step logs `shared scripts: KayGHD/KayGHD@<40 hex>`. If it fails with `job.workflow_repository='' job.workflow_sha=''`, stop. The remedy is a runner update on remote-gpu that provides the `job` context fields, an operator task. Testmon is not usable on that runner until then, and the spec does not add a fallback. |

## 8. Build sequence

| Phase | Work | Size |
|---|---|---|
| 1 | `tests/fakebin/date`; `tests/test_testmon.sh` cases P1–P11 (P7b–P7d included), D1–D9, S1–S2 (red) | 0.5 d |
| 2 | `.github/scripts/testmon.sh` (`plan`, `decide`) to green | 0.5 d |
| 3 | `python-test.yml` edits (§4.1, §4.2); S1–S2 green; actionlint | 0.25 d |
| 4 | Rebaseline `check-python-test-additive.sh` (§4.7); `bash tests/run.sh`; README (§4.8) | 0.5 d |
| 5 | marginalia scratch-branch verification V1–V4 (§5.3) | 0.75 d |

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

---
Date: 2026-12-18
Last revised: 2026-12-18
Status: Plan-ready
Branch: feat/29-shared-coverage-gate
Roadmap: KayGHD/KayGHD#29 (follows #21 `docs/specs/2026-12-16-testmon-selection.md` §4.5 and #27 `docs/specs/2026-12-17-testmon-coverage-source.md`)
Effort: about 2.25 days (see §8)
Depends on: #20, #21, #26 and #27, all merged on `main` (`b7a642e`); the dogfood checks in §5.4 need a draft pull request in a caller repo, closed unmerged
Origin: issue #29, research brief and orchestrator rulings (`~/.local/state/kayghd-orchestration/KayGHD/29/research-brief.md`, `progress.md` ## Rulings); user decision "Move gate into KayGHD" (memory `artifacts/ci-test-selection-decisions.md`)
closes: ["#29"]
---

# One coverage gate, shipped from the shared workflows

## 1. Overview

`coverage_gate.py` checks diff coverage on pull requests and holds the coverage floor
(`[tool.coverage.report] fail_under`) with a ratchet. Nine caller repos each carry the same
copy of the script and their own `coverage-gates` job. This change ships the script once, from
this repo, in a new reusable workflow `.github/workflows/coverage-gates.yml`. Its job `gate`
downloads python-test.yml's `reports` artifact from the same workflow run and runs the script,
which this repo checks out at `job.workflow_sha`.

The script gains a `--no-ratchet` flag. The workflow passes it when the caller's
`testmon-line-coverage` input is `'true'`, which means python-test.yml's report is line-only
(a testmon record or selected run). Diff coverage still runs on those pull requests.
`python-test.yml` does not change at all, so callers that do not adopt the gate see no
difference. The script's two pytest suites come into this repo and run under `uvx` from a bash
wrapper that `tests/run.sh` picks up.

The caller migrations are follow-ups and out of scope. In each one, a caller deletes its copy
and its own job, adds a call to `coverage-gates.yml`, and renames its required check from
`coverage-gates` to `coverage-gates / gate`. §4.6 fixes the contract those PRs follow.

Corpus research: skipped. The brief's `Corpora:` line is `none`.

## 2. Why this exists

Each caller's `coverage-gates` job runs the ratchet on every event, and the script has no way
to turn it off. `main` calls `read_floor` and `ratchet` unconditionally
(`coverage_gate.py:595`, `:637`, kayghd-toolkit
[`d6388435`](https://github.com/KayGHD/kayghd-toolkit/blob/d6388435d57dcb8352137df5cfa9f0cf524ca0d9/.github/scripts/coverage_gate.py)).

On a testmon run, python-test.yml's `coverage.json` is line-only, and on a selected run it is
also partial (`python-test.yml:151-155`, `testmon.sh:256-259`, `:319`). The floor, though, was
set on the combined line and branch figure. So the ratchet fails in one of two ways: the
line-only total sits more than the slack above the floor, or the partial total falls below it
(`docs/specs/2026-12-16-testmon-selection.md:621-631`). To avoid that, marginalia skips the
whole job on testmon runs, and so loses diff coverage on exactly the pull requests testmon
speeds up (marginalia `test.yml:146`,
[`fdb08d09`](https://github.com/KayGHD/marginalia/blob/fdb08d094e744b1fb32ab956252799f0a29022f0/.github/workflows/test.yml#L146)).

The user decided on 2026-12-17 to move the gate into KayGHD, with a no-ratchet path. The
rejected alternative was a `--no-ratchet` flag in each copy (memory
`artifacts/ci-test-selection-decisions.md`, "Decision"). One copy also ends the nine-way
drift risk: today the script sits byte-identical, at sha256 prefix `2adc8004339b`, in nine
repos (research brief §1; `sha256sum` of the kayghd-toolkit copy in this session prints
`2adc8004339b59df…`).

## 3. Current state

Citations in this repo are at `b7a642e` (this worktree, clean). Caller citations are at the
default-branch SHAs fetched this session: kayghd-toolkit `d6388435`, marginalia `fdb08d09` and
PenStock `ca1d9d2d`.

### 3.1 `coverage_gate.py` (kayghd-toolkit copy, 659 lines, stdlib only)

- **Arguments.** `_parser` (`:553-576`) takes:
  - `--coverage-json` (required) and `--pyproject` (default `pyproject.toml`);
  - `--base` or `--diff-file` (mutually exclusive), and `--repo-root` (default `.`);
  - `--source-root` (repeats, `action="append"`);
  - `--diff-threshold` (default 90), `--ratchet-slack` (default 0.5) and `--summary`.

  There is no flag that skips the ratchet.
- **`main` (`:588-655`).**
  - It reads the report (`:591-594`), then calls `read_floor(args.pyproject)` (`:595`).
  - When `--source-root` is given, it runs `check_source_root_config` and `check_source_root` (`:599-602`).
  - For `--base HEAD^1`, it calls `require_merge_head` (`:604-605`), then `git_changed_lines` (`:606-607`).
  - Any `GateError` exits 2 with a "Could not run" summary (`:633-636`).
  - Then `ratchet(...)` runs unconditionally (`:637`), and the job exits `0 if (r.ok and diff_ok) else 1` (`:654-655`).
- **`read_floor` (`:176-194`)** raises `GateError` when `fail_under` is absent (`:183-184`), and so exits 2.
- **`ratchet` (`:402-430`)** fails below the floor, or more than `slack` above it, and names the floor to commit.
- **`render_summary` (`:437-498`)** always writes the row `| Floor (\`fail_under\`) | <floor> |` (`:458`) and the line `**Floor check:** pass|FAIL — <message>` (`:477`).
- **`require_merge_head` (`:501-518`)** runs `git rev-parse -q --verify HEAD^2` and refuses when it fails.
- **`git_changed_lines` (`:521-550`)** runs `git diff ... -M <base>...HEAD`.
- **Diff coverage on a line-only report** counts statements only: `diff_coverage` counts arcs only `if branch` (`:363`, `:379`).

### 3.2 The script's tests (kayghd-toolkit)

- **`tests/ci/test_coverage_gate.py`** (1234 lines; 106 `def test_` lines by `grep -c`) loads the script through `_script_loader.load_script` from `parents[2]/.github/scripts/coverage_gate.py` (`:14-18`).
- **`tests/ci/test_coverage_gate_git.py`** (437 lines; 12 tests) runs real git with the host git config masked (`git_env` fixture, `:33-49`), and `sys.executable -m coverage run`/`json` (`:337`, `:347`), so it needs coverage.py importable.
- **`tests/ci/_script_loader.py`** (23 lines).
- **Verbatim run in this layout.** The three files, copied verbatim into a scratch tree laid out as this repo would hold them (`tests/coverage_gate/` and `.github/scripts/coverage_gate.py`, `/tmp/spec29/kg`), pass under `uvx`:

  ```
  $ PYTHONDONTWRITEBYTECODE=1 uvx --python 3.12 --from pytest==9.2.0 --with coverage==7.18.0 \
      pytest -q -p no:cacheprovider tests/coverage_gate
  153 passed in 0.78s
  ```

  The run leaves `git status` showing only the copied files: no `__pycache__` and no `.pytest_cache`.

### 3.3 The callers' gate job

| Repo | Gate job (`.github/workflows/test.yml`) | `if` | Source roots |
|---|---|---|---|
| kayghd-toolkit | `:28-73` | `!cancelled()` | none (glob `run.omit`; comment `:61-64`) |
| marginalia | `:137-185` | `!cancelled() && needs.test.result != 'skipped' && needs.test.outputs.testmon-line-coverage != 'true'` (`:146`) | `src/marginalia` (`:178`) |
| PenStock | `:48-96` | `!cancelled() && needs.test.result != 'skipped'` (`:57`) | three (`:87-89`) |

Every gate job follows the same pattern:
- `needs: test`, `runs-on: [self-hosted, remote-gpu]`, `timeout-minutes: 15` and `UV_PYTHON_PREFERENCE: only-managed`.
- It checks out with `fetch-depth: 0`. The comment reads "HEAD^1...HEAD needs the merge commit's first parent, which a depth-1 clone lacks".
- It downloads `reports` into the workspace (marginalia with `continue-on-error: true`, `:157-163`), installs uv, and runs `uv run --no-project --python 3.12 python .github/scripts/coverage_gate.py` with `--diff-threshold 90 --ratchet-slack 0.5`, adding `--base HEAD^1` on `pull_request`.

The other six repos are in brief §1 and §3: the same policy, with `runs-on` and the action pins differing.

### 3.4 `python-test.yml` and its contracts

- The workflow outputs are `testmon-selected` and `testmon-line-coverage` (`:147-155`). The job outputs default to `'false'` when `testmon-decide` did not run (`:166-168`).
- **Shared scripts.**
  - "Locate this workflow's commit" (`:213-223`) fails on an empty `job.workflow_repository` or a malformed `job.workflow_sha`.
  - "Check out the shared scripts" (`:225-233`) sparse-checks-out `.github/scripts` at `job.workflow_sha` into `.kayghd-ci`.
- `actions/checkout@v7` runs at the default depth (`:208`).
- Install uv is pinned: `astral-sh/setup-uv@36300bab3f61b84e19f32b6bd26b7897f3c7e951 # v10.4.2` (`:292`). `gh api repos/astral-sh/setup-uv/git/ref/tags/v10.4.2` resolves to that SHA.
- **Reports.**
  - The `reports` artifact (`coverage.json`, `pyright.json`) is uploaded under `always()` (`:615-625`).
  - On a #20-skipped push, "Re-publish the PR run's reports" uploads the PR run's `reports` (`:634-641`).
  - A push is skipped only on a `full` record (README `:31`). A whole-suite PR run reports `line-coverage=false` (`testmon.sh` `whole_suite`, `:228-231`). So a re-published report is a branch-coverage report, and the ratchet is valid on it. This is reasoning from the code (brief §1, last "Holds" bullet); it has not been observed on a testmon caller's skipped push.
- **`toJSON(inputs)` feeds two keys:**
  - the testmon cache prefix: `testmon.sh:191-192` hashes `INPUTS_JSON` (`python-test.yml:445`), and the prefix carries no workflow SHA;
  - the skip-if-tested preimage: `python-test.yml:242`, `:651`, `skip-if-tested.sh:112-116`. The preimage also carries `workflow_sha`.

### 3.5 Tests and checks in this repo

- **`tests/run.sh:7`** runs every `tests/test_*.sh` and `tests/check-*.sh`. There is no pytest harness and no `pyproject.toml`.
- **`tests/check-skip-additive.sh`** compares only `python-test.yml`, `python-lint.yml` and `rust-pyo3.yml` with `BASELINE=5bf399f` (`:39-40`). Its rule (3) pins those files' job ids (`:28-31`; `check_jobs`, `:458-462`, over `EXPECT`, `:391-395`).
- **`tests/check-shared-steps.sh`**:
  - It reads python-test.yml, rust-pyo3.yml and python-lint.yml (`:34-37`).
  - It requires each rust-pyo3 job to carry "Locate this workflow's commit" and "Check out the shared scripts", equal key for key except `if` to python-test.yml job `test`'s (`:75-96`). python-lint's checkout gets the same check (`:98-109`).
  - It knows no fourth workflow.
- **`tests/lib.sh` `extract_run WORKFLOW STEP_NAME DEST` (`:77-96`)** reads only `jobs.test.steps` (`:87`). It is how `tests/test_gpu_lock_inputs.sh` runs inline step bodies (`:11-15`).
- **`.github/actionlint.yaml:1-13`** ignores the `workflow_(sha|repository)` property messages per workflow path, for three workflows. A spike in this session showed that a fourth workflow reading `job.workflow_*` makes actionlint report `property "workflow_repository" is not defined in object type`, and that an added `'**/coverage-gates.yml'` entry silences it (§4.3).

### 3.6 Check names of reusable-workflow jobs

GitHub names a check run from a called workflow `<caller job id> / <called job id>`, and a
matrix job gets its matrix values appended. This is observed, not documented: the GitHub
reusable-workflow and contexts pages fetched this session say nothing on check naming, and a web
search turned up only an open runner issue (`actions/runner`, "required checks not passing for
reusable workflows").

The observation comes from PenStock `ca1d9d2d`
(`gh api repos/KayGHD/PenStock/commits/ca1d9d2d…/check-runs`):

```
coverage-gates        success   (a plain caller job)
test / test           success   (caller job `test` → python-test.yml job `test`)
lint / lint (3.12)    success   (caller job `lint` → python-lint.yml job `lint`, matrix 3.12)
```

## 4. Desired state

### 4.1 Shape: a separate reusable workflow, `coverage-gates.yml`

**Chosen.** A new `.github/workflows/coverage-gates.yml`, `on: workflow_call` only, with one job
`gate`. A caller adds a job that `needs` its python-test.yml job and passes
`testmon-line-coverage` through.

**Accepted trade-off.**
- Each caller writes a job of about ten lines (§4.6), and it must pass
  `testmon-line-coverage` itself; the gate cannot read python-test.yml's outputs directly.
- This repo gains a fourth reusable workflow, and the actionlint config, `check-shared-steps.sh`
  and the README must cover it.
- A forgotten `testmon-line-coverage` is a startup error rather than a silent ratchet on a
  line-only report: the input is `required: true` (§4.2).

**Rejected: a second job inside `python-test.yml`** (brief §7 Q1 (a)), for these costs:

1. **Every python-test caller gets new keys at its next pin move.** The new inputs land in
   `toJSON(inputs)`. That changes the testmon cache prefix (`testmon.sh:191-192`), and the
   prefix carries no workflow SHA. A spike in this session shows one added key changing the
   16-hex prefix hash (`23746d4c5cf03f0d` → `3b2aaaddce6c3e15`, `jq -S -c . | sha256sum` as at
   `testmon.sh:191`). marginalia's PRs would then run the whole suite until its next record run.
   The skip-if-tested preimage changes too, but it already changes on any pin move through
   `workflow_sha` (`skip-if-tested.sh:115`), so that cost is not new.
2. **`check-skip-additive.sh` must be rebaselined.** Its rule (3) pins job ids (`check_jobs`, `:458-462`), and
   its header requires the next change to python-test.yml to rebaseline `BASELINE` or retire
   the check (`:34-35`).
3. **Default-on gating needs an opt-out.** Ruling R-Q2 makes the gate opt-in. Inside
   python-test.yml, that means one more boolean input, threaded through parsim's `examples` call
   and plant-peeper's canary.

With the separate workflow, `python-test.yml` is byte-unchanged. `check-skip-additive.sh` and
`check-shared-steps.sh` were spiked on a scratch copy of this tree with the draft
`coverage-gates.yml` added. Both print `ok` unchanged: the additive check reads only its three
workflows (`:40`).

**Rejected: a step inside job `test`** (Q1 (c)). A gate failure would fail `test / test`. Then
`success()` is false, no tested record is written (`python-test.yml:645`), and the next push is
not skipped. The step would also stop the gate from reporting when the suite itself failed.

### 4.2 `coverage-gates.yml`: the contract

**Inputs.** Each one matches an existing pattern where one exists.

| Input | Type, default | Contract |
|---|---|---|
| `runs-on` | string, `'["ubuntu-latest"]'` | JSON runner label list. Same spec as `python-test.yml:12-18`. |
| `python-version` | string, `'3.12'` | The interpreter the stdlib script runs on, through `UV_PYTHON` (as `python-test.yml:172`). It must be 3.11 or later, because the script imports `tomllib`. The callers use `--python 3.12` today. |
| `testmon-line-coverage` | string, **required** | A testmon caller passes `${{ needs.<test job>.outputs.testmon-line-coverage }}`; any other caller passes `'false'` (§4.6). `'true'` adds `--no-ratchet`. `'false'` or `''` runs the ratchet (`''` is accepted for robustness). Any other value fails the step before the script runs. Required, so a testmon caller cannot forget it and get a ratchet on a line-only report. |
| `source-roots` | string, `''` | Newline-separated measured package directories, relative to the repository root. Each non-blank line, trimmed, becomes `--source-root=<line>`. Empty passes none. |
| `diff-threshold` | number, `90` | `--diff-threshold`. It is the script's default and every caller's value today (§3.3). |
| `ratchet-slack` | number, `0.5` | `--ratchet-slack`. Same reasoning as `diff-threshold`. |
| `timeout-minutes` | number, `15` | The job timeout, which every caller's gate job uses today. |

No `secrets` and no outputs. Permissions: the caller's `contents: read` is enough.
- kayghd-toolkit's `test.yml` grants only that (`:17-18`), and its gate downloads `reports` today.
- `actions/download-artifact` reads the current workflow run by default: its README, fetched this session, says "If unspecified, the action will download artifacts from the current repo and the current workflow run" (`README.md:82`, v8.0.2).

**Job `gate` steps, in order.** The blueprint below was run through
`uvx --from actionlint-py==1.7.12.25 actionlint` in a scratch copy of this tree. With the
actionlint entry from §4.3, it exits 0.

```yaml
jobs:
  gate:
    runs-on: ${{ fromJSON(inputs.runs-on) }}
    timeout-minutes: ${{ inputs.timeout-minutes }}
    env:
      UV_PYTHON: ${{ inputs.python-version }}
      UV_PYTHON_PREFERENCE: only-managed
    steps:
      - uses: actions/checkout@v7
        with:
          # HEAD^1...HEAD on a pull request's merge commit needs both parents: depth 2.
          fetch-depth: 2

      - name: Locate this workflow's commit          # python-test.yml:213-223, no `if`
        env:
          WF_REPO: ${{ job.workflow_repository }}
          WF_SHA: ${{ job.workflow_sha }}
        run: |
          (python-test.yml's run body, verbatim)

      - name: Check out the shared scripts           # python-test.yml:225-233, no `if`
        uses: actions/checkout@v7
        with:
          repository: ${{ job.workflow_repository }}
          ref: ${{ job.workflow_sha }}
          path: .kayghd-ci
          sparse-checkout: .github/scripts
          persist-credentials: false

      - name: Download the test job's reports
        continue-on-error: true
        uses: actions/download-artifact@v8
        with:
          name: reports
          path: ${{ runner.temp }}/kayghd-reports

      - name: Install uv
        uses: astral-sh/setup-uv@36300bab3f61b84e19f32b6bd26b7897f3c7e951 # v10.4.2
        with:
          enable-cache: false

      - name: Coverage gates
        env:
          EVENT_NAME: ${{ github.event_name }}
          LINE_ONLY: ${{ inputs.testmon-line-coverage }}
          SOURCE_ROOTS: ${{ inputs.source-roots }}
          DIFF_THRESHOLD: ${{ inputs.diff-threshold }}
          RATCHET_SLACK: ${{ inputs.ratchet-slack }}
          REPORTS: ${{ runner.temp }}/kayghd-reports
        run: |
          (validate LINE_ONLY ∈ {true, false, ''} else ::error:: and exit 1;
           args: --coverage-json "$REPORTS/coverage.json" --pyproject pyproject.toml
                 --summary "$GITHUB_STEP_SUMMARY" --diff-threshold --ratchet-slack;
           one --source-root=<root> per trimmed non-blank SOURCE_ROOTS line;
           --no-ratchet when LINE_ONLY == true; --base HEAD^1 when EVENT_NAME == pull_request;
           uv run --no-project python .kayghd-ci/.github/scripts/coverage_gate.py "${args[@]}")
```

**Data flow.**
1. The caller's python-test.yml job uploads `reports`. On a #20-skipped push it re-publishes
   the PR run's copy.
2. `gate` downloads `reports` into `$RUNNER_TEMP/kayghd-reports`, outside the workspace, so a
   tracked `coverage.json` cannot collide with it.
3. The script reads `pyproject.toml` and the source-root directories from the workspace
   checkout. On a pull request it diffs `HEAD^1...HEAD` of the merge commit.
4. The summary goes to `$GITHUB_STEP_SUMMARY`. The exit code is the script's: 0 pass, 1 a gate
   failed, 2 the inputs could not be read.

**Failure modes.**
- **The runner gives no `job.workflow_*`.** "Locate" fails with its existing `::error::`, and
  no script runs. The gate cannot work without the script, so unlike python-test.yml the two
  shared steps run unconditionally.
- **`reports` is missing** (the suite died before uploading). The download step continues, as
  in marginalia (`:157-163`; convention from marginalia `c885de7`). The script then exits 2 with
  "cannot read coverage report …" (`coverage_gate.py:591-594`).
- **A bad `testmon-line-coverage` value.** Exit 1 with `::error::testmon-line-coverage is '<v>'`,
  and `uv` is never invoked. Spiked: see the step-body spike at the end of §4.2.
- **A source root that is not a directory, or a pyproject the gate cannot vouch for.** Exit 2,
  unchanged (`coverage_gate.py:284-322`). That is why `source-roots` stays caller-passed (§4.4).
- **The caller skips `test`.** It is the caller's own `if:` that keeps `gate` from running
  (§4.6), as PenStock does today (`:57`).

**Spike: the step body as written runs.** The `Coverage gates` run body was extracted from the
draft YAML with `yaml.safe_load` and run with `bash --noprofile --norc -eo pipefail`. A stub
`uv` logged its argv, then exec'd `python3` on the rest. The script was the §4.5 spike copy.

```
push, LINE_ONLY=true, SOURCE_ROOTS=$'  \n'   → rc=0
  argv: run --no-project python .kayghd-ci/.github/scripts/coverage_gate.py
        --coverage-json …/kayghd-reports/coverage.json --pyproject pyproject.toml
        --summary … --diff-threshold 90 --ratchet-slack 0.5 --no-ratchet
  summary: **Floor check:** skipped — a line-only (testmon) report; the floor is checked on full runs
push, LINE_ONLY=yes                          → rc=1, no uv call
  ::error::testmon-line-coverage is 'yes': pass python-test.yml's testmon-line-coverage output ('true', 'false' or empty)
pull_request, LINE_ONLY=false, SOURCE_ROOTS=$'src/a\n  src/b  \n\n'
  argv: … --source-root=src/a --source-root=src/b --base HEAD^1
```

### 4.3 Where the script lives, and the lint config

- **The script.** `.github/scripts/coverage_gate.py` holds the kayghd-toolkit copy verbatim,
  plus the §4.5 change. It is reached as `.kayghd-ci/.github/scripts/coverage_gate.py` through
  the shared-scripts checkout at `job.workflow_sha` (ruling R-Q4). The pattern matches
  `python-test.yml:225-233` and every other shared script. The script, then, always comes from
  the same commit as the workflow the caller pinned.
- **`.github/actionlint.yaml`.** Add a fourth entry, the same as the other three:

  ```yaml
    '**/coverage-gates.yml':
      ignore:
        - 'property "workflow_(sha|repository)" is not defined in object type'
  ```

  Spiked. Without the entry, actionlint reports `coverage-gates.yml:66:24: property
  "workflow_repository" is not defined in object type`. With it, actionlint exits 0. shellcheck
  is not installed on this host, so actionlint's shellcheck pass did not run in the spike. That
  is a §7 row.

### 4.4 `--source-root`: caller-passed (ruling R-Q3)

The caller passes its roots through `source-roots`, exactly as it does today (§3.3).

Deriving them from `[tool.coverage.run] source` with `line-coverage-config.py` is rejected:
- That resolver must run under the job venv's interpreter, with cwd at the pyproject dir (brief
  §3, `line-coverage-config.py` docstring). `gate` has no venv by design: it is stdlib-only,
  with no `uv sync`.
- A derivation would also turn the stricter changed-module check on for cloud-drive, which
  passes no root today. Ruling R-Q3 forbids a stricter check without a caller opt-in.

**Accepted trade-off.** The roots duplicate `source` in each caller and can drift. A root that
stops existing fails loud (exit 2, `check_source_root`, `coverage_gate.py:317-322`). A package
added to `source` but not to `source-roots` only weakens the changed-module check for that
package, as it does today.

### 4.5 `coverage_gate.py --no-ratchet` (empirical question 2)

**Contract.** `--no-ratchet` (`store_true`) skips both `read_floor` and `ratchet`. Diff
coverage, the source-root checks and every input error are unchanged. Under `--no-ratchet`
`main` still reads `--pyproject` as TOML (the read `read_floor` does today, without the
`fail_under` lookup), so a missing or malformed `pyproject.toml` stays exit 2 on every run;
only the absence or validity of `fail_under` stops mattering.

Why `read_floor` does not run:
- The floor is not compared on that run, so a missing or malformed `fail_under` is not an
  input error there.
- `read_floor` raises `GateError` → exit 2 when `fail_under` is absent (`:183-184`). A
  line-only record run on a repo without a floor would fail for a check it never makes.
- The floor is still validated on every full run (push, whole-suite PR), so nothing goes
  unchecked for long.

**Summary wording.**
- The floor row reads `| Floor (\`fail_under\`) | not checked |`.
- The floor line reads `**Floor check:** skipped — a line-only (testmon) report; the floor is
  checked on full runs`.

**Exit.** `0 if ((r is None or r.ok) and diff_ok) else 1`.

**Code changes** (in `.github/scripts/coverage_gate.py`, function by function):
- **Module docstring.** The ratchet bullet becomes "(every event, unless `--no-ratchet`, which
  skips the floor and its `fail_under` read for a line-only report)".
- **`_parser`.** Add `--no-ratchet`, `action="store_true"`, with help text "skip the floor
  ratchet and the fail_under read (a line-only testmon report); diff coverage still runs".
- **`main`.**
  - `floor, precision = read_floor(...)` runs only when not `args.no_ratchet`; otherwise
    `floor = None`, after the same `tomllib` read of `--pyproject` (split out of `read_floor`
    as a helper both paths call), so an unreadable or malformed file is still `GateError`.
  - `r = None if args.no_ratchet else ratchet(...)`.
  - The exit expression is as above.
- **`render_summary`.**
  - `floor: float | None` and `r: RatchetResult | None`.
  - When `floor is None` the row cell is `not checked`.
  - When `r is None` the floor line is the skipped text above.
  - The docstring states both.

**Spike** (a throwaway patch of the kayghd-toolkit copy, `/tmp/spec29/spike_gate.py`, made only
for this spec):

```
pyproject without fail_under, line-only report, --no-ratchet      → rc=0
  | Floor (`fail_under`) | not checked |
  **Floor check:** skipped — a line-only (testmon) report; the floor is checked on full runs
same, without --no-ratchet                                        → rc=2 (no fail_under to ratchet)
fail_under = 90, total 66.67%, without --no-ratchet               → rc=1 (below the floor)
fail_under = 90, total 66.67%, --no-ratchet                       → rc=0
```

The existing 153 tests still pass against the patched copy, because their `render_summary`
calls pass positional floats.

**Report semantics on a testmon run** (from §4.5 of the testmon spec, restated as the
contract):
- On a selected PR, `--no-ratchet` and `--base HEAD^1` run diff coverage on a line-only report,
  counting statements only.
- On a record run (`schedule`/`workflow_dispatch`), there is no diff and no ratchet, so the gate
  writes its summary and passes.

### 4.6 Caller contract (what each migration PR does; the PRs themselves are out of scope)

The caller job:

```yaml
  coverage-gates:
    needs: test
    if: ${{ !cancelled() && needs.test.result != 'skipped' }}
    uses: KayGHD/KayGHD/.github/workflows/coverage-gates.yml@<sha of #29's merge commit or later>
    with:
      runs-on: '["self-hosted","remote-gpu"]'
      # a testmon caller; every other caller passes 'false' (rules below)
      testmon-line-coverage: ${{ needs.test.outputs.testmon-line-coverage }}
      source-roots: |
        src/<package>
```

Rules for the caller:

- **The pin.** Pin a SHA. `v2` (`5bf399f`) has no `coverage-gates.yml` until it moves, and ruling
  R-version moves no tag in this change.
- **Which `python-test.yml` pin, and what to pass.**
  - A caller **without** testmon passes `testmon-line-coverage: 'false'` literally. That works on any python-test pin, `@v2` included, and does not rely on how GitHub evaluates an output the pinned python-test.yml does not declare, nor on a required input accepting `''` (neither is documented; both are left untested).
  - A caller **with** testmon passes `${{ needs.test.outputs.testmon-line-coverage }}` and must pin python-test.yml at `b7a642e` (#27's fix) or later first. Before it, a testmon run's line report drops most executed lines (memory `artifacts/ci-test-selection-decisions.md`, #27 resolution), so diff coverage would be gated on a broken report. marginalia pins `73f430c` today (`test.yml:31`), so its migration moves that pin in the same PR. A pin move changes `job.workflow_sha` but not `toJSON(inputs)`, so the testmon cache prefix (`testmon.sh:191-192`) is unchanged.
- **The job's `if`.** Keep `!cancelled() && needs.test.result != 'skipped'`, so the gate still reports when the suite failed (plant-peeper #437 convention) and does not run when `test` never did. marginalia drops its `testmon-line-coverage != 'true'` clause (`:146`), which gives it diff coverage back on testmon PRs.
- **`source-roots`.** Carry the caller's current `--source-root` list, one per line. kayghd-toolkit and cloud-drive pass none.
- **Thresholds.** Leave `diff-threshold` and `ratchet-slack` at their defaults; every caller's policy is 90 and 0.5.
- **What to delete.**
  - `.github/scripts/coverage_gate.py`;
  - `tests/ci/test_coverage_gate.py` and `tests/ci/test_coverage_gate_git.py`;
  - `tests/ci/_script_loader.py`, unless another test imports it;
  - the inline `coverage-gates` job.

  Rewrite the caller-side pin tests that read `jobs["coverage-gates"]` (brief §3 lists them per repo) to assert the new `uses:`/`with:` shape. marginalia also updates its `testmon-always-run` entry if it renames or deletes `tests/test_ci/test_coverage_workflows.py`.
- **Check name (empirical question 3).** It becomes `coverage-gates / gate`, from caller job id `coverage-gates` and called job id `gate` (§3.6). Each repo's orchestration profile `required_checks`, and any branch-protection rule that names `coverage-gates`, changes to `coverage-gates / gate` in the same migration PR.
- **Runner labels.** `runs-on` is the caller's: `remote-gpu-light` for plant-peeper and planetarium, as today.

### 4.7 Checkout depth (empirical question 1)

**Decision.** `actions/checkout@v7` with `fetch-depth: 2`.
- A depth-1 checkout is not enough.
- Depth 2 gives the merge commit and both of its parents, which `require_merge_head` and
  `git diff HEAD^1...HEAD` need.
- `fetch-depth: 0` is not needed.

The actions/checkout README (v7.0.1, fetched this session) documents `fetch-depth` as "Number
of commits to fetch. 0 indicates all history", default 1. It also shows a `fetch-depth: 2`
example for `HEAD^`.

**Spike, on a real merge commit: PenStock `refs/pull/802/merge` = `99b68e9d`**, in
`/tmp/spec29/spike1`. The steps reproduce what actions/checkout runs:
- `git init`, then `fetch --no-tags --prune --no-recurse-submodules --depth=1 origin +<sha>:refs/remotes/pull/802/merge`, then `checkout --force`.
- Then the same fetch at depth 2.

```
depth 1:  git rev-parse -q --verify HEAD^2      → rc=1
          git diff --stat HEAD^1...HEAD         → fatal: ambiguous argument 'HEAD^1...HEAD': unknown revision
depth 2:  git rev-parse -q --verify HEAD^2      → e88aa22c… rc=0
          git merge-base HEAD^1 HEAD            → d4a9ab19… (= HEAD^1)
          git diff --stat HEAD^1...HEAD         → 2 files changed, 27 insertions(+), 16 deletions(-)
          .git/shallow                          → d4a9ab19…, e88aa22c… (both parents)
```

`coverage_gate.require_merge_head` and `git_changed_lines("HEAD^1")` from the kayghd-toolkit
copy were then run against the depth-2 checkout and against a full-history fetch of the same SHA
(1622 commits). The changed-line maps were identical (md5 `999397b1…` for both).

On `push` and `schedule` the gate runs no diff, so the depth does not matter there.

### 4.8 Carrying the pytest suites into this repo (ruling R-Q5)

- **The files.**
  - `tests/coverage_gate/test_coverage_gate.py`, `tests/coverage_gate/test_coverage_gate_git.py` and `tests/coverage_gate/_script_loader.py`, verbatim from kayghd-toolkit `d6388435`.
  - Their `parents[2]` resolves to the repo root from `tests/coverage_gate/`, so no path edit is needed (spiked, §3.2).
  - `tests/run.sh` globs only `tests/test_*.sh` and `tests/check-*.sh` at the top level (`:7`), so it never runs these `.py` files directly.
- **New `tests/test_coverage_gate_py.sh`.** It runs the suites from the repo root:

  ```bash
  PYTHONDONTWRITEBYTECODE=1 uvx --python 3.12 --from pytest==9.2.0 --with coverage==7.18.0 \
    pytest -q -p no:cacheprovider tests/coverage_gate
  ```

  - The pins follow `check-skip-additive.sh:53` (`uvx --from pyyaml==6.0.2`).
  - The versions are those `uvx` resolved in this session (`pytest --version` → 9.2.0; coverage 7.18.0).
  - `PYTHONDONTWRITEBYTECODE` and `-p no:cacheprovider` keep the tree clean (spiked, §3.2).
  - The script carries the repo's usual header comment and `exit` status passthrough, and `tests/run.sh` picks it up.
- **No `pyproject.toml`.**
- **Accepted trade-off: the suites run locally only.** kayghd-toolkit's CI runs them today; this repo has no CI of its own (ruling R-noci), so after the migrations they run only through `bash tests/run.sh`, which the orchestration local gates and every change to the script run.

### 4.9 Tests and checks in this repo

- **`tests/lib.sh` `extract_run`.** It takes an optional fourth argument `JOB`, default `test`,
  and reads `jobs[JOB].steps`. The existing callers are unchanged.
- **`tests/check-shared-steps.sh`.** It takes `.github/workflows/coverage-gates.yml` as a fourth
  argument and adds three checks:
  - job `gate` exists and carries "Locate this workflow's commit" and "Check out the shared
    scripts", each equal key for key except `if` to python-test.yml job `test`'s, the same
    predicate as rust-pyo3 (`:87-96`);
  - neither step has an `if`;
  - the steps are ordered: the workspace checkout first, then "Locate this workflow's commit",
    "Check out the shared scripts", "Download the test job's reports", and "Coverage gates"
    last.

  The header comment states the new rule.
- **New `tests/test_coverage_gates_workflow.sh`.** It extracts the `Coverage gates` body with
  `extract_run "$WORKFLOW" "Coverage gates" "$STEP" gate` and runs it in `setup_sandbox`. A stub
  `uv` lives in `$SANDBOX/bin`, not in `tests/fakebin`, which other tests share. The stub logs
  its argv and exits `${FAKE_UV_RC:-0}`. The cases are in §5.2.
- **`tests/check-skip-additive.sh`.** No change. It reads only the three workflows, and they do
  not change (§4.1).

### 4.10 README

- **New section `## Coverage gates: coverage-gates.yml`**, after `## Python tests:
  python-test.yml`. It holds:
  - the §4.2 input table;
  - the §4.6 caller job and rules;
  - the check name `coverage-gates / gate`;
  - the exit codes;
  - the `--no-ratchet` behaviour on testmon runs.
- **Testmon caller-contract bullet (`README.md:160`).** Replace it with: "Pass
  `testmon-line-coverage` to `coverage-gates.yml`: when it is `'true'` (record and selected
  runs), the gate skips its ratchet and keeps diff coverage."

### 4.11 Effect on callers that do not opt in (empirical question 4)

None. `python-test.yml`, `python-lint.yml` and `rust-pyo3.yml` are byte-unchanged:
- `toJSON(inputs)` is the same for every python-test caller;
- the testmon cache prefix (`testmon.sh:191-192`) is the same;
- the skip-if-tested preimage (`skip-if-tested.sh:112-116`) is the same.

A caller sees `coverage-gates.yml` only by calling it. The rejected in-workflow shape would have
changed the prefix hash (§4.1 item 1).

## 5. Validation

### 5.1 `tests/test_coverage_gate_py.sh` (the carried suites plus the new cases)

The carried suites pass unchanged: 153 tests at the start (§3.2), more after the new cases
below.

New cases in `tests/coverage_gate/test_coverage_gate.py`:

- **`test_no_ratchet_skips_a_missing_fail_under`.** A pyproject with only `[tool.coverage.run]`, a line-only report, `main([... , "--no-ratchet"])`.
  - Expect 0.
  - The summary contains `| Floor (\`fail_under\`) | not checked |` and `**Floor check:** skipped — a line-only (testmon) report`.
- **`test_without_no_ratchet_a_missing_fail_under_is_still_an_input_error`.** The same inputs without the flag.
  - Expect 2 and the text `has no [tool.coverage.report] fail_under to ratchet` (`coverage_gate.py:184`).
- **`test_no_ratchet_passes_a_total_far_above_the_floor`.** `fail_under = 50`, total 95.5.
  - With the flag, expect 0.
  - Without it, expect 1 and "more than 0.5 points above".
- **`test_no_ratchet_passes_a_total_below_the_floor`.** `fail_under = 90`, total 66.67.
  - With the flag, expect 0.
  - Without it, expect 1 and "below the floor".
- **`test_no_ratchet_keeps_diff_coverage`.** `--no-ratchet --diff-file` with 1 of 4 changed statements covered.
  - Expect 1.
  - The summary has `25.00% (1/4 lines, 0/0 branches; needs 90%) FAIL`.
- **`test_render_summary_without_floor_or_ratchet`.** `render_summary(t, None, None, None, diff_threshold=90.0)` contains `not checked` and `skipped`, and no `pass —` or `FAIL —` floor text.
- **`test_no_ratchet_still_runs_the_source_root_checks`.** `--no-ratchet --source-root src/pkg` with `report.omit` set.
  - Expect 2 and `--source-root cannot vouch`.
- **`test_no_ratchet_still_refuses_an_unreadable_pyproject`.** `--no-ratchet --pyproject <missing path>`.
  - Expect 2 and `cannot read`.

New case in `tests/coverage_gate/test_coverage_gate_git.py`, with one change to a carried helper: `_real_report` gains a keyword `branch: bool = True` that drops `--branch` from its `coverage run` argv (`test_coverage_gate_git.py:337`) when false. Existing callers keep the default, so the carried tests are unchanged in behaviour.

- **`test_end_to_end_no_ratchet_on_a_line_only_report`.** A real coverage.py report written with `_real_report(..., branch=False)` on a merge HEAD, with `--base HEAD^1 --no-ratchet` and no `fail_under`.
  - Expect 0 with all changed statements covered.
  - The summary's diff cell reads `0/0 branches`.

Assertion: `bash tests/test_coverage_gate_py.sh` exits 0 and prints `N passed` with N ≥ 162.

### 5.2 `tests/test_coverage_gates_workflow.sh` (the inline step)

Each case runs the extracted body with `bash --noprofile --norc -eo pipefail`, under the env
named, with `REPORTS=$SANDBOX/reports`.

| # | Env | Expected |
|---|---|---|
| 1 | `EVENT_NAME=pull_request LINE_ONLY=false SOURCE_ROOTS=$'src/a\n  src/b  \n\n' DIFF_THRESHOLD=90 RATCHET_SLACK=0.5` | rc 0. The `uv` argv is exactly `run --no-project python .kayghd-ci/.github/scripts/coverage_gate.py --coverage-json $REPORTS/coverage.json --pyproject pyproject.toml --summary $GITHUB_STEP_SUMMARY --diff-threshold 90 --ratchet-slack 0.5 --source-root=src/a --source-root=src/b --base HEAD^1` |
| 2 | `EVENT_NAME=push LINE_ONLY=true SOURCE_ROOTS=` | argv ends `--ratchet-slack 0.5 --no-ratchet`, with no `--base` and no `--source-root` |
| 3 | `EVENT_NAME=pull_request LINE_ONLY=` (empty) | argv has `--base HEAD^1` and no `--no-ratchet` |
| 4 | `LINE_ONLY=yes` | rc 1. Output contains `::error::testmon-line-coverage is 'yes'`; the `uv` log is empty |
| 5 | `EVENT_NAME=schedule LINE_ONLY=true` | argv has `--no-ratchet` and no `--base` |
| 5a | `EVENT_NAME=pull_request LINE_ONLY=true SOURCE_ROOTS=src/a` (a selected PR) | argv ends `--source-root=src/a --no-ratchet --base HEAD^1` |
| 6 | `FAKE_UV_RC=1`, then `FAKE_UV_RC=2` | rc 1, then rc 2: the script's status passes through |
| 7 | **End to end.** The `uv` stub drops `run --no-project python` and execs `python3` on the real `.kayghd-ci/.github/scripts/coverage_gate.py` (a symlink to this repo's `.github/scripts`, as `test_gpu_lock_inputs.sh:39` does). A line-only `coverage.json`, a pyproject without `fail_under`, `EVENT_NAME=push LINE_ONLY=true`. | rc 0. `$GITHUB_STEP_SUMMARY` contains `**Floor check:** skipped` |

Assertion: `bash tests/test_coverage_gates_workflow.sh` prints `test_coverage_gates_workflow.sh:
ok`. Case 7 needs `python3` ≥ 3.11, guarded the way `test_testmon.sh:8-9` guards.

### 5.3 Static checks

- `uvx --from actionlint-py==1.7.12.25 actionlint` exits 0, with the §4.3 entry (spiked).
- `bash tests/check-shared-steps.sh` prints `ok`. Negative probes on a scratch copy, each
  expected to make it fail with the named message:
  - a key is dropped from `gate`'s "Check out the shared scripts" (`differs from python-test.yml`);
  - an `if` is added to `gate`'s "Locate this workflow's commit" (`must have no if`);
  - "Coverage gates" is moved before "Download the test job's reports" (`must be ordered`).
- `bash tests/check-skip-additive.sh` prints `ok`, unchanged (spiked on the draft tree, §4.1).
- `git diff b7a642e -- .github/workflows/python-test.yml .github/workflows/python-lint.yml
  .github/workflows/rust-pyo3.yml` is empty. That is the empirical-question-4 guarantee.
- `bash tests/run.sh` prints `tests/run.sh: all N file(s) passed`, where N is today's count plus 2.

### 5.4 Dogfood (before merge; `kayghd:verify-change`)

Three runs in two caller repos, all on scratch branches, every PR draft and closed unmerged. This
covers the tracker's verification line: a real testmon-selected PR run and a full run from
marginalia, and one non-testmon caller.

**Why marginalia needs a stacked pair.** Any PR into `main` that edits the gate wiring is a
whole-suite run. marginalia's `testmon-data-paths` lists `.github/*` (`test.yml:61`), `*`
matches `/` (`README.md:172`), and `force_full_reason` checks the PR's
`git diff --name-only HEAD^1 HEAD` on the merge commit (`testmon.sh:87-117`). So the `.github`
change has to sit in the base branch, not in the PR's diff:

- **S1** (`scratch/29-gate`, from marginalia `main`) carries the only `.github` changes:
  - the §4.6 job, pinned to `coverage-gates.yml@<feat/29 head sha>`;
  - the `python-test.yml` pin moved to `b7a642e` (§4.6);
  - `S1` added to `on.pull_request.branches`. Today that filter is `[main]` (`test.yml:10-11`), and a PR into S1 would trigger nothing without it.
- **S2** (`scratch/29-gate-src`, from S1) changes one statement in a module under
  `src/marginalia/`. The module must sit outside every `testmon-data-paths` glob (`test.yml:45-63`)
  and every built-in force-full pattern (`README.md:172`). A PR S2 → S1 then has a merge commit whose first parent is S1, so its diff holds
  only that `.py` file and the plan step picks `select` (`testmon.sh` `plan`, `pull_request`).
- **The record a selected run needs.** A `workflow_dispatch` run on S1
  (`gh workflow run test -R KayGHD/marginalia --ref scratch/29-gate`) is a record run
  (`testmon.sh:197-199`). On success it saves `.testmondata` under the prefix hashed from
  `toJSON(inputs)` (`python-test.yml:627-632`, `testmon.sh:191-192`). The PR into S1 can
  restore it, because GitHub lets a pull-request run "restore caches created in the base branch"
  (docs, dependency caching, "Restrictions for accessing a cache", fetched 2026-12-18). The PR's
  inputs are S1's, so the prefix matches. The record must be at most 8 days old
  (`MAX_AGE_DAYS`, decide), so open S2's PR within 8 days of the record run.
- **The non-testmon caller is kayghd-toolkit.** It exercises the paths marginalia cannot:
  - no `--source-root`, because its `run.omit` holds globs (`test.yml:61-64`);
  - a `python-test.yml@v2` pin with no testmon outputs (`test.yml:22`), so it passes `testmon-line-coverage: 'false'` literally (§4.6);
  - a plain PR into `main` (`test.yml:8-11`).

  Its scratch PR (K) replaces the inline `coverage-gates` job (`test.yml:28-73`) with the §4.6
  job, `source-roots` left empty.

| # | Run | Expected, read with `gh api repos/KayGHD/<repo>/commits/<sha>/check-runs` and the job summary |
|---|---|---|
| D1 | marginalia `workflow_dispatch` on S1 (record run) | `test / test` succeeds and saves the testmon cache. `coverage-gates / gate` concludes `success`. Its summary's floor row reads `not checked`, with `**Floor check:** skipped — a line-only (testmon) report…`, and the Diff coverage cell reads `not a pull request`. The gate's argv has `--no-ratchet` and no `--base` |
| D2 | marginalia PR S2 → S1, the `pull_request` run (**testmon-selected**) | The `test / test` summary reads `testmon: selected run, record from <day>`, so `testmon-line-coverage` is `true`. `coverage-gates / gate` exists, with `--no-ratchet --base HEAD^1` in its argv and no exit 2. Its summary has `**Floor check:** skipped` and a Diff coverage cell that is a percentage with `0/0 branches`, or `no measured lines changed` if the edit missed a statement. It concludes `success` or `failure` on diff coverage alone |
| D3 | marginalia PR S1 → `main`, the `pull_request` run (whole suite: the diff carries `.github/`) | `coverage-gates / gate` has a numeric floor row, a `**Floor check:** pass` or `FAIL — …` line, a Diff coverage cell, and `--base HEAD^1` with no `HEAD has no second parent` exit. No `coverage-gates` check of the old shape appears |
| D4 | kayghd-toolkit PR K → `main`, the `pull_request` run | `coverage-gates / gate` has a numeric floor row, a `**Floor check:** pass` or `FAIL — …` line, a Diff coverage cell, and `--base HEAD^1` with no exit 2. Its argv has no `--source-root` and no `--no-ratchet` |
| D5 | Every gate job's log (D1-D4) | "Check out the shared scripts" checked out `KayGHD/KayGHD@<feat/29 head sha>`, and the Locate line reads `shared scripts: KayGHD/KayGHD@<sha>` |

If D2's plan step reports a whole-suite reason anyway (for example, `no recorded data for these
inputs` when the D1 save failed), D2 is re-run after a green D1. It is not replaced by a
substitute: the selected run is the verification line's requirement.

The skipped-push path is not dogfooded: no merge to main happens on a scratch PR. It rests on
PenStock's observed `coverage-gates=success` on two #20-skipped pushes (brief §1), with the
same artifact, a different consumer, and the same reasoning (§3.4).

## 6. Out of scope

- **The caller migrations**, one PR per repo. The tracker files them for all nine: marginalia, parsim, PenStock, plant-peeper, kayghd-toolkit, cloud-drive, flash-maxsim, planetarium and memory-arc-mcp (ruling R-Q8). §4.6 is their contract.
- **Orchestration-profile `required_checks` edits.** Each migration makes its own.
- **Moving `v2`, or a `v3` tag** (ruling R-version). Callers pin a SHA.
- **Branch coverage on testmon runs.** pytest-testmon refuses it (testmon spec §4.5).
- **Deriving `--source-root`** from `[tool.coverage.run] source` (§4.4).
- **Editing the old specs' "caller copy" wording.** `2026-12-16-testmon-selection.md` §4.5 and §6 keep their text as records. This spec supersedes the location of the flag.

## 7. Design questions

| # | Question | Resolution |
|---|---|---|
| 1 | Job in python-test.yml, separate workflow, or step in `test`? | Separate `coverage-gates.yml` (§4.1). Trade-off: about ten caller lines and a fourth workflow to lint and check. |
| 2 | Is the gate on by default? | Opt-in by construction: a caller must add the job (ruling R-Q2). |
| 3 | Where does `--source-root` come from? | Caller-passed `source-roots` (§4.4). |
| 4 | Where is the script, and how is it reached? | `.github/scripts/coverage_gate.py` through the shared-scripts checkout at `job.workflow_sha` (§4.3, ruling R-Q4). |
| 5 | How are the pytest suites carried? | `tests/coverage_gate/` plus a `uvx` wrapper (§4.8, ruling R-Q5). Spiked: 153 passed. |
| 6 | With `--no-ratchet`, does `read_floor` run, and how does the summary read? | No `read_floor`; `not checked` plus `**Floor check:** skipped — …` (§4.5). Spiked. |
| 7 | Checkout depth? | `fetch-depth: 2` (§4.7). Spiked on a real merge commit. |
| 8 | Check name? | `coverage-gates / gate` (§3.6, §4.6). Observed on PenStock; GitHub's docs are silent. |
| 9 | Does `toJSON(inputs)` change for callers that do not opt in? | No (§4.11). |
| 10 | What is the check's name when the caller job is skipped by its own `if` (the called workflow never expands)? | Not observed: no skipped reusable-workflow call was found in recent runs of seven caller repos. Accepted risk: it arises only when `test` was skipped (preflight failed), when the run is already red, so a misnamed skipped check cannot turn a red run green. |
| 11 | Does actionlint's shellcheck pass accept the new run bodies? | Not run on this host (`shellcheck` not on `PATH`). Accepted: the implementer runs actionlint where shellcheck exists, or keeps the body to the constructs python-test.yml already uses. The spiked body uses only those. |
| 12 | How does GitHub evaluate an undeclared `needs.<job>.outputs.<name>`, and does a `required: true` string input accept `''`? | Avoided rather than relied on: non-testmon callers pass the literal `'false'`, testmon callers pin a python-test.yml that declares the output (§4.6). The workflow still accepts `''`. |

## 8. Build sequence

| Phase | Work | Size |
|---|---|---|
| 1 | Carry `coverage_gate.py` and the three test files verbatim, add `tests/test_coverage_gate_py.sh`, and run it: 153 passed | 0.25 day |
| 2 | TDD `--no-ratchet`: the §5.1 cases first, then the §4.5 changes | 0.5 day |
| 3 | `coverage-gates.yml` (§4.2) and the actionlint entry (§4.3); actionlint green | 0.25 day |
| 4 | `extract_run` JOB argument, `tests/test_coverage_gates_workflow.sh` (§5.2), and the `check-shared-steps.sh` extension with its negative probes (§5.3) | 0.5 day |
| 5 | README (§4.10); `bash tests/run.sh` green | 0.25 day |
| 6 | Dogfood D1-D5: marginalia S1 record run, stacked PR S2 → S1 (selected) and S1 → `main` (full), and a kayghd-toolkit PR; close every scratch PR | 0.5 day |

## Review triage

Author's reviewer pass (`kayghd:reviewer`, spec-vs-codebase; `~/.local/state/kayghd-orchestration/KayGHD/29/spec/review/summary.md`):

- B1 (dogfood D1 could never be a selected run): applied — §5.4 rewritten; the PR run is whole-suite (ratchet path), D2 is a `workflow_dispatch` record run (`--no-ratchet` path), and line-only diff coverage rests on §5.1/§5.2.
- I2 ("any pin works" wrong for testmon callers): applied — §4.6 pin rule; testmon callers pin python-test.yml at `b7a642e` or later.
- I3 (`check-skip-additive.sh:382-383` drift): applied — §3.5 and §4.1 re-cited to `check_jobs` `:458-462` and `EXPECT` `:391-395`.
- A4 (`--no-ratchet` would skip the pyproject read): applied — §4.5 keeps the TOML read (exit 2 stays); §5.1 case `test_no_ratchet_still_refuses_an_unreadable_pyproject`.
- A5 (`_real_report` hardcodes `--branch`): applied — §5.1 names the `branch` keyword on the carried helper.
- A6 (wrong cross-reference): applied — §4.2.
- A7 (undeclared output / required `''` unsourced): applied — §4.2 table, §4.6 and §7 row 12; callers pass a literal `'false'` unless they are testmon callers on a pin that declares the output.
- A8 (suites lose CI): applied — §4.8 accepted trade-off.

Author's round-2 pass (verify-by-id; same review dir, `summary.md`): B1, I2, I3, A4-A8 verified fixed.

- N1 (no workflow-level case for `--no-ratchet --base HEAD^1`): applied — §5.2 case 5a; §5.4 points at it.
- N2 (§4.6 example passes the output to every caller): applied — the example is marked as a testmon caller's; the rules give `'false'` for the rest.

Orchestrator findings, sent back:

- O1 (no real testmon-selected PR run): applied. §5.4 uses a stacked pair. S1 carries the `.github` changes and adds itself to `pull_request.branches` (marginalia `test.yml:10-11`). S2 → S1 changes source only, so `force_full_reason`'s `HEAD^1 HEAD` diff holds no `.github` path (`testmon.sh:87-117`). A `workflow_dispatch` record run on S1 saves the cache, and GitHub's docs say a pull-request run can restore caches from its base branch. The new D2 is the selected run.
- O2 (no non-testmon caller): applied. §5.4 adds D4, a kayghd-toolkit PR: no `--source-root`, a `@v2` python-test pin, and `testmon-line-coverage: 'false'`. §8 phase 6 and the Effort line are updated.

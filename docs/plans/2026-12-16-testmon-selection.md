---
Spec: docs/specs/2026-12-16-testmon-selection.md
Status: Draft for review
Effort: 2.5 days (Tasks 1-5; Task 6 excluded)
Dependencies: none in code. #20 merges first; this branch re-merges over it afterwards (spec §4.9, see the note at the end; not a task). Task 5 needs this branch pushed to KayGHD/KayGHD.
Last revised: 2026-12-16
Skeleton:
  - "Task 1: testmon.sh plan subcommand + fakebin/date + tests P1-P12 in tests/test_testmon.sh"
  - "Task 2: testmon.sh decide subcommand + tests D1-D9b"
  - "Task 3: rebaseline tests/check-python-test-additive.sh to 5bf399f with the exact #21 allow-list (red until Task 4)"
  - "Task 4: python-test.yml inputs/outputs/steps + S1-S2 + extract_run promoted to tests/lib.sh + README section"
  - "Task 5 (orchestrator): marginalia scratch-branch verification V1-V4"
  - "Task 6 (orchestrator): orchestrate-issue steps 10-12 (simplify, code review, verify-change, no-CI merge)"
---

# Opt-in pytest-testmon selection Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `python-test.yml` gains opt-in inputs `testmon` and `testmon-data-paths`: schedule/dispatch runs record a testmon database to the Actions cache, PR runs select affected tests from a record at most 8 days old, every other run is unchanged.

**Architecture:** All decision logic lives in one script, `.github/scripts/testmon.sh <plan|decide>`, run from the shared-scripts checkout; the workflow adds four thin steps (plan, cache restore, decide, cache save) and two words to the pytest command line. The additive check is rebaselined to an exact allow-list of those differences.

**Tech Stack:** bash 5, git, jq, GNU date, `actions/cache/{restore,save}@v6`, PyYAML 6.0.2 via `uvx` (tests), actionlint-py 1.7.12.25.

**Spec:** `docs/specs/2026-12-16-testmon-selection.md` (binding answers: A1, B3, C2 in `~/.local/state/kayghd-orchestration/KayGHD/21/questions.md`).

## Global Constraints

- `MAX_AGE_DAYS=8`, `FORMAT=v1`, `SELECTION_FULL=full`, `SELECTION_PARTIAL=partial` defined once, at the top of `testmon.sh` (§4.3).
- `FORCE_FULL_BUILTIN`: `pyproject.toml`, `*/pyproject.toml`, `pytest.ini`, `tox.ini`, `setup.cfg`, `.coveragerc`, `uv.lock`, `conftest.py`, `*/conftest.py` (§4.3).
- Cache key prefix `kayghd-testmon-<FORMAT>-<RUNNER_OS>-<RUNNER_ARCH>-<first 16 hex of sha256(jq -S -c INPUTS_JSON)>-`; key = prefix + `<YYYYMMDD>-<GITHUB_RUN_ID>-<GITHUB_RUN_ATTEMPT>` (§4.3 steps 3-4).
- Error strings verbatim: `::error::testmon-data-paths is set but testmon is not true`; `::error::pytest-testmon is not installed in the job venv: add pytest-testmon to [project.optional-dependencies] dev and re-lock`.
- Every summary line and every `reason` string verbatim from the §4.3 decide table and plan steps 5-6.
- Each subcommand writes its outputs in ONE append to `$GITHUB_OUTPUT` as its last action; every value is one line.
- testmon flags go on the pytest command line, never `PYTEST_ADDOPTS`; `TESTMON_DATAFILE` is not set (§4.2).
- `import-check.sh` is reused (`bash "$(dirname "$0")/import-check.sh" .venv/bin/python testmon`), not copied (house style).
- Comments and docstrings: contract only; no PR/issue numbers, spec-§ labels, dates or measurements (`~/.claude/reference/docstring-hygiene.md`).
- Lint gate: `uvx --from actionlint-py==1.7.12.25 actionlint`, exit 0, no new entry in `.github/actionlint.yaml`.
- Implementers run only the focused test files of their task; the orchestrator runs `bash tests/run.sh` after Tasks 1-2 and after Tasks 3-4 (Task 3 commits a check that is red until Task 4 lands, by design).

## Review Focus

1. **Changed path with non-ASCII characters** (e.g. `tests/fixtures/ä.json`): git's default `core.quotePath` prints it quoted (`"tests/fixtures/\303\244.json"`), which no glob matches, so a data-path PR would wrongly select. Expect `mode=full`. Test P12, Task 1.
2. **Blank or whitespace-only lines in `testmon-data-paths`** (a YAML block scalar ends in a newline): they must be skipped, neither matching everything nor crashing. Expect `mode=select` for a `src/m.py` change. Test P8b, Task 1.
3. **`INPUTS_JSON` pretty-printed over several lines** (what `toJSON(inputs)` emits): same prefix as its compact form. Test P10b, Task 1.
4. **A multi-line git error message in `reason`**: `$GITHUB_OUTPUT` must still hold exactly four `key=value` lines, or the runner rejects the file and the job fails instead of falling back to full. Assertion in P9, Task 1.
5. **Caller `pytest-args` with a quoted `-m` expression** next to the new `tm_args`: the quoted words survive as one argument and no empty argument appears. S1/S2 use `-m "not slow" -rA`, Task 4.

---

### Task 1: `testmon.sh plan` (implements §4.3 plan, §5.1 P1-P11)

Model: opus (git fixture repos, fail-safe fetch path, glob semantics). Effort: 0.6 d.

**Files:**
- Create: `tests/fakebin/date`, `tests/test_testmon.sh`, `.github/scripts/testmon.sh`

**Interfaces:**
- Produces: `testmon.sh plan` — env in: `TESTMON`, `DATA_PATHS`, `INPUTS_JSON`, `GITHUB_EVENT_NAME`, `GITHUB_SHA`, `GITHUB_RUN_ID`, `GITHUB_RUN_ATTEMPT`, `RUNNER_OS`, `RUNNER_ARCH`, `GITHUB_OUTPUT`; out: `mode` (`record|select|full`), `reason`, `prefix`, `key`. Any other first argument: `::error::usage: testmon.sh <plan|decide>`, exit 1.
- Produces (test helpers in `tests/test_testmon.sh`, reused by Tasks 2 and 4): `SCRIPT=$REPO_DIR/.github/scripts/testmon.sh`; `mk_venv_stub` (stub `.venv/bin/python` per §5.1: prints `testmon: <path>/testmon/__init__.py`, exit 0; with `FAKE_NO_TESTMON=1` prints a `ModuleNotFoundError` line, exit 1); `mk_pr_repo CMD...` (git repo in cwd with `GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1`, fixed author env, `.venv/` in `.git/info/exclude`; base commit with `src/m.py`; branch `pr` where `CMD...` runs then commits; `git merge --no-ff pr` so HEAD has two parents); `run_plan VAR=VAL...` (defaults `TESTMON=true DATA_PATHS= INPUTS_JSON={} RUNNER_OS=Linux RUNNER_ARCH=X64 GITHUB_RUN_ID=42 GITHUB_RUN_ATTEMPT=1 GITHUB_EVENT_NAME=pull_request`, `GITHUB_SHA` = HEAD when it resolves, overridden by `"$@"`); `out KEY` (value of KEY in `$GITHUB_OUTPUT`).
- `tests/fakebin/date`: exactly `-u +%Y%m%d` prints `$FAKE_TODAY` when set; everything else `exec /usr/bin/date "$@"` (pattern: `tests/fakebin/uname:1-7`).

- [ ] **Step 1: Write the failing tests** — cases P1-P11 exactly as the §5.1 table, plus:
  - P1 also: `$GITHUB_OUTPUT` is empty (one append, last action).
  - P8b: `DATA_PATHS=$'\n   \n'`, merge changes `src/m.py` → `mode=select`.
  - P9 also: `wc -l < $GITHUB_OUTPUT` is `4` and every line matches `^(mode|reason|prefix|key)=`.
  - P10b: the P10 first object pretty-printed (`$'{\n  "b": "x",\n  "a": 1\n}'`) → same `prefix` as compact `{"a":1,"b":"x"}`.
  - P10 and P10b also: every compared `prefix` matches `^kayghd-testmon-v1-Linux-X64-[0-9a-f]{16}-$` (so two empty outputs never compare equal).
  - P12: merge adds `tests/fixtures/ä.json`, `DATA_PATHS=tests/fixtures/*` → `mode=full`, `reason=tests/fixtures/ä.json matches testmon data path tests/fixtures/*`.
  End the file with `finish`.

- [ ] **Step 2: Run to verify it fails**

Run: `bash tests/test_testmon.sh`
Expected: exit 1, `FAIL:` lines for every case (the script does not exist), ending `test_testmon.sh: N failure(s)`.

- [ ] **Step 3: Implement `plan` in `.github/scripts/testmon.sh`** — `set -euo pipefail`, constants block, steps 1-6 of §4.3 in order (refusals before the import check, import check before any output). Changed files via `git -c core.quotePath=false diff --name-only --no-renames -z HEAD^1 HEAD` read NUL-delimited; when `HEAD^1` does not resolve, `git fetch --no-tags --depth=2 origin "$GITHUB_SHA"` first. Glob match is `[[ $path == $glob ]]` with the RHS unquoted. A git failure's message is collapsed to one line (newlines → spaces) before it enters `reason`. First match wins: data paths before built-ins, changed files in git order.

- [ ] **Step 4: Run to verify it passes**

Run: `bash tests/test_testmon.sh`
Expected: `test_testmon.sh: ok`, exit 0.

- [ ] **Step 5: Commit**

```bash
git add tests/fakebin/date tests/test_testmon.sh .github/scripts/testmon.sh
git commit -m "feat(testmon): plan subcommand decides record/select/full (#21)"
```

### Task 2: `testmon.sh decide` (implements §4.3 decide table, §5.1 D1-D9)

Model: sonnet. Effort: 0.4 d. Depends on Task 1 (same script and test file).

**Files:**
- Modify: `.github/scripts/testmon.sh`, `tests/test_testmon.sh`, `tests/lib.sh:16-32` (`setup_sandbox` also exports `GITHUB_STEP_SUMMARY="$SANDBOX/step-summary"` and truncates it, beside `GITHUB_OUTPUT`)

**Interfaces:**
- Consumes: `SCRIPT`, `out KEY`, `tests/fakebin/date` from Task 1.
- Produces: `testmon.sh decide` — env in: `MODE`, `REASON`, `PREFIX`, `MATCHED`, `COVERAGE`, `GITHUB_OUTPUT`, `GITHUB_STEP_SUMMARY`; out: `selected` (`true|false`), `selection` (`$SELECTION_FULL|$SELECTION_PARTIAL`), `pytest-args`; one summary line. Exit 0 on every row of the table. Task 4 wires these names.
- Test helper: `run_decide VAR=VAL...` (cwd `$SANDBOX/ws`, `FAKE_TODAY=20261216`, `PREFIX=kayghd-testmon-v1-Linux-X64-0123456789abcdef-`, `COVERAGE=true`, overridden by `"$@"`).

- [ ] **Step 1: Write the failing tests** — D1-D9 exactly as the §5.1 table (D4/D5/D6 create `.testmondata` in cwd; D8 does not), plus D9b: `MODE=bogus` → same as D9 (`no plan`). Each case asserts `selected`, `selection`, `pytest-args` and the summary line verbatim from the §4.3 table, e.g. D4 summary `testmon: selected run, record from 20261208 (8 days old); coverage floor not enforced`, D5 `testmon: whole suite — record from 20261207 is 9 days old (limit 8)`.

- [ ] **Step 2: Run to verify it fails**

Run: `bash tests/test_testmon.sh`
Expected: exit 1; `FAIL:` lines only for D1-D9b (P cases still pass).

- [ ] **Step 3: Implement `decide`** — key parse: `MATCHED` must be `"$PREFIX"` followed by 8 digits and `-`; date via `date -u -d <YYYYMMDD> +%s` (a parse failure is the unreadable-key row); age = (epoch(today) − epoch(date)) / 86400 with today from `date -u +%Y%m%d`; `--cov-fail-under=0` appended only when `COVERAGE=true`.

- [ ] **Step 4: Run to verify it passes**

Run: `bash tests/test_testmon.sh && bash tests/test_gpu_lock_inputs.sh`
Expected: both print `: ok` (the second proves the `setup_sandbox` change broke nothing).

- [ ] **Step 5: Commit**

```bash
git add .github/scripts/testmon.sh tests/test_testmon.sh tests/lib.sh
git commit -m "feat(testmon): decide subcommand applies the 8-day record rule (#21)"
```

### Task 3: Rebaseline the additive check (implements §4.7, §5.2)

Model: opus (exact allow-list; a loose comparison silently weakens the guard on the published `@v2` surface). Effort: 0.3 d. Independent of Tasks 1-2. Red until Task 4 lands; the orchestrator gates Tasks 3-4 together.

**Files:**
- Modify: `tests/check-python-test-additive.sh` (header `:1-14`, `BASELINE` `:18`, Python body `:90-167`)

**Interfaces:**
- Produces: `BASELINE=5bf399f`. Inside the heredoc, expected shapes are embedded as YAML text copied verbatim from spec §4.1 (the two inputs, the `workflow_call` `outputs`, the job `outputs`) and §4.2 (the four new steps; the step-1 `if` string) and parsed with `yaml.safe_load`, so they compare equal to the working copy exactly as GitHub reads it. Failure lines keep the `(n) message` form, n = 1..4 per the rewritten header.
- Consumed by Task 4 (its green signal) and by the §4.9 re-merge (adapted, not copied).

- [ ] **Step 1: Rewrite the check (this is the test)** — the header lists the four §4.7 assertions; the `NATIVE_ENV` special case (`:90-91`, `:133-137`, `:149-150`) is deleted. Assertions:
  1. `list(new_in) == list(old_in) + ["testmon", "testmon-data-paths"]`, each new input equal to its embedded mapping, every baseline input unchanged.
  2. New step labels = baseline labels with `Testmon plan`, `Restore testmon data`, `Testmon decide` inserted immediately before `pytest` and `Save testmon data` appended last; each new step equals its embedded mapping key for key; each new step's `if` has `inputs.testmon` as a conjunct (the expression inside `${{ }}` is exactly `inputs.testmon`, as for `Testmon decide`, or contains `inputs.testmon &&`) or is the plan step's `inputs.testmon || inputs.testmon-data-paths != ''` form.
  3. Baseline steps equal their baseline copy except: `Locate this workflow's commit` and `Check out the shared scripts` differ only in `if`, equal to the §4.2 step-1 string; `pytest` `env` = baseline env plus exactly `TESTMON_ARGS: ${{ steps.testmon-decide.outputs.pytest-args }}`, `run` = baseline `run` with `cov_args=()\n` → `cov_args=()\nread -ra tm_args <<<"$TESTMON_ARGS"\n` and `"${cov_args[@]}" ${{ inputs.pytest-args }}` → `"${cov_args[@]}" "${tm_args[@]}" ${{ inputs.pytest-args }}`, and the comment line `# which pytest-cov enforces; the workflow never passes its own.` → two lines at the same indent, `# which pytest-cov enforces; the workflow passes none of its own,` and `# except --cov-fail-under=0 on a testmon-selected run.`. Before replacing, assert the baseline holds exactly 1, 2 and 1 occurrences, else fail `(3) baseline pytest run drifted`. Differences print with the existing unified diff.
  4. Workflow-level and job-level keys unchanged except `on.workflow_call.outputs` equal to the embedded mapping and job `test` `outputs` equal to the embedded mapping.

- [ ] **Step 2: Run to verify it fails against the unchanged workflow**

Run: `bash tests/check-python-test-additive.sh`
Expected: exit 1, with `(1)` lines naming `testmon`/`testmon-data-paths` missing, a `(2)` steps line, and `(4)` lines for the missing outputs; no Python traceback.

- [ ] **Step 3: Commit**

```bash
git add tests/check-python-test-additive.sh
git commit -m "test(python-test): rebaseline the additive check with the testmon allow-list (#21)"
```

### Task 4: Wire testmon into python-test.yml, plus README (implements §4.1, §4.2, §4.8, §5.1 S1-S2)

Model: sonnet. Effort: 0.45 d. Depends on Tasks 1-3 (step names, output names, the allow-list).

**Files:**
- Modify: `.github/workflows/python-test.yml` (inputs after `native-module` `:100-107`; `outputs` before `secrets` `:108`; job `outputs` after `timeout-minutes` `:117`; `if` at `:163` and `:175`; three steps between `pyright ratchet` `:296` and `pytest` `:325`; `pytest` env `:326-330`, `cov_args=()` `:332`, invocations `:343`, `:416`; `Save testmon data` after the upload step `:459-468`)
- Modify: `tests/lib.sh` (gains `extract_run WORKFLOW STEP_NAME DEST`, moved from `tests/test_gpu_lock_inputs.sh:10-29`), `tests/test_gpu_lock_inputs.sh:35-36` (calls the lib version), `tests/test_testmon.sh` (S1-S2)
- Modify: `README.md` (new section appended after line 85)

**Interfaces:**
- Consumes: `testmon.sh plan|decide` outputs (Tasks 1-2); the Task 3 allow-list, which this edit must satisfy string-exact.
- Produces: `workflow_call` output `testmon-selected`; step output `steps.testmon-decide.outputs.selection` (read by the §4.9 re-merge).

- [ ] **Step 1: Write the failing tests** — promote `extract_run` to `tests/lib.sh` (second real use) and point `test_gpu_lock_inputs.sh` at it. In `test_testmon.sh`, S1-S2 per §5.1: extract the `pytest` run, replace `${{ inputs.pytest-args }}` with `-m "not slow" -rA`, stub `.venv/bin/pytest` logging `printf '[%s]' "$@"` (an empty argument shows as `[]`), run `env GPU_LOCK=false COVERAGE=false TESTMON_ARGS=… bash --noprofile --norc -eo pipefail`. S1 (`TESTMON_ARGS=`): log is `[-m][not slow][-rA]`. S2: log is `[--testmon-forceselect][--cov-fail-under=0][-m][not slow][-rA]`.

- [ ] **Step 2: Run to verify it fails**

Run: `bash tests/test_testmon.sh; bash tests/test_gpu_lock_inputs.sh`
Expected: `test_testmon.sh` fails on S2 only (no `tm_args` yet); `test_gpu_lock_inputs.sh: ok`.

- [ ] **Step 3: Edit the workflow** — copy the §4.1 YAML blocks and §4.2 steps verbatim (including the comment above `Testmon plan`); change the two `if`s to the §4.2 step-1 string; add `TESTMON_ARGS` to the pytest env, the `read -ra tm_args` line after `cov_args=()`, `"${tm_args[@]}"` in both invocations, and the floor comment (`:338-339`) reworded exactly as Task 3 item 3 expects.

- [ ] **Step 4: Write the README section** — append `## Python tests: python-test.yml` → `### pytest-testmon selection` with: the two input rows and the `testmon-selected` output row (table style of `README.md` `### Inputs`); per-event behaviour (§1); caller contract (four bullets of §4.8); the 8-day rule; force-full rules (data paths, the built-in list, bash glob `*` matches `/`); `-k`/node ids intersect with selection; self-hosted runners use GitHub's cache service.

- [ ] **Step 5: Run to verify it passes**

Run: `bash tests/test_testmon.sh && bash tests/test_gpu_lock_inputs.sh && bash tests/check-python-test-additive.sh && bash tests/check-shared-steps.sh && uvx --from actionlint-py==1.7.12.25 actionlint && git diff --exit-code .github/actionlint.yaml`
Expected: four `: ok` lines, actionlint silent with exit 0, no diff.

- [ ] **Step 6: Commit**

```bash
git add .github/workflows/python-test.yml tests/lib.sh tests/test_gpu_lock_inputs.sh tests/test_testmon.sh README.md
git commit -m "feat(python-test): opt-in pytest-testmon selection (#21)"
```

- [ ] **Step 7: Negative probe (not committed)** — `sed -i "s/if: \${{ inputs.testmon \&\& steps.testmon-plan.outputs.mode == 'select' }}/if: \${{ steps.testmon-plan.outputs.mode == 'select' }}/" .github/workflows/python-test.yml`, run `bash tests/check-python-test-additive.sh`, then `git checkout -- .github/workflows/python-test.yml`.
Expected: exit 1 with a `(2)` line naming `Restore testmon data` and key `'if'`; `git status --short` clean afterwards.
Then a second probe: `sed -i '/^ *read -ra tm_args <<<"\$TESTMON_ARGS"$/d' .github/workflows/python-test.yml`, run `bash tests/check-python-test-additive.sh`, then `git checkout -- .github/workflows/python-test.yml`. Expected: exit 1 with a `(3)` line naming `pytest` and key `'run'` and its unified diff; `git status --short` clean afterwards.

### Task 5: Caller verification on marginalia — orchestrator, not an implementer (implements §5.3)

Effort: 0.75 d. Depends on Tasks 1-4 and this branch pushed to `KayGHD/KayGHD`. Load `penstock:gpu-run-serialization` first (shared runner host).

- [ ] Scratch branch `ci/testmon-pilot` in `KayGHD/marginalia` off `origin/main`, never merged: `pytest-testmon` in the dev extra + `uv lock`; `test.yml` `uses: KayGHD/KayGHD/.github/workflows/python-test.yml@feat/21-testmon-selection`, `testmon: true`, `testmon-data-paths` = `tests/fixtures/*`, `tests/support/*`, `src/marginalia/data/*`, `src/marginalia/storage/migrations/*`; triggers gain `workflow_dispatch:` and `pull_request.branches: [ci/testmon-pilot]`; `coverage-gates` `if` gains `&& needs.test.outputs.testmon-selected != 'true'`.
- [ ] **V1:** `gh workflow run test.yml -R KayGHD/marginalia --ref ci/testmon-pilot`. Expect: `test` green; summary `testmon: recording run, whole suite`; log `testmon: selection deactivated`; `Locate this workflow's commit` logs `shared scripts: KayGHD/KayGHD@<40 hex>` (a failure there: stop, spec §7 row 8); pass/fail/skip counts and coverage total equal the latest green `main` run (spec §7 row 2; a difference: stop); `gh api repos/KayGHD/marginalia/actions/caches --jq '.actions_caches[] | select(.key|startswith("kayghd-testmon-"))'` lists one entry on `refs/heads/ci/testmon-pilot` dated today; record `size_in_bytes`. A 422 from the dispatch: stop and ask the user (spec §7 row 1).
- [ ] **V2:** branch `ci/testmon-pilot-select`, one behaviour-neutral edit inside one function under `src/marginalia/` outside the data paths; draft PR against `ci/testmon-pilot`. Expect summary `testmon: selected run, record from <V1 date> (0 days old); coverage floor not enforced`, `N deselected` and fewer tests than V1, `coverage-gates` skipped, job time recorded beside V1's.
- [ ] **V3:** branch `ci/testmon-pilot-data`, byte-neutral change to one `tests/fixtures/` file whose tests pass locally with it; draft PR. Expect summary `testmon: whole suite — tests/fixtures/<file> matches testmon data path tests/fixtures/*`, V1's test count, `coverage-gates` green.
- [ ] **V4:** a PR run on the scratch branch with both `testmon` and `testmon-data-paths` removed: all four testmon steps `skipped` in `gh run view --json jobs`, `testmon-selected` `false`.
- [ ] Cleanup: close the draft PRs, delete the three branches, `gh cache delete <key> -R KayGHD/marginalia`. Record V1 size and V1/V2 times in the PR description.

### Task 6: Review and merge — orchestrator

No effort figure. Depends on Tasks 1-4 (and Task 5's verification before merge).

- [ ] The orchestrator runs `kayghd:orchestrate-issue` steps 10-12: simplify, code review of `git diff origin/main...HEAD`, `kayghd:verify-change`, then the no-CI merge with `local_gates` (`bash tests/run.sh`, actionlint).

Verification: the review summary is a PR comment; every Critical/Important finding is fixed (commit named) or rebutted with evidence in a PR comment. This repo has no CI (only `workflow_call` workflows, `required_checks: []`): the orchestrator merges under kayghd:orchestrate-issue's "No CI" path with `local_gates`; `kayghd:pr-checks-watch` does not apply.

## Note: re-merge after #20 (spec §4.9; not a task for this branch)

When #20 lands, the orchestrator re-merges this branch over it: `check-python-test-additive.sh` is not resurrected; its §4.7 allowances move into #20's `tests/check-skip-additive.sh`, adapted per §4.9 (guarded `if` form, `Save testmon data` between `Upload coverage and pyright reports` and `Re-publish the PR run's reports`, the union `if` for `Check out the shared scripts`); `selection` is wired into #20's record per §4.6 reconcile steps 1-4 with the `tests/test_skip_if_tested.sh` additions listed there.

## Review triage

Round 1 (`plan-review-r1/triage.jsonl`, reviewed at `3676099`; p1..p6 = kept rows in order; rulings in `plan-review-r1/design-rulings.md`):

- p1: applied — Task 3 item 2: the conjunct test accepts an `if` that is exactly `inputs.testmon` (Testmon decide), contains `inputs.testmon &&`, or is the plan-step form.
- p2: applied — Task 1 Step 1: P10 and P10b assert every compared `prefix` matches `^kayghd-testmon-v1-Linux-X64-[0-9a-f]{16}-$` before the equality compare.
- p3: applied — Task 4 Step 7: second uncommitted probe deletes the `read -ra tm_args` line and expects a `(3)` line naming `pytest` key `'run'`.
- p4: applied — Task 3 item 3 and Task 4 Step 3: a third exact replacement rewords the floor comment (`python-test.yml:338-339`) to the contract; spec §4.7 item 3 amended and its triage line added.
- p5: applied — spec §4.9: `pytest` has no §4.2 `if`; its `if` is #20's guard as #20 sets it; spec triage line added.
- p6: applied — Task 6 is the orchestrator's `kayghd:orchestrate-issue` steps 10-12 with the no-CI merge; `pr-checks-watch` and "merging is the user's call" dropped.

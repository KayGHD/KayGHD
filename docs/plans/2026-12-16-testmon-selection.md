---
Spec: docs/specs/2026-12-16-testmon-selection.md
Status: Ready
Effort: about 1.6 days remaining (Tasks 7, 8a-8c, 5); Tasks 1-4 done; Task 6 excluded
Dependencies: #20 merged as 841d844 on origin/main; Task 7 merges it in. Task 5 needs this branch pushed to KayGHD/KayGHD after Task 8c.
Last revised: 2026-12-16
Skeleton:
  - "Task 1 (done): testmon.sh plan subcommand + fakebin/date + tests P1-P12"
  - "Task 2 (done): testmon.sh decide subcommand + tests D1-D9b"
  - "Task 3 (done): rebaseline tests/check-python-test-additive.sh (retired by Task 7)"
  - "Task 4 (done): python-test.yml inputs/outputs/steps + S1-S2 + README section"
  - "Task 7: merge origin/main; resolve per spec §4.9; allowances into check-skip-additive.sh; selection into #20's record (§4.6)"
  - "Task 8a: line-coverage-config.py + tests C1-C13"
  - "Task 8b: decide derives the config, emits line-coverage; D-case updates; stub exec-through"
  - "Task 8c: python-test.yml testmon-line-coverage outputs, testmon description, floor comment; check-skip-additive.sh allowances; README"
  - "Task 5 (orchestrator): marginalia scratch-branch verification V4, V1-V3 against the reconciled head"
  - "Task 6 (orchestrator): orchestrate-issue steps 10-12"
---

# Opt-in pytest-testmon selection Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `python-test.yml` gains opt-in inputs `testmon` and `testmon-data-paths`: schedule/dispatch runs record a testmon database to the Actions cache, PR runs select affected tests from a record at most 8 days old, both measuring line coverage only with the floor off; every other run is unchanged. A selected run's #20 tested-tree record says `partial`.

**Architecture:** All decision logic lives in `.github/scripts/testmon.sh <plan|decide>`; the line-only coverage config is a separate stdlib primitive, `.github/scripts/line-coverage-config.py`, called by `decide`. The workflow adds four thin steps and the `tm_args` words on the pytest line. After the merge of #20, `tests/check-skip-additive.sh` is the one additive check and carries #21's exact allowances; `selection` reaches #20's record through env `SELECTION` on `Record the tested state`.

**Tech Stack:** bash 5, git, jq, GNU date, stdlib Python 3.11+ (`tomllib`, `json`, `configparser`), `actions/cache/{restore,save}@v6`, PyYAML 6.0.2 via `uvx` (tests), actionlint-py 1.7.12.25.

**Spec:** `docs/specs/2026-12-16-testmon-selection.md` at `f334edb` (binding answers: A1, B3, C2, D1 in `~/.local/state/kayghd-orchestration/KayGHD/21/questions.md`).

## Global Constraints

- `MAX_AGE_DAYS=8`, `FORMAT=v1`, `SELECTION_FULL=full`, `SELECTION_PARTIAL=partial` defined once, at the top of `testmon.sh` (§4.3).
- `FORCE_FULL_BUILTIN`: `pyproject.toml`, `*/pyproject.toml`, `pytest.ini`, `tox.ini`, `setup.cfg`, `.coveragerc`, `uv.lock`, `conftest.py`, `*/conftest.py` (§4.3).
- Cache key prefix `kayghd-testmon-<FORMAT>-<RUNNER_OS>-<RUNNER_ARCH>-<first 16 hex of sha256(jq -S -c INPUTS_JSON)>-`; key = prefix + `<YYYYMMDD>-<GITHUB_RUN_ID>-<GITHUB_RUN_ATTEMPT>` (§4.3 steps 3-4).
- Error strings verbatim: `::error::testmon-data-paths is set but testmon is not true`; `::error::pytest-testmon is not installed in the job venv: add pytest-testmon to [project.optional-dependencies] dev and re-lock`; `::error::testmon: cannot derive a line-only coverage config: <why>`.
- Every summary line and every `reason` string verbatim from the §4.3 decide table and plan steps 5-6.
- Each subcommand writes its outputs in ONE append to `$GITHUB_OUTPUT` as its last action; every value is one line. `decide` writes four keys: `selected`, `selection`, `line-coverage`, `pytest-args`.
- The derived config path is `$RUNNER_TEMP/kayghd-testmon/coverage.toml`; `<cfg>` = `--cov-config=$RUNNER_TEMP/kayghd-testmon/coverage.toml`, one word (§4.3, §4.3a).
- `line-coverage-config.py` is stdlib only, run with the job venv's interpreter (`.venv/bin/python`), copies `[tool.coverage]` verbatim and sets only `run.branch = false`; strings and keys written as `json.dumps(v, ensure_ascii=False).replace("\x7f", "\\u007f")`; a round-trip through `tomllib` guards the output (§4.3a).
- The `testmon` input description is exactly the §4.1 text (spec lines 274-279):
  `Select tests with pytest-testmon. schedule and workflow_dispatch runs run the whole suite and record; pull_request runs restore the newest record of at most 8 days and run only the affected tests. Both measure line coverage only with the coverage floor off; every other event runs as without testmon. Needs pytest-testmon in the locked dev extra.` (YAML `>` folded, line breaks as in §4.1). Workflow and `check-skip-additive.sh` carry the same text.
- testmon flags go on the pytest command line, never `PYTEST_ADDOPTS`; `TESTMON_DATAFILE` is not set (§4.2).
- `import-check.sh` is reused, not copied; the deleted `check-python-test-additive.sh` logic is ported into `check-skip-additive.sh`, not resurrected (house style: one additive check).
- Comments and docstrings: contract only; no PR/issue numbers, spec-§ labels, dates or measurements (`~/.claude/reference/docstring-hygiene.md`).
- Lint gate: `uvx --from actionlint-py==1.7.12.25 actionlint`, exit 0, no new entry in `.github/actionlint.yaml`.
- Implementers run only the focused test files of their task; the orchestrator runs `bash tests/run.sh` after each task (expected after Task 7: `tests/run.sh: all 9 file(s) passed`).
- Merge, not rebase: the branch is pushed. No push, no force-push by implementers.

## Review Focus

1. **A repo with no readable `pyproject.toml`, or a malformed one, on a coverage run** (the spec covers only the `.coveragerc`-family refusals): `line-coverage-config.py` exits 1 with one stderr line naming `pyproject.toml`, never a traceback and never a written file; `decide` then falls back (select) or fails loud (record). Tests C10, C11 (Task 8a), D6d (Task 8b).
2. **A coverage plugin table whose name contains a dot or a space** (`[tool.coverage."my.plugin"]`): the emitter must quote each header segment, or the round-trip fails on a supported config. Test C12, Task 8a.
3. **A Python traceback or multi-line message from the config script** reaching `decide`: the summary line and `::error::` must stay one line, and `$GITHUB_OUTPUT` must hold exactly four lines on a select fallback. Assertion in D6d, Task 8b.
4. **`record` failing on a selected PR run** (it is `continue-on-error`): no `record-name` line in `$GITHUB_OUTPUT`, so `Upload the tested record` is skipped, never uploaded under the full name. Test R5, Task 7.
5. **The #20 guard dropped from a testmon step when resolving the merge** (git's auto-merge already produced unguarded testmon steps): the extended `check-skip-additive.sh` must name each unguarded step. Task 7 Step 3 is that RED, run on the auto-merged text.

---

### Task 1: `testmon.sh plan` (implements §4.3 plan, §5.1 P1-P11)

**Done: implemented at 70e66d7.** Kept for the record; do not re-run.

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

**Done: implemented at 9dc4e1a.** Kept for the record; do not re-run.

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

**Done: implemented at ad6dc3a.** Kept for the record; do not re-run.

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

**Done: implemented at 6abc05f, with f6e9ba6 (simplify) and d0d8222 (final review fixes).** Kept for the record; do not re-run.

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

### Task 7: Merge `origin/main` and reconcile with #20 (implements §4.6, §4.9, §5.2 after-merge)

Model: opus (a three-workflow additive check and a cross-script contract; a loose resolution silently weakens the guard on the published `@v2` surface). Effort: 0.5 d. Depends on Tasks 1-4.

**Files:**
- Merge: `git merge origin/main` (`841d844`). Predicted conflicts (`git merge-tree --write-tree HEAD origin/main`): `.github/workflows/python-test.yml` (three hunks: inputs/outputs, the `Check out the shared scripts` `if`, Save vs Re-publish/Record/Upload) and `tests/check-python-test-additive.sh` (modify/delete). `README.md`, `tests/lib.sh` auto-merge.
- Delete: `tests/check-python-test-additive.sh`
- Modify: `tests/check-skip-additive.sh` (header `:1-21`; constants `:48-75`; `expect_python_test` `:172-181`; `check_inputs` `:209-224`; `check_workflow_keys` `:233-241`; `check_jobs` job-key loop `:251-253`)
- Modify: `.github/scripts/skip-if-tested.sh` (`preimage` `:89-113`, the constant `selection: "full"` at `:108`; `write_record` `:373-393`)
- Modify: `tests/test_skip_if_tested.sh` (new cases R2-R5 after R1, `:499-514`)
- Modify: `.github/workflows/python-test.yml` (record/upload, `origin/main:python-test.yml:549-574`), `.github/workflows/python-lint.yml` (`:189-210`), `.github/workflows/rust-pyo3.yml` (`:258-279`, `:484-505`)
- Modify: `tests/check-shared-steps.sh` (`PINNED_IF` `:185-192`, `PER_JOB_ENV` `:207`, per-job env check `:268-274`)

**Interfaces:**
- Consumes: `steps.testmon-decide.outputs.selection` (Task 2); the Task 3 expected mappings, ported from `d10ced9:tests/check-python-test-additive.sh` (`NEW_INPUTS` `:46-66`, `WORKFLOW_OUTPUTS` `:68-74`, `JOB_OUTPUTS` `:76-80`, `PRE_PYTEST_STEPS` `:82-113`, `LAST_STEPS` `:115-124`, `PYTEST_ENV_ADDED` `:133-137`, `PYTEST_RUN_EDITS`/`FLOOR_COMMENT*` `:139-152`, `expected_pytest` `:272-288`), each carrying the text currently on this branch.
- Produces: `skip-if-tested.sh record` reads env `SELECTION` (`partial` → `"partial"`, anything else → `"full"`) and appends `record-name=<record_name_of "$PREIMAGE">` to `$GITHUB_OUTPUT` as its last action, only on success. Step `Record the tested state` has `id: tested-record` in all four jobs. In `check-skip-additive.sh`: module constants `TESTMON_INPUTS`, `TESTMON_WORKFLOW_OUTPUTS`, `TESTMON_JOB_OUTPUTS`, `TESTMON_PRE_PYTEST`, `TESTMON_SAVE`, `LOCATE_IF`, `FLOOR_COMMENT_NEW` (Task 8c edits these by name).

- [ ] **Step 1: Merge** — `git merge origin/main`. Expected: `CONFLICT (content): Merge conflict in .github/workflows/python-test.yml` and `CONFLICT (modify/delete): tests/check-python-test-additive.sh deleted in origin/main and modified in HEAD`. Then `git rm tests/check-python-test-additive.sh`.

- [ ] **Step 2: Resolve the three python-test.yml hunks, nothing else** — (a) inputs: `testmon`, `testmon-data-paths` right after `native-module`, then `skip-if-tested` last; then the `outputs:` block (this branch's one `testmon-selected` entry) before `secrets`. (b) `Check out the shared scripts` `if` = the §4.9 item 3 union: `${{ inputs.native-package != '' || inputs.native-module != '' || inputs.testmon || inputs.testmon-data-paths != '' || (job.workflow_sha != '' && job.workflow_repository != '') }}`. (c) order after `Upload coverage and pyright reports`: `Save testmon data`, `Re-publish the PR run's reports`, `Record the tested state`, `Upload the tested record`. Leave the auto-merged `Testmon plan`/`Restore testmon data`/`Testmon decide` and `Save testmon data` `if`s exactly as git left them (unguarded). `grep -c '^<<<<<<<\|^>>>>>>>' .github/workflows/python-test.yml` → `0`.

- [ ] **Step 3: Extend `check-skip-additive.sh` (the test), then watch it fail on the unguarded steps** — per §4.9 "`tests/check-skip-additive.sh` gains #21's allowances", `BASELINE=5bf399f` unchanged:
  - `check_inputs`, python-test.yml only: `testmon` and `testmon-data-paths` allowed as added, each equal to `TESTMON_INPUTS[name]`, at indexes `index("native-module")+1` and `+2`; otherwise `(1) input 'testmon' …` failures. python-lint/rust-pyo3 allow no new input.
  - `expect_python_test`: `TEST_SHARED_IF` becomes the Step 2(b) string; `Locate this workflow's commit` expects `if` = `LOCATE_IF` = `${{ inputs.native-package != '' || inputs.native-module != '' || inputs.testmon || inputs.testmon-data-paths != '' }}`; in `body`, `TESTMON_PRE_PYTEST` (each step's `if` passed through `guarded()`) goes immediately before `pytest`, and `TESTMON_SAVE` (`if` through `guarded()`) immediately after `UPLOAD`; `pytest`'s expectation is its guarded baseline with `env.TESTMON_ARGS` added and the ported `expected_pytest` run edits (drift → `(2) … baseline pytest run drifted`).
  - `check_workflow_keys` and the job-key loop, python-test.yml only: `on.workflow_call.outputs` must equal `TESTMON_WORKFLOW_OUTPUTS` and job `test` `outputs` must equal `TESTMON_JOB_OUTPUTS`, else `(3)`; every other key unchanged as today.
  - Header: assertion list names the testmon additions; the rebaseline rule line stays.
  Run: `bash tests/check-skip-additive.sh`
  Expected: exit 1; exactly four `python-test.yml: (2) job test step <i> '<name>' key 'if' differs` lines, naming `Testmon plan`, `Restore testmon data`, `Testmon decide`, `Save testmon data`; no `(1)` or `(3)` line; no traceback.

- [ ] **Step 4: Guard the four testmon steps** — each `if` becomes `${{ steps.tested.outputs.skip != 'true' && (<its §4.2 expression>) }}` (e.g. `Testmon decide`: `${{ steps.tested.outputs.skip != 'true' && (inputs.testmon) }}`; Save: `… && (success() && inputs.testmon && steps.testmon-plan.outputs.mode == 'record') }}`).
  Run: `bash tests/check-skip-additive.sh && bash tests/check-shared-steps.sh && bash tests/test_testmon.sh && uvx --from actionlint-py==1.7.12.25 actionlint`
  Expected: `check-skip-additive.sh: ok`, `check-shared-steps.sh: ok`, `test_testmon.sh: ok`, actionlint exit 0.

- [ ] **Step 5: Negative probe (not committed)** — `cp .github/workflows/python-test.yml /tmp/t21-pt.bak`; in the working copy change `Testmon decide`'s `if` back to `${{ inputs.testmon }}`; run `bash tests/check-skip-additive.sh`; `cp /tmp/t21-pt.bak .github/workflows/python-test.yml`.
  Expected: exit 1 with exactly one `python-test.yml: (2)` line, naming `Testmon decide` key `'if'`; `cmp /tmp/t21-pt.bak .github/workflows/python-test.yml` silent afterwards.

- [ ] **Step 6: Commit the merge**

```bash
git add .github/workflows/python-test.yml tests/check-skip-additive.sh
git commit --no-edit -m "Merge origin/main: reconcile testmon with skip-if-tested (#21)" -m "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```
  Then `bash tests/run.sh` → `tests/run.sh: all 9 file(s) passed` (orchestrator gate before Step 7).

- [ ] **Step 7: Write the failing selection tests** in `tests/test_skip_if_tested.sh`, after R1, each from `baseline` + `run_find`:
  - R2 `SELECTION=partial`: `rec_file=$(SELECTION=partial make_record)`; `jq -r .preimage.selection "$rec_file"` = `partial`; `out_value record-name` matches `^kayghd-tested-[0-9a-f]{64}$` and differs from the record-name of `make_record` with `SELECTION` unset.
  - R3 `SELECTION=bogus`: `.preimage.selection` = `full`.
  - R4 `SELECTION` unset, and again `SELECTION=` (empty, as lint/rust pass it): each `out_value record-name` equals the `find` record-name saved before `make_record` (`record_name` helper, `:138-141`); `.preimage.selection` = `full`.
  - R5 `WF_SHA=` (record fails): call directly, not through `make_record` (its command substitution hides `$RC`): `: >"$GITHUB_OUTPUT"; WF_SHA= run_capture bash "$SCRIPT" record`; then `$RC` is not `0` and `grep -c '^record-name=' "$GITHUB_OUTPUT"` = `0`.
  Run: `bash tests/test_skip_if_tested.sh`
  Expected: exit 1; FAIL lines for R2 (selection `full`, empty record-name) and R4 (empty record-name); R3 and R5 may already pass.

- [ ] **Step 8: Implement in `skip-if-tested.sh`** — `preimage` passes `--arg selection` = `partial` iff `${SELECTION:-} == partial`, else `full`, replacing the constant at `:108`; `write_record` appends `printf 'record-name=%s\n' "$(record_name_of "$PREIMAGE")" >>"$GITHUB_OUTPUT"` after the record file is written, as its last action.
  Run: `bash tests/test_skip_if_tested.sh` → `test_skip_if_tested.sh: ok`.

- [ ] **Step 9: Pin the workflow contract in `check-shared-steps.sh` (red)** — `PER_JOB_ENV[RECORD]` gains `SELECTION`; beside the `REPORTS_ID` check (`:268-274`), `env.SELECTION` must be `${{ steps.testmon-decide.outputs.selection || 'full' }}` in python-test.yml and `''` elsewhere; `PINNED_IF[UPLOAD]` becomes `${{ success() && github.event_name == 'pull_request' && steps.tested-record.outputs.record-name != '' }}`; a new `PINNED_NAME` check beside `PINNED_IF` requires python-test.yml `Upload the tested record` `with.name` == `${{ steps.tested-record.outputs.record-name }}` (failure line: `python-test.yml job 'test' step 'Upload the tested record' must have with.name: …`). `common()` compares each job with python-test.yml, so the pinned python-test values (`id: tested-record`, the upload `if` and `with.name`) reach python-lint and rust-pyo3 through that comparison.
  Run: `bash tests/check-shared-steps.sh`
  Expected: exit 1, naming `env.SELECTION` in all four jobs, and the `Upload the tested record` `if` and `with.name` in python-test.yml.

- [ ] **Step 10: Edit the four jobs** — `Record the tested state` gains `id: tested-record` and `env.SELECTION` (python-test: `${{ steps.testmon-decide.outputs.selection || 'full' }}`; python-lint `lint`, rust-pyo3 `rust` and `python`: `SELECTION: ''`); `Upload the tested record` takes `if` and `name` from `steps.tested-record.outputs.record-name`.
  Run: `bash tests/check-shared-steps.sh && bash tests/check-skip-additive.sh && bash tests/test_skip_if_tested.sh && uvx --from actionlint-py==1.7.12.25 actionlint`
  Expected: three `: ok` lines; actionlint exit 0.

- [ ] **Step 11: Commit**

```bash
git add .github/scripts/skip-if-tested.sh tests/test_skip_if_tested.sh tests/check-shared-steps.sh .github/workflows/python-test.yml .github/workflows/python-lint.yml .github/workflows/rust-pyo3.yml
git commit -m "feat(skip-if-tested): record the testmon selection in the tested record (#21)" -m "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

### Task 8a: `line-coverage-config.py` (implements §3.8, §4.3a, §5.1 C1-C9)

Model: sonnet. Effort: 0.15 d. Depends on Task 7 (edits the merged tree).

**Files:**
- Create: `.github/scripts/line-coverage-config.py`
- Modify: `tests/test_testmon.sh` (C cases, before the `finish` line; a `python3` ≥ 3.11 check at the top)

**Interfaces:**
- Produces: `line-coverage-config.py <pyproject.toml> <out.toml>` — exit 0 with `<out.toml>` written (parent created), or exit 1 with one stderr line, the reason alone (no prefix), e.g. `.coveragerc exists`, `tox.ini has a [coverage:report] section`, `report.x: unsupported value type date`, `derived config does not round-trip`, `cannot read pyproject.toml: <OSError or TOMLDecodeError message>`, and no file written. Wrong argument count: exit 1, `usage: line-coverage-config.py <pyproject.toml> <out.toml>`. The refusal files are looked up in the directory holding `<pyproject.toml>`. Task 8b consumes this contract.
- Test helpers: `run_lcc` (cwd `$SANDBOX/ws`, `python3 "$REPO_DIR/.github/scripts/line-coverage-config.py" pyproject.toml "$SANDBOX/out/coverage.toml"` under `run_capture`); `assert_roundtrip ID` (a `python3 -c` with `tomllib`: the out file's top level is exactly `{"tool": {"coverage": X}}` where X is the input's `tool.coverage` with `run.branch` set to `false`).

- [ ] **Step 1: Write the failing tests** — C1-C9 exactly as the §5.1 table (C4 includes the non-BMP string `"pragma: no cover 🙈"` and a string containing U+007F (DEL), written into pyproject as the TOML escape `\u007f`), plus:
  - C10: no `pyproject.toml` in `$SANDBOX/ws` → exit 1; stderr contains `pyproject.toml`; no out file.
  - C11: `pyproject.toml` with `[tool.coverage.run` (unterminated header) → exit 1; output is one line containing `pyproject.toml`; no `Traceback`.
  - C12: a table `[tool.coverage."my.plugin"]` with `opt = "a b"` and a table `[tool.coverage."two words"]` → exit 0; round-trips.
  - C13: `tox.ini` with a `[coverage:report]` section beside a valid pyproject → exit 1; stderr names `tox.ini`; no out file.
  - The C7, C8, C10, C13 cases also assert `[[ ! -e $SANDBOX/out/coverage.toml ]]`.
  Run: `bash tests/test_testmon.sh`
  Expected: exit 1; FAIL lines for C1-C13 only (the script does not exist); P, D, S cases still pass.

- [ ] **Step 2: Implement** the five §4.3a steps in order (refusals → load → copy + `run.branch = false` → serialise → round-trip check → write). Serialise: any non-table value directly under `tool.coverage` under a `[tool.coverage]` header first, then each table under `[tool.coverage.<seg>…]` with every segment written by the string encoder, nested tables recursively as dotted headers, keys by the string encoder; strings `json.dumps(v, ensure_ascii=False).replace("\x7f", "\\u007f")`; `bool` before `int`; `int`/`float` by `repr`; lists element by element (inline tables inside lists encoded as `{k = v, …}`); anything else refused naming the dotted key. Module docstring states the contract only.
  Run: `bash tests/test_testmon.sh`
  Expected: `test_testmon.sh: ok`.

- [ ] **Step 3: Commit**

```bash
git add .github/scripts/line-coverage-config.py tests/test_testmon.sh
git commit -m "feat(testmon): derive a line-only coverage config from pyproject (#21)" -m "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

### Task 8b: `decide` derives the config and emits `line-coverage` (implements §4.3 decide table, §4.3a whitespace rule, §5.1 D-cases and S2)

Model: sonnet. Effort: 0.2 d. Depends on Task 8a.

**Files:**
- Modify: `.github/scripts/testmon.sh` (header comment `:14-20`; `emit` `:136-140`; `decide` `:147-191`)
- Modify: `tests/test_testmon.sh` (`mk_venv_stub` `:11-25`; `assert_decision` `:266-273`; D1-D9b `:277-350`; S2 `:384-389`)

**Interfaces:**
- Consumes: `line-coverage-config.py` contract (Task 8a).
- Produces: `decide` outputs `selected`, `selection`, `line-coverage` (`true|false`), `pytest-args`, in that order, one append. Task 8c wires `steps.testmon-decide.outputs.line-coverage`.
- `mk_venv_stub`: when called as the import check (`$1 = -c` and the last argument `testmon`) it answers as today; every other call `exec python3 "$@"`.
- `assert_decision ID SELECTED SELECTION LINECOV ARGS SUMMARY`.

- [ ] **Step 1: Write the failing tests** — every D case calls `mk_venv_stub` and asserts `line-coverage`; with `COVERAGE=true`, `$SANDBOX/ws/pyproject.toml` holds `[tool.coverage.run]` `source = ["pkg"]`, `branch = true`. Rows exactly as §5.1 D1, D1b, D1c, D1d, D2-D9 and §4.3 table, including:
  - D1: args `--testmon-noselect --cov-config=$RUNNER_TEMP/kayghd-testmon/coverage.toml --cov-fail-under=0`, `line-coverage=true`, the file parses to `{"tool":{"coverage":{"run":{"source":["pkg"],"branch":false}}}}`, summary `testmon: recording run, whole suite; line coverage only, coverage floor not enforced`.
  - D1c/D1d: exit 1, output contains `::error::testmon: cannot derive a line-only coverage config:` and `.coveragerc` / `whitespace`; `$GITHUB_OUTPUT` empty.
  - D4: args `--testmon-forceselect --cov-config=$RUNNER_TEMP/kayghd-testmon/coverage.toml --cov-fail-under=0`, summary `testmon: selected run, record from 20261208 (8 days old); line coverage only, coverage floor not enforced`.
  - D6 (`COVERAGE=false`): args `--testmon-forceselect`, `line-coverage=false`, summary `testmon: selected run, record from 20261208 (8 days old)`; no file under `$RUNNER_TEMP/kayghd-testmon`.
  - D6b (`setup.cfg` with `[coverage:run]`), D6c (`RUNNER_TEMP` with a space): exit 0, `selected=false`, `selection=full`, `line-coverage=false`, empty args, summary begins `testmon: whole suite — cannot derive a line-only coverage config: ` and names `setup.cfg` / `whitespace`.
  - D6d (Review Focus 1, 3): as D4 with a malformed `pyproject.toml` → exit 0, whole-suite fallback, the summary file is exactly one line, `wc -l < "$GITHUB_OUTPUT"` is `4`.
  - D9/D9b: `line-coverage=false`.
  - S2: `TESTMON_ARGS='--testmon-forceselect --cov-config=/tmp/rt/kayghd-testmon/coverage.toml --cov-fail-under=0'` → log `[--testmon-forceselect][--cov-config=/tmp/rt/kayghd-testmon/coverage.toml][--cov-fail-under=0][-m][not slow][-rA]` (passes already; it pins the three-word form).
  Run: `bash tests/test_testmon.sh`
  Expected: exit 1; FAIL lines for D1, D1c, D1d, D4, D6, D6b, D6c, D6d and the `line-coverage` assertion of every D case; C, P and S cases pass.

- [ ] **Step 2: Implement** — a `derive_config` function: refuse when `$RUNNER_TEMP` matches `*[[:space:]]*` (why `$RUNNER_TEMP contains whitespace`), else run `.venv/bin/python "$(dirname "$0")/line-coverage-config.py" pyproject.toml "$RUNNER_TEMP/kayghd-testmon/coverage.toml"` capturing stderr, why = `one_line` of it. Call it only when `COVERAGE=true`: in `record` (failure → `die "testmon: cannot derive a line-only coverage config: $why"`, nothing appended) and in `select` after every other check passed (failure → `whole_suite "cannot derive a line-only coverage config: $why"`). `emit` gains the `line-coverage` argument; every `whole_suite` row emits `false`. Rewrite the header comment's decide paragraph to the new contract (the record refusal is the one non-zero exit).
  Run: `bash tests/test_testmon.sh`
  Expected: `test_testmon.sh: ok`.

- [ ] **Step 3: Commit**

```bash
git add .github/scripts/testmon.sh tests/test_testmon.sh
git commit -m "feat(testmon): line-only coverage on record and selected runs (#21)" -m "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

### Task 8c: Workflow outputs, input description, floor comment, additive allowance, README (implements §4.1, §4.5, §4.7 item 3 wording, §4.8, §4.9 allowances)

Model: sonnet. Effort: 0.25 d. Depends on Tasks 7 and 8b.

**Files:**
- Modify: `tests/check-skip-additive.sh` (the Task 7 constants `TESTMON_INPUTS`, `TESTMON_WORKFLOW_OUTPUTS`, `TESTMON_JOB_OUTPUTS`, `FLOOR_COMMENT_NEW`)
- Modify: `.github/workflows/python-test.yml` (`testmon` description; `on.workflow_call.outputs`; job `outputs`; the pytest floor comment, today `# except --cov-fail-under=0 on a testmon-selected run.`)
- Modify: `README.md` (`### pytest-testmon selection`: output rows, Record/Select bullets, caller contract, the dependency-change paragraph)

**Interfaces:**
- Consumes: `steps.testmon-decide.outputs.line-coverage` (Task 8b).
- Produces: `workflow_call` output `testmon-line-coverage` (read by Task 5's scratch job and by callers' `coverage-gates`).

- [ ] **Step 1: Update the allowances (the test)** — copy verbatim from spec §4.1: `TESTMON_INPUTS["testmon"].description` = the Global Constraints text; `TESTMON_WORKFLOW_OUTPUTS` = both §4.1 entries (`testmon-selected` with description `"'true' when pytest ran a testmon selection (a subset of the tests), else 'false'"`, and `testmon-line-coverage`); `TESTMON_JOB_OUTPUTS` = both §4.1 job entries. `FLOOR_COMMENT_NEW` second line = `# except --cov-fail-under=0 on a testmon run.` (§4.7 item 3).
  Run: `bash tests/check-skip-additive.sh`
  Expected: exit 1 with a `(1) input 'testmon'` line, `(3)` lines for `on.workflow_call.outputs` and job `test` `outputs`, and a `(2)` line for `pytest` key `'run'`.

- [ ] **Step 2: Edit the workflow** — copy the §4.1 `testmon` description, `outputs` block and job `outputs` verbatim; reword the floor comment to the Step 1 line.
  Run: `bash tests/check-skip-additive.sh && bash tests/check-shared-steps.sh && bash tests/test_testmon.sh && uvx --from actionlint-py==1.7.12.25 actionlint && git diff --exit-code .github/actionlint.yaml`
  Expected: three `: ok` lines, actionlint exit 0, no diff.

- [ ] **Step 3: README** — per §4.8: the `testmon-selected` row says "a subset of the tests"; a new `testmon-line-coverage` output row; Record bullet: line coverage only, floor not enforced (no longer "every gate, the coverage floor included"); Select bullet: line coverage only, `<cfg>` and `--cov-fail-under=0` when `coverage` is on; caller contract: the no-ratchet flag keys on `testmon-line-coverage == 'true'` (record and selected runs), testmon runs are line-only because pytest-testmon refuses branch coverage while every other run keeps branch coverage and the floor, and every coverage setting must live in `pyproject.toml` (a `.coveragerc`, `.coveragerc.toml` or a `coverage:` section in `setup.cfg`/`tox.ini` turns selection off and fails a record run). The dependency-change paragraph: "coverage floor off" → "line coverage only, floor off". Check: `grep -c 'testmon-line-coverage' README.md` ≥ 2; `grep -n 'coverage floor included' README.md` prints nothing.

- [ ] **Step 4: Negative probe (not committed)** — `cp .github/workflows/python-test.yml /tmp/t21-pt.bak`; `sed -i 's/Both measure line coverage only with the/Both measure line coverage with the/' .github/workflows/python-test.yml`; `bash tests/check-skip-additive.sh`; `cp /tmp/t21-pt.bak .github/workflows/python-test.yml`.
  Expected: exit 1 with a `python-test.yml: (1) input 'testmon' …` line; `git status --short` shows only the files this task staged or modified.

- [ ] **Step 5: Commit**

```bash
git add tests/check-skip-additive.sh .github/workflows/python-test.yml README.md
git commit -m "feat(python-test): testmon-line-coverage output and line-only contract (#21)" -m "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

### Task 5: Caller verification on marginalia — orchestrator, not an implementer (implements §5.3)

Effort: 0.5 d. Depends on Tasks 7-8c, `bash tests/run.sh` green, and this branch pushed to `KayGHD/KayGHD`. Load `penstock:gpu-run-serialization` first (shared runner host; the suite takes no GPU lock).

- [ ] **Rebuild the scratch branch** `ci/testmon-pilot` in `KayGHD/marginalia` from the current `origin/main` (not the old `931bdaf`), never merged: `pytest-testmon` in the dev extra + `uv lock`; `test.yml` `uses: KayGHD/KayGHD/.github/workflows/python-test.yml@feat/21-testmon-selection`, `testmon: true`, `testmon-data-paths` = `tests/fixtures/*`, `tests/support/*`, `src/marginalia/data/*`, `src/marginalia/storage/migrations/*`; triggers gain `workflow_dispatch:` and `pull_request.branches: [ci/testmon-pilot]`; `coverage-gates` `if` gains `&& needs.test.outputs.testmon-line-coverage != 'true'`; a scratch-only job `testmon-outputs` (`needs: test`, `if: ${{ !cancelled() }}`, same runner labels) whose one step is `echo "testmon-selected=${{ needs.test.outputs.testmon-selected }} testmon-line-coverage=${{ needs.test.outputs.testmon-line-coverage }}" >> "$GITHUB_STEP_SUMMARY"` (the "outputs line" below).
- [ ] **V4 baseline, first.** Branch `ci/testmon-pilot-baseline` off `ci/testmon-pilot`, both `testmon` and `testmon-data-paths` removed; draft PR against `ci/testmon-pilot`. Expect: `test` green; the four testmon steps `skipped` in `gh run view --json jobs`; outputs line `testmon-selected=false testmon-line-coverage=false`; `coverage.json` `meta.branch_coverage == true`; `coverage-gates` ran and green. Save the passed/failed/skipped counts (pytest's final log line) and `gh run download <id> -n reports` → `jq -S '.files | keys' coverage.json > /tmp/t21-v4-files.json`. Record artifact `kayghd-tested-*`: `jq .preimage.selection` = `"full"`.
- [ ] **V1 recording.** `gh workflow run test.yml -R KayGHD/marginalia --ref ci/testmon-pilot`. Expect: `test` green, no `TestmonException`; summary `testmon: recording run, whole suite; line coverage only, coverage floor not enforced`; log `testmon: selection deactivated`; the pytest command line contains `--cov-config=` ending `_temp/kayghd-testmon/coverage.toml` and `--cov-fail-under=0`; counts equal V4's; `coverage.json` `meta.branch_coverage == false` and `diff /tmp/t21-v4-files.json <(jq -S '.files | keys' coverage.json)` empty (a difference: stop and debug); outputs line `testmon-selected=false testmon-line-coverage=true`; `coverage-gates` skipped; `gh api repos/KayGHD/marginalia/actions/caches --jq '.actions_caches[] | select(.key|startswith("kayghd-testmon-"))'` lists one entry on `refs/heads/ci/testmon-pilot` dated today; record `size_in_bytes`. `Locate this workflow's commit` logs `shared scripts: KayGHD/KayGHD@<40 hex>` (a failure: stop, spec §7 row 8).
- [ ] **V2 selecting PR.** Branch `ci/testmon-pilot-select`: pick, from V1's `coverage.json`, a module under `src/marginalia/` outside the data paths and a line inside a function body (not a `def`, decorator or module-level line) that V1 lists in `executed_lines`; change it behaviour-neutrally; draft PR. Expect: `test` green, no `TestmonException`; summary `testmon: selected run, record from <V1 date> (0 days old); line coverage only, coverage floor not enforced`; passed count below V1's; `meta.branch_coverage == false` and the edited line in that module's `executed_lines`; outputs line `testmon-selected=true testmon-line-coverage=true`; `coverage-gates` skipped; record artifact `.preimage.selection` = `"partial"`; job time recorded beside V1's.
- [ ] **V3 data-path PR.** Branch `ci/testmon-pilot-data`: a byte-neutral change to one `tests/fixtures/` file whose tests pass locally with it; draft PR. Expect: summary `testmon: whole suite — tests/fixtures/<file> matches testmon data path tests/fixtures/*`; counts equal V4's; `meta.branch_coverage == true`; outputs line `testmon-selected=false testmon-line-coverage=false`; `coverage-gates` ran and green; record `.preimage.selection` = `"full"`.
- [ ] **Cleanup:** close the draft PRs, delete the four branches, `gh cache delete <key> -R KayGHD/marginalia`. Record V1 size and V1/V2 times in the PR description.

### Task 6: Review and merge — orchestrator

No effort figure. Depends on Tasks 7-8c and Task 5's verification.

- [ ] The orchestrator runs `kayghd:orchestrate-issue` steps 10-12: simplify, code review of `git diff origin/main...HEAD`, `kayghd:verify-change`, then the no-CI merge with `local_gates` (`bash tests/run.sh`, actionlint).

Verification: the review summary is a PR comment; every Critical/Important finding is fixed (commit named) or rebutted with evidence in a PR comment. This repo has no CI (only `workflow_call` workflows, `required_checks: []`): the orchestrator merges under kayghd:orchestrate-issue's "No CI" path with `local_gates`; `kayghd:pr-checks-watch` does not apply.


## Review triage

Round 1 (`plan-review-r1/triage.jsonl`, reviewed at `3676099`; p1..p6 = kept rows in order; rulings in `plan-review-r1/design-rulings.md`):

- p1: applied — Task 3 item 2: the conjunct test accepts an `if` that is exactly `inputs.testmon` (Testmon decide), contains `inputs.testmon &&`, or is the plan-step form.
- p2: applied — Task 1 Step 1: P10 and P10b assert every compared `prefix` matches `^kayghd-testmon-v1-Linux-X64-[0-9a-f]{16}-$` before the equality compare.
- p3: applied — Task 4 Step 7: second uncommitted probe deletes the `read -ra tm_args` line and expects a `(3)` line naming `pytest` key `'run'`.
- p4: applied — Task 3 item 3 and Task 4 Step 3: a third exact replacement rewords the floor comment (`python-test.yml:338-339`) to the contract; spec §4.7 item 3 amended and its triage line added.
- p5: applied — spec §4.9: `pytest` has no §4.2 `if`; its `if` is #20's guard as #20 sets it; spec triage line added.
- p6: applied — Task 6 is the orchestrator's `kayghd:orchestrate-issue` steps 10-12 with the no-CI merge; `pr-checks-watch` and "merging is the user's call" dropped.

Amendment (orchestrator plan-amend brief; spec at `f334edb`, after spec reviews r3 and r4):

- a1: applied — the re-merge note became Task 7 (merge `origin/main`, §4.9 resolution, allowances ported into `check-skip-additive.sh`, `selection` wired into #20's record per §4.6 with R2-R5).
- a2: applied — Task 8 split into 8a (`line-coverage-config.py`, C1-C12), 8b (`decide`: config, `line-coverage`, record fail-loud, select fallback; D-cases, S2) and 8c (outputs, §4.1 `testmon` description, floor comment, additive allowance, README).
- a3: applied — Task 5 rewritten to §5.3: rebuilt scratch branch, V4 first as the baseline, the `testmon-outputs` job, V1 file-set equality, V2/V3 assertions, `partial`/`full` record checks.
- round4-N1: applied — Global Constraints and Task 8a: `.replace("\x7f", "\\u007f")`; C4 carries a DEL-bearing string.
- round4-N2: applied — Global Constraints pins the §4.1 `testmon` description; Task 8c edits it in the workflow and in `check-skip-additive.sh`, with a negative probe.
- round4-N3: applied — Task 5 V2 picks a line inside a function body from V1's `executed_lines`.
- Tasks 1-4: marked done with their commits; bodies kept unchanged as the record.

Plan review r3 (`plan-review-r3/triage.jsonl`, reviewed at `78bf28b`):

- round3-pr3-1: applied — Task 7 Step 9: `PINNED_NAME` pins python-test.yml `Upload the tested record` `with.name` to `steps.tested-record`; added to the RED expectation; the "common mapping" claim replaced by the `common()` comparison with python-test.yml.
- round3-pr3-2: applied — Task 7 Step 7: R5 calls `run_capture bash "$SCRIPT" record` directly, not `make_record`.
- round3-pr3-3: applied — Task 8a Step 1: C13, `tox.ini` with `[coverage:report]` refused, naming `tox.ini`, no out file.

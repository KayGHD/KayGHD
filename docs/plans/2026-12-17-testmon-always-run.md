---
Spec: docs/specs/2026-12-17-testmon-always-run.md
Status: Ready to execute
Effort: about 1.5 days (Tasks 1-4); Task 5 and the caller verification are the orchestrator's and excluded
Dependencies: #21 merged as a8bf8ad (this branch's base). The caller verification needs this branch pushed to KayGHD/KayGHD and a marginalia scratch branch (spec §5.4).
Last revised: 2026-12-17 (plan review r1: p1-p7 applied)
Skeleton:
  - "Task 1: testmon.sh plan validates and resolves testmon-always-run; tests A1-A12, P9 change"
  - "Task 2: testmon.sh decide emits always-run-args / always-run-paths and the second summary line; tests E1-E5, D6d change"
  - "Task 3: new testmon-passes.sh (two passes, exit rule, signal forward); new tests/test_testmon_passes.sh R1-R10, R5b, R9b"
  - "Task 4: python-test.yml input and wiring; check-skip-additive.sh allow-list; S3 and GPU-path P4; README"
  - "Task 5 (orchestrator): local gates, code review, then open the PR"
  - "Caller verification (orchestrator, after review): spec §5.4 W0-W4"
---

# testmon always-run paths Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `python-test.yml` gains the input `testmon-always-run`: on a testmon selected run the listed test files are left out of the selection (`--ignore`) and run in a second pytest pass without testmon; every other run, and every caller without the input, is unchanged.

**Architecture:** `testmon.sh plan` validates the input and resolves it to tracked test files (`always-run`); `testmon.sh decide` turns that into pass-1 `--ignore` words plus `always-run-args` / `always-run-paths`, non-empty only on a selected run. A new script, `.github/scripts/testmon-passes.sh`, runs both passes and owns the exit rule and signal forwarding; the `pytest` step calls it only when `ALWAYS_RUN_PATHS` is non-empty, so the no-input argv is today's.

**Tech Stack:** bash 5, git, GNU coreutils `env --default-signal`, PyYAML 6.0.2 via `uvx` (tests), actionlint-py 1.7.12.25.

**Spec:** `docs/specs/2026-12-17-testmon-always-run.md` at `d4cd16a` (Plan-ready; review r1 and r2 applied). Rulings: `~/.local/state/kayghd-orchestration/KayGHD/24/design-rulings.md`; nothing there is re-opened here.

## Global Constraints

- Published surface (callers pin `@v2`): a caller without `testmon-always-run` sees exactly today's argv, steps, outputs and summary. S1, S2, D1-D9b, P1-P12 keep passing unchanged except the two spec-named count changes (P9: 5 output lines; D6d: 6 output lines).
- Error strings verbatim (spec §4.3, §4.5): `::error::testmon-always-run is set but testmon is not true`; `::error::testmon-always-run: cannot list tracked files (<git's message>)`; `::error::testmon-always-run: <L> matches no tracked test file (test_*.py or *_test.py)`; `::error::testmon-always-run: <F> contains whitespace`; `::error::testmon-always-run: <F> starts with -`; `::error::usage: testmon-passes.sh <n> <n coverage words> <pytest args...>`; `::error::testmon-always-run: the always-run pass collected no tests; its files hold no test that the caller's -m and -k select`.
- Log lines verbatim (spec §4.5): `testmon: pass 1 selected no tests; the always-run pass decides`; `testmon: pass <k>: .venv/bin/pytest <words>` (each word through `printf %q`); `testmon: pass 1 exit <a>, pass 2 exit <b>` (raw statuses).
- Summary line verbatim (spec §4.4): `testmon: always-run, outside the selection and without testmon (<n> file(s)): <f1>, <f2>, …` (files joined by `, `).
- Output names: plan `always-run` (fifth line of its one append, every mode); decide `always-run-args`, `always-run-paths` (lines 5-6 of its one append, every row). Every value one line, files joined by one space, in `git ls-files` order, each once.
- Test-file rule: basename `test_*.py` or `*_test.py`; line `L` matches file `F` when `[[ $F == $L ]] || [[ $F == $L/* ]]` (RHS unquoted, `*` crosses `/`), `L` trimmed with `trim` and one trailing `/` removed.
- `<cfg>` is the existing `--cov-config=$RUNNER_TEMP/kayghd-testmon/coverage.toml --cov-fail-under=0` (`cfg_args` in `decide`).
- Comments: contract only; no issue/PR numbers, spec-§ labels or dates in script headers, workflow comments or test comments (`~/.claude/reference/docstring-hygiene.md`).
- Lint gate: `uvx --from actionlint-py==1.7.12.25 actionlint`, exit 0, no new ignore. Implementers run their task's focused files; the controller runs `bash tests/run.sh` (expected from Task 3 on: `tests/run.sh: all 10 file(s) passed`) and actionlint between tasks.
- Commit format: `feat(testmon): <summary> (#24)`; stage by path; no push by implementers.

## Review Focus

1. **A directory line without a trailing slash** (`tests/arch`): it must resolve like `tests/arch/`, through the `$L/*` arm. Test A2b, Task 1.
2. **CRLF line endings in the input** (a caller's YAML edited on Windows): `trim` must strip the `\r`, or every line is refused as unmatched. Test A2c, Task 1.
3. **A non-ASCII path** (`tests/ä/test_x.py`): the NUL-delimited read of `ls-files -z` must keep it unquoted in `always-run`, as P12 does for data paths (`-z` never quotes; `core.quotePath=false` is belt-and-braces). Test A12, Task 1.
4. **Both passes exit 5**: pass 1's 5 becomes 0, so the job fails on pass 2's 5 with the always-run error, not on pass 1. Test R5b, Task 3.
5. **The GPU-lock path with always-run files**: the queued `sh -c '…; exec "$@"'` must exec the script, and both passes must run under the queue. Test P4 in `tests/test_gpu_lock_inputs.sh`, Task 4.

---

### Task 1: `testmon.sh plan` validates and resolves the input (implements §4.3; tests §5.1 A1-A11, P9)

Difficulty: subtle (NUL-delimited git output, unquoted globs, `die` must not run inside `$(...)`). Effort: 0.4 d.

**Files:**
- Modify: `.github/scripts/testmon.sh` (`plan`, header comment `:6-12`)
- Test: `tests/test_testmon.sh` (new cases after P12, P9 edited at `:248-249`)

**Interfaces:**
- Consumes: existing helpers `run_plan`, `mk_pr_repo`, `add_file`, `mk_venv_stub`, `git_isolated`, `out_value`, `assert_*`.
- Produces: `plan` reads env `ALWAYS_RUN` (default empty) and writes `always-run=<files>` as the fifth line of its one append. Task 4 wires `ALWAYS_RUN: ${{ inputs.testmon-always-run }}` and reads `steps.testmon-plan.outputs.always-run`.

- [ ] **Step 1: Write the failing tests** — A1-A11 exactly as the spec §5.1 plan table, plus the Review Focus cases. Tree for A2/A2b/A2c/A3/A4/A5/A9: create the six A2 files with `add_file` before `mk_pr_repo sh -c 'echo "x = 2" >src/m.py'` (the base commit takes what cwd holds). Each refusal also asserts `$GITHUB_OUTPUT` is empty.
  - A2b: A2's tree, `ALWAYS_RUN=tests/arch` → `always-run=tests/arch/test_g.py`.
  - A2c: A2's tree, `ALWAYS_RUN=$'tests/test_identity.py\r\ntests/arch/\r\n'` → `always-run=tests/arch/test_g.py tests/test_identity.py` (git order, not line order).
  - A6: create `tests/test_new.py` after `mk_pr_repo`, so it is untracked.
  - A7: track `tests/test_a b.py` (a test-file basename, so it reaches the whitespace check after the unmatched-line check) and set `ALWAYS_RUN='tests/test_a b.py'` → exit 1, `contains whitespace`.
  - A8: create the file as `mkdir -p ./-x && : >./-x/test_y.py` before `mk_pr_repo` (`add_file` would pass `-x` to `mkdir` as an option).
  - A9: two runs, `GITHUB_EVENT_NAME=push` (`mode=full`) and `schedule` (`mode=record`), each `always-run` as A2.
  - A10 / A11: non-git sandbox, `GITHUB_EVENT_NAME=schedule` (as P3).
  - A12: tracked `tests/ä/test_x.py`, `ALWAYS_RUN='tests/ä/*'` → `always-run=tests/ä/test_x.py`.
  - P9: `assert_eq 5` output lines; the stray-line regex becomes `^(mode|reason|prefix|key|always-run)=`.

- [ ] **Step 2: Run to verify it fails**

Run: `bash tests/test_testmon.sh`
Expected: exit 1; `FAIL:` lines for A1-A12 and P9 only (A10 fails on the missing `always-run=` line, P9 on `expected [5], got [4]`); every P and D case still passes.

- [ ] **Step 3: Implement in `plan`** — the refusal right after the `DATA_PATHS` refusal (spec §4.3 step 1); after the import check, a function `resolve_always_run` that sets a global `always_run` (never call it in `$(...)`: `die` must exit the script and its `::error::` must reach stdout). Skip git entirely when no line of `ALWAYS_RUN` is non-blank. Else run `git -c core.quotePath=false ls-files -z` with stdout to a `mktemp` file and stderr captured, read with `mapfile -d ''`; on failure `die` with `one_line` of git's stderr. Then steps 4-8 of spec §4.3 in order: unmatched lines (first one, in input order) before the whitespace and leading-`-` checks on matched files. Append `always-run=%s` to the existing `printf`. Header: name `ALWAYS_RUN`, the `always-run` output and the new refusal.

- [ ] **Step 4: Run to verify it passes**

Run: `bash tests/test_testmon.sh`
Expected: `test_testmon.sh: ok`, exit 0.

- [ ] **Step 5: Commit**

```bash
git add .github/scripts/testmon.sh tests/test_testmon.sh
git commit -m "feat(testmon): plan resolves testmon-always-run to tracked test files (#24)"
```

### Task 2: `testmon.sh decide` emits the always-run arguments (implements §4.4; tests §5.1 E1-E5, D6d)

Difficulty: routine. Effort: 0.35 d. Depends on Task 1 (same files; commit after it).

**Files:**
- Modify: `.github/scripts/testmon.sh` (`emit` `:140-146`, `whole_suite`, `decide` record and selected rows, header `:14-23`)
- Test: `tests/test_testmon.sh` (new E cases after D9b; D6d at `:476`)

**Interfaces:**
- Consumes: `run_decide`, `decide_ws`, `assert_decision`, `cfg_args`, `DPFX`, `LC_NOTE`.
- Produces: `decide` reads env `ALWAYS_RUN_FILES` (space-separated, default empty) and writes `always-run-args` and `always-run-paths` after `pytest-args`. `emit SELECTED SELECTION LINECOV ARGS AR_ARGS AR_PATHS SUMMARY`. Task 3's script and Task 4's step consume `pytest-args`, `always-run-args`, `always-run-paths` as env `TESTMON_ARGS`, `ALWAYS_RUN_ARGS`, `ALWAYS_RUN_PATHS`.

- [ ] **Step 1: Write the failing tests** — E1-E5 exactly as the spec §5.1 decide table, each in `decide_ws touch .testmondata` with `"MATCHED=${DPFX}20261208-1-1"` and `"ALWAYS_RUN_FILES=tests/a_test.py tests/test_b.py"` unless the row says otherwise. E1 asserts the summary file equals `$'testmon: selected run, record from 20261208 (8 days old); '"$LC_NOTE"$'\ntestmon: always-run, outside the selection and without testmon (2 file(s)): tests/a_test.py, tests/test_b.py'` and `wc -l` of `$GITHUB_OUTPUT` is 6. E3 uses D1's expectations, E4 D2's and D5's; each of E3-E5 asserts both new outputs present and empty (`wc -l` of `$GITHUB_OUTPUT` is 6, and `grep -cxE 'always-run-(args|paths)=' "$GITHUB_OUTPUT"` is 2) and one summary line, so each fails before the change (`out_value` of a missing key is empty). D6d: `assert_eq 6` output lines.

- [ ] **Step 2: Run to verify it fails**

Run: `bash tests/test_testmon.sh`
Expected: exit 1; `FAIL:` lines for E1-E5 and D6d only.

- [ ] **Step 3: Implement** — every non-selected row passes two empty values. In the selected row, when `ALWAYS_RUN_FILES` has words (`read -ra`): `pytest-args` gains ` --ignore=<f>` per file after `--testmon-forceselect$cfg_args`; `always-run-args` is `--no-testmon` plus ` --cov-append$cfg_args` when `linecov=true`; `always-run-paths` is the files joined by one space; after `emit`, append the second summary line. With no words, the selected row is today's plus two empty outputs.

- [ ] **Step 4: Run to verify it passes**

Run: `bash tests/test_testmon.sh`
Expected: `test_testmon.sh: ok`.

- [ ] **Step 5: Commit**

```bash
git add .github/scripts/testmon.sh tests/test_testmon.sh
git commit -m "feat(testmon): decide splits a selected run into selection and always-run (#24)"
```

### Task 3: `testmon-passes.sh` runs the two passes (implements §4.5; tests §5.2)

Difficulty: subtle (background launch, `set -e` with `wait`, trap exit codes, signal-ignored-on-entry). Effort: 0.5 d. Independent of Tasks 1-2 (env contract only).

**Files:**
- Create: `.github/scripts/testmon-passes.sh`, `tests/test_testmon_passes.sh`

**Interfaces:**
- Produces: `testmon-passes.sh <n> <coverage word 1> … <coverage word n> <caller pytest-args…>`; env `TESTMON_ARGS`, `ALWAYS_RUN_ARGS`, `ALWAYS_RUN_PATHS`, each read as `${VAR:-}` and split with `read -ra`; run from the workspace root; calls `.venv/bin/pytest`. Task 4's step calls it as `bash .kayghd-ci/.github/scripts/testmon-passes.sh "${#cov_args[@]}" "${cov_args[@]}" <caller words>`.
- Test helpers (in the new file): `mk_pytest_stub` and `run_passes [VAR=VAL...] [-- ARG...]` (env overrides before `--`, argv after it; no `--` means the common argv below). `SCRIPT=$REPO_DIR/.github/scripts/testmon-passes.sh`.

- [ ] **Step 1: Write the failing tests** — R1-R10 and R9b exactly as the spec §5.2 table, sourced on `tests/lib.sh`, ending with `finish`. Common env and argv from §5.2 (`3 --cov --cov-report=json:coverage.json --cov-report=term-missing:skip-covered -m 'not slow' -rA`). The stub at `ws/.venv/bin/pytest` (bash): its call number `k` is the line count of `$SANDBOX/calls` plus 1; it appends `printf '[%s]' "$@"` and a newline to `$SANDBOX/calls`; with `FAKE_STDIN=1` it appends stdin to `$SANDBOX/stdin` (append: pass 2 reads an empty stdin); with `FAKE_SLEEP=1` it sets its TERM trap (touch `$SANDBOX/got-term`, kill its sleep, exit 143) before writing `$$` to `$SANDBOX/pid`, then `sleep 30 & wait`; it exits `FAKE_RC_<k>` (default 0). Extra cases:
  - R5b (Review Focus 4): `FAKE_RC_1=5 FAKE_RC_2=5` → exit 5; output has `pass 1 selected no tests`, the always-run `::error::` line and `testmon: pass 1 exit 5, pass 2 exit 5`.
  - R8 also: argv `-1 -rA` → usage error, no `calls` file.
  - R9 / R9b: launch in the background with output to a file, poll for `$SANDBOX/pid` (at most 10 s in 0.1 s steps, `fail` on timeout), send the signal, `wait` for the script's status.
  - R10: stdin from `<<<hello` with `FAKE_STDIN=1` (same bytes as `echo hello |`, keeps `$RC` in this shell).

- [ ] **Step 2: Run to verify it fails**

Run: `bash tests/test_testmon_passes.sh`
Expected: exit 1, `FAIL:` lines for every case (the script does not exist), ending `test_testmon_passes.sh: N failure(s)`. R9/R9b fail on the pid-file timeout, not by hanging.

- [ ] **Step 3: Implement `.github/scripts/testmon-passes.sh`** — `set -euo pipefail`; header comment states the §4.5 contract (argv, env, exit rule, signals); `pid=` initialised, then traps set, both before the first launch (so a signal before the first `pid=$!` does not trip `set -u`): a handler taking the exit code sends TERM to the running pass (`kill -TERM "$pid" 2>/dev/null || true`), `wait "$pid" || true`, then `exit` 143 (TERM) or 130 (INT). Usage check: `<n>` matches `^[0-9]+$`, at least `n` words follow, `ALWAYS_RUN_PATHS` non-empty. A pass function: log `testmon: pass <k>: .venv/bin/pytest` plus ` %q` per word, launch `env --default-signal=INT,QUIT .venv/bin/pytest <words> 0<&0 &`, `pid=$!`, `rc=0; wait "$pid" || rc=$?`. Word order per §4.5 steps 2-3 (paths last). Then the exit rule of §4.5 step 4.

- [ ] **Step 4: Run to verify it passes**

Run: `bash tests/test_testmon_passes.sh`
Expected: `test_testmon_passes.sh: ok`, exit 0, in a few seconds (R9/R9b end on the signal, not on the stub's 30 s sleep).

- [ ] **Step 5: Commit**

```bash
git add .github/scripts/testmon-passes.sh tests/test_testmon_passes.sh
git commit -m "feat(testmon): testmon-passes.sh runs the selection, then the always-run files (#24)"
```

### Task 4: Wire the input into python-test.yml (implements §4.1, §4.2, §4.6, §4.7; tests §5.1 S3, §5.3)

Difficulty: routine (exact text in two places that must agree). Effort: 0.25 d. Depends on Tasks 1-3.

**Files:**
- Modify: `.github/workflows/python-test.yml` (inputs after `testmon-data-paths` `:118-125`; `if`s `:203`, `:215`; `Testmon plan` `:423-432`; `Testmon decide` `:443-452`; `pytest` `:454-549`)
- Modify: `tests/check-skip-additive.sh` (header `:2-27`, `LOCATE_IF`, `TEST_SHARED_IF`, `TESTMON_INPUTS`, `TESTMON_PRE_PYTEST`, `PYTEST_ENV_ADDED`, `PYTEST_RUN_EDITS`)
- Modify: `README.md` (`### pytest-testmon selection`, `:137-170`)
- Test: `tests/test_testmon.sh` (`run_pytest_step`, S3), `tests/test_gpu_lock_inputs.sh` (P4)

**Interfaces:**
- Consumes: plan output `always-run`; decide outputs `pytest-args`, `always-run-args`, `always-run-paths`; `testmon-passes.sh` argv contract (Task 3).
- Produces: workflow input `testmon-always-run` (string, `''`); step env `ALWAYS_RUN`, `ALWAYS_RUN_FILES`, `ALWAYS_RUN_ARGS`, `ALWAYS_RUN_PATHS`; `pytest_cmd` in the `pytest` run.

The `pytest` run block, inserted right before `if [[ "$GPU_LOCK" != true ]]; then` at the run's own indentation (the comment is fixed here as two lines; workflow and check carry the same text):

```bash
# With testmon-always-run on a selected run, testmon-passes.sh runs the
# selection, then the always-run files without testmon.
pytest_cmd=(.venv/bin/pytest "${cov_args[@]}" "${tm_args[@]}")
if [[ -n "$ALWAYS_RUN_PATHS" ]]; then
  pytest_cmd=(bash .kayghd-ci/.github/scripts/testmon-passes.sh "${#cov_args[@]}" "${cov_args[@]}")
fi
```

- [ ] **Step 1: Write the failing tests**
  - `tests/test_testmon.sh`: `run_pytest_step TESTMON_ARGS [ALWAYS_RUN_ARGS ALWAYS_RUN_PATHS]` passes the two extra env vars (default empty); the sandbox gets `.kayghd-ci/.github/scripts` as a symlink to `$REPO_DIR/.github/scripts`; the stub appends `printf '[%s]' "$@"` plus a newline per call (`>>`). S1, S2 expectations unchanged (one line). S3 exactly as spec §5.1: `pytest-args.log` is the two lines given there.
  - `tests/test_gpu_lock_inputs.sh` P4 (Review Focus 5): `mk_pytest_fixture`, the same symlink under `ws`, `run_pytest_step GPU_LOCK=true VRAM_MB= 'TESTMON_ARGS=--testmon-forceselect --ignore=tests/test_g.py' ALWAYS_RUN_ARGS=--no-testmon ALWAYS_RUN_PATHS=tests/test_g.py` → exit 0; `assert_call_line` for `pytest --testmon-forceselect --ignore=tests/test_g.py` and `pytest --no-testmon tests/test_g.py`; the queue argv is `$UNSIZED_ARGV`.
  - `tests/check-skip-additive.sh` (spec §4.6, exactly): `TESTMON_INPUTS` gains `testmon-always-run` with the §4.1 mapping verbatim; `LOCATE_IF` and `TEST_SHARED_IF` gain ` || inputs.testmon-always-run != ''` right after `inputs.testmon-data-paths != ''`; `TESTMON_PRE_PYTEST`: `Testmon plan`'s `if` is `${{ inputs.testmon || inputs.testmon-data-paths != '' || inputs.testmon-always-run != '' }}` and its env gains `ALWAYS_RUN: ${{ inputs.testmon-always-run }}`, `Testmon decide`'s env gains `ALWAYS_RUN_FILES: ${{ steps.testmon-plan.outputs.always-run }}`; `PYTEST_ENV_ADDED` gains `ALWAYS_RUN_ARGS: ${{ steps.testmon-decide.outputs.always-run-args }}` and `ALWAYS_RUN_PATHS: ${{ steps.testmon-decide.outputs.always-run-paths }}`; `PYTEST_RUN_EDITS` is the three edits below; the header's assertion list names the new input, the widened `if`s, the env additions and the `pytest_cmd` edit, and its closing sentence stops saying the next change rebaselines `BASELINE` (a testmon change grows the allow-list against the same baseline).

```python
PYTEST_RUN_EDITS = (
    ("cov_args=()\n", 'cov_args=()\nread -ra tm_args <<<"$TESTMON_ARGS"\n', 1),
    (
        '.venv/bin/pytest "${cov_args[@]}" ${{ inputs.pytest-args }}',
        '"${pytest_cmd[@]}" ${{ inputs.pytest-args }}',
        2,
    ),
    ('if [[ "$GPU_LOCK" != true ]]; then', PYTEST_CMD_BLOCK + 'if [[ "$GPU_LOCK" != true ]]; then', 1),
)
```

`PYTEST_CMD_BLOCK` is the block above, one `\n`-terminated string at column 0 (a run's text is dedented). The floor-comment edit is unchanged.

- [ ] **Step 2: Run to verify they fail**

Run: `bash tests/test_testmon.sh; bash tests/test_gpu_lock_inputs.sh; bash tests/check-skip-additive.sh`
Expected: S3 fails (one call, `[--testmon-forceselect][--ignore=tests/test_g.py][-m][not slow][-rA]` only), S1/S2 pass; P4 fails (no `pytest --no-testmon tests/test_g.py` line); the additive check fails with `python-test.yml: (1) input 'testmon-always-run' missing` and `(2)` lines for the two `if`s, both testmon steps and `pytest`.

- [ ] **Step 3: Edit `.github/workflows/python-test.yml`** — spec §4.1 input verbatim after `testmon-data-paths`; spec §4.2 steps 1-4: the two `if`s, `Testmon plan`'s `if` and `ALWAYS_RUN` env, `Testmon decide`'s `ALWAYS_RUN_FILES` env, the `pytest` env pair, the block above, and both invocations to `"${pytest_cmd[@]}" ${{ inputs.pytest-args }}` (the GPU one keeps its ` 0<&0 &`). The comment above `Testmon plan` also names the new refusals (`testmon-always-run` without testmon; a line that matches no tracked test file, or a resolved path with whitespace or a leading `-`). No other line changes.

- [ ] **Step 4: Run to verify they pass, then the negative probe**

Run: `bash tests/test_testmon.sh && bash tests/test_gpu_lock_inputs.sh && bash tests/check-skip-additive.sh && bash tests/check-shared-steps.sh`
Expected: four `: ok` lines (`check-shared-steps.sh` unchanged).
Probe (not committed): delete ` || inputs.testmon-always-run != ''` from `Testmon plan`'s `if`, run `bash tests/check-skip-additive.sh` → exit 1 with a `python-test.yml: (2)` line naming `Testmon plan`; restore the line and re-run → `ok`. Report the probe's failure line.

- [ ] **Step 5: README** — in `### pytest-testmon selection`, exactly the spec §4.7 items: the `testmon-always-run` (input) row after `testmon-data-paths` (string, `''`, the §4.1 description plus the two "fails the job" sentences); the Select bullet addition; the caller-contract lines (options-only `pytest-args`, the file-name patterns, pass 2 takes `pytest-args` whole, editing the list leaves no matching record); the runner-contract text appended to the line at `:162` (`git` lists tracked files on every event; `env --default-signal`, GNU coreutils 8.31 or later); and `:139` "sets neither input below" → "sets none of the inputs below".

- [ ] **Step 6: Lint**

Run: `uvx --from actionlint-py==1.7.12.25 actionlint`
Expected: exit 0, no output.

- [ ] **Step 7: Commit**

```bash
git add .github/workflows/python-test.yml tests/check-skip-additive.sh tests/test_testmon.sh tests/test_gpu_lock_inputs.sh README.md
git commit -m "feat(python-test): testmon-always-run input runs unselectable tests (#24)"
```

### Task 5 (orchestrator): open the PR, then review it

Not an implementer task; no failing-test or implementation steps; no day estimate.

This repo has no CI (profile `required_checks: []`), so the gates are local and the review comes before the PR.

1. Run the local gates: `uvx --from actionlint-py==1.7.12.25 actionlint` (exit 0) and `bash tests/run.sh` (`tests/run.sh: all 10 file(s) passed`).
2. Review with `superpowers:requesting-code-review` over `git diff origin/main...HEAD`.
3. Take the findings through `superpowers:receiving-code-review`: fix confirmed ones on the branch (re-run the affected focused tests and both gates), push back with evidence otherwise.
4. Run `/superpowers:finishing-a-development-branch`, option 2 "Push and create a Pull Request", with a body that closes #24 and names the local gates run. No `kayghd:pr-checks-watch`.

Verification: both gates pass on the PR head; every Critical/Important finding is fixed (commit named) or answered with evidence; the PR body names the gates. Merging and moving the `v2` tag are out of scope here.

## Caller verification (orchestrator, after review)

Not implementer work. After Task 5, with this branch pushed, the orchestrator runs spec §5.4 as written: the scratch branch `ci/testmon-always-run-pilot` in `KayGHD/marginalia` (never merged; `ci/506-testmon-selection` untouched), `penstock:gpu-run-serialization` loaded first, then stages W0 (baseline ids), W1 (record), W2 (selected PR: both `testmon: pass <k>:` lines, always-run ids once, `meta.branch_coverage == false`, pass 2 wall time), W3 (positive control: exactly `testmon: pass 1 exit 0, pass 2 exit 1`, else inconclusive) and W4 (data-path PR: one invocation, no `--ignore`). Then close the PRs and delete the branches and the scratch cache entry. marginalia#506 adoption is out of scope.

## Spec coverage

| Spec item | Task |
|---|---|
| §4.1 input | 4 |
| §4.2 steps 1-4, comment, no new step | 4 |
| §4.3 steps 1-8, fifth plan output, every event | 1 |
| §4.4 table, summary line, empty outputs elsewhere | 2 |
| §4.5 steps 1-6, header | 3 |
| §4.6 additive allow-list, header | 4 |
| §4.7 README | 4 |
| §5.1 A1-A11, P9 / E1-E5, D6d / S1-S3 | 1 / 2 / 4 |
| §5.2 R1-R10, R9b | 3 |
| §5.3 static checks, negative probe, `run.sh` count 10 | 4, controller |
| §5.4 W0-W4 | Caller verification |

## Review triage

Plan review r1 (`plan-review-r1/triage.jsonl`; p1..p7 = kept rows in order, all FIX-NOW):

- p1: applied — Task 1 Step 1 A7 bullet tracks `tests/test_a b.py`; spec §5.1 A7 row and spec `## Review triage` updated.
- p2: applied — Task 2 Step 1: E3-E5 assert both new output lines present (`wc -l` 6, `grep -cxE` 2), so they fail red.
- p3: applied — Task 5 reworded to the no-CI path: local gates, `superpowers:requesting-code-review` / `receiving-code-review`, then the PR naming the gates; no `kayghd:pr-checks-watch`.
- p4: applied — Task 4 Step 3: the comment above `Testmon plan` names the new refusals.
- p5: applied — Task 4 Step 1: `check-skip-additive.sh` header's closing sentence stops promising a rebaseline.
- p6: applied — Review Focus 3: A12 pins the NUL-delimited read; `core.quotePath=false` is belt-and-braces.
- p7: applied — Task 3 Step 3: `pid=` initialised before the traps.

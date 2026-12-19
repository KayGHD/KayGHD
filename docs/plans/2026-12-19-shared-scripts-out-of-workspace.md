---
Spec: docs/specs/2026-12-19-shared-scripts-out-of-workspace.md
Status: Ready to execute
Effort: about 1.25 days (Task 1 0.25 d, Task 2 0.25 d, Task 3 0.5 d; Task 4, the orchestrator-run live verification, 0.25 d), matching spec §8 phases 1-5
Dependencies: #22, #23, #26, #28, #30, #31 merged (`6e17316`, this branch's base); spec commits `60b4468`, `7b60b18`. External (Task 4 only): push access to KayGHD/flash-maxsim and KayGHD/tslp-tools for scratch draft PRs, closed unmerged.
Last revised: 2026-12-19 (plan review r1 triaged)
Skeleton:
  - "Task 1: tests/test_shared_scripts_move.sh (M1-M4 + Review Focus M5-M7); the move step in python-test.yml job test; MOVE_STEP pin in check-shared-steps.sh; MOVE in check-skip-additive.sh expect_python_test"
  - "Task 2: check-shared-steps.sh per-job MOVE rules (position, equality, if) and coverage-gates chain; the move step in rust-pyo3 rust/python, coverage-gates gate, python-lint lint (replacing the symlink step); check-skip-additive.sh rust/lint expectations, LINT_KEEP_OUT gone, header settled"
  - "Task 3: the three sandbox tests move to $RUNNER_TEMP/kayghd-ci; check-shared-steps.sh path predicate; check-skip-additive.sh relocated() and testmon mappings; the 28-path rewrite"
  - "Task 4 (orchestrator-run, not dispatched): live caller verification V1-V5 in flash-maxsim and tslp-tools"
---

# Keep the shared scripts out of the caller's workspace Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** no job of `python-test.yml`, `rust-pyo3.yml` (`rust`, `python`), `coverage-gates.yml` or `python-lint.yml` leaves any entry named `.kayghd-ci` in the caller's workspace; the scripts live at `$RUNNER_TEMP/kayghd-ci` and every call names them there.

**Architecture:** each job keeps its "Check out the shared scripts" step byte-identical (`path: .kayghd-ci`), and one new step, the same text in all five jobs, moves the checkout to `$RUNNER_TEMP/kayghd-ci` (`rm -rf` first, because `mv` onto a directory nests). Every script call becomes the literal quoted word `"$RUNNER_TEMP/kayghd-ci/.github/scripts/<file>"`. `check-shared-steps.sh` pins the step's text, position and `if`, and forbids `.kayghd-ci/` in any `run`; `check-skip-additive.sh` grows its allow-lists against `5bf399f`. The workflows run correctly only from Task 3's commit on: Tasks 1 and 2 add the move step while the script calls still name `.kayghd-ci/`, which the sandbox tests do not observe (they never run the move); the branch squash-merges and `v2` moves only after merge.

**Tech Stack:** GitHub Actions reusable workflows, bash 5, the repo's shell test suite (`tests/lib.sh`), `uvx --from pyyaml==6.0.2` (check scripts), `uvx --from actionlint-py==1.7.12.25 actionlint`.

**Spec:** `docs/specs/2026-12-19-shared-scripts-out-of-workspace.md` at `7b60b18` (Plan-ready). Rulings Q1-Q5: `~/.local/state/kayghd-orchestration/KayGHD/32/progress.md` `## Rulings`.

## Global Constraints

- Move step name, verbatim: `Move the shared scripts out of the workspace`. Its `run`, verbatim: `rm -rf "${RUNNER_TEMP:?}/kayghd-ci"\nmv .kayghd-ci "$RUNNER_TEMP/kayghd-ci"\n`. Its comment, verbatim (spec §4.2's three lines, above `- name:`): `# actions/checkout writes only under the workspace; the scripts move to the job's` / `# temp directory so no tree scan of the caller's workspace finds them. The rm comes` / `# first because mv onto an existing directory moves into it.`
- Its `if`, per job: python-test `test` = that job's checkout `if` verbatim (`python-test.yml:226`); python-lint `lint` = `${{ job.workflow_sha != '' && job.workflow_repository != '' }}`; rust-pyo3 `rust`, `python` and coverage-gates `gate` = no `if`.
- Position: immediately after "Check out the shared scripts" in each job.
- Script path form, verbatim: one double-quoted word `"$RUNNER_TEMP/kayghd-ci/.github/scripts/<file>"`; never `${{ runner.temp }}` in a `run`, never an exported variable. `path: .kayghd-ci` on every checkout stays.
- No input, output, job id, check name, `runs-on` or `on:` change. No change under `.github/scripts/`, to `README.md`, or to older specs/plans.
- `BASELINE=5bf399f` stays in `check-skip-additive.sh` (spec §4.5, ruling Q4).
- Docstring hygiene: no issue/PR numbers, SHAs, dates or spec-§ labels in workflow comments, test comments, test case labels or check-script text, except the `5bf399f` that check-skip-additive.sh's `BASELINE` and its header name (`~/.claude/reference/docstring-hygiene.md`).
- Tests: implementer tasks run only the test files they touch plus actionlint, as blocking calls. The orchestrator runs `bash tests/run.sh` after each task and expects `tests/run.sh: all 13 file(s) passed` from Task 1 on.
- actionlint: `uvx --from actionlint-py==1.7.12.25 actionlint` exits 0 with no `shellcheck` on `PATH`; with `shellcheck` on `PATH` it reports exactly the 9 SC2016 infos `6e17316` reports and none in a new or rewritten `run`.
- Probes P1-P8 run on a scratch copy, never committed: `rm -rf /tmp/probe32 && cp -a <worktree> /tmp/probe32`, edit `/tmp/probe32/.github/workflows/<file>`, run `bash /tmp/probe32/tests/<check>.sh`, then restore that file with `cp <worktree>/.github/workflows/<file> /tmp/probe32/.github/workflows/`.
- Commits: one per task on `fix/32-shared-scripts-out-of-workspace`, `<type>(<scope>): <summary>`, staged by path only, no push, ending with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus

1. **`$RUNNER_TEMP` containing a space** (a runner temp dir under a spaced path): the move must still land at `$RUNNER_TEMP/kayghd-ci`. Test M5 in Task 1.
2. **`RUNNER_TEMP` unset, not just empty**: `${RUNNER_TEMP:?}` must abort before `rm` runs, leaving the workspace copy. Test M6 in Task 1.
3. **A leftover symlink at `$RUNNER_TEMP/kayghd-ci`** pointing at another directory: the step must replace the link with a real directory and must not delete or write into the link's target. Test M7 in Task 1.
4. **The `pytest_cmd` array under a spaced `$RUNNER_TEMP`**: the script path must stay one array word, so the two-pass run still reaches `testmon-passes.sh`. Test S-space in Task 3.
5. **The coverage gate script path under a spaced `$RUNNER_TEMP`**: it must reach `uv` as one argv word. Case 1s in Task 3.

---

### Task 1: The move step in python-test.yml, and its sandbox test (implements spec §4.2, §5.1, MOVE_STEP of §4.4, item 2 of §4.5 for python-test; §8 phase 1)

Effort: 0.25 d. Critical path: Task 2 copies this step into four jobs.

**Files:**
- Create: `tests/test_shared_scripts_move.sh`
- Modify: `.github/workflows/python-test.yml` (new step after `:225-233`)
- Modify: `tests/check-shared-steps.sh` (header `:1-35`; new `MOVE`, `MOVE_STEP` next to `REPUBLISH_STEP` `:214-225`; check next to `:250-257`)
- Modify: `tests/check-skip-additive.sh` (`MOVE` constant; `expect_python_test` return `:376`)

**Interfaces:**
- Produces: python-test.yml job `test` step `Move the shared scripts out of the workspace` (Global Constraints text, `if` = the checkout's `:226` expression).
- Produces in `check-shared-steps.sh`: `MOVE = "Move the shared scripts out of the workspace"`; `MOVE_STEP = {"name": MOVE, "run": 'rm -rf "${RUNNER_TEMP:?}/kayghd-ci"\nmv .kayghd-ci "$RUNNER_TEMP/kayghd-ci"\n'}`; python-test's MOVE minus `if` must equal it, else `python-test.yml job 'test' step 'Move the shared scripts out of the workspace' differs from the contract: expected …, got …`. Task 2 reuses `MOVE`.
- Produces in `check-skip-additive.sh`: `MOVE` (same string); `expect_python_test` returns `head + new_steps((MOVE,) + NEW_DECISION) + body + new_steps((REPUBLISH,) + NEW_RECORD)`. Task 2 reuses `MOVE`.
- Test file shape: header comment in the `tests/*.sh` style (what step, extracted from where, run how); `extract_run "$WORKFLOW" "Move the shared scripts out of the workspace" "$MOVE_SH"` once; `mk_ws` writes `new` to `$SANDBOX/ws/.kayghd-ci/.github/scripts/x.sh`; `run_move ENV...` = `run_capture env "$@" bash --noprofile --norc -eo pipefail "$MOVE_SH"`; each case `setup_sandbox … teardown_sandbox`; ends with `finish`.

- [ ] **Step 1: Write the failing test** — `tests/test_shared_scripts_move.sh` with these cases (labels as below; `RT=$RUNNER_TEMP`):
  - M1 empty `RT`: `assert_eq 0 "$RC"`; `assert_eq new "$(cat "$RT/kayghd-ci/.github/scripts/x.sh")"`; `assert_eq "" "$(ls -A "$SANDBOX/ws")"`.
  - M2 `RT/kayghd-ci/.github/scripts/x.sh` reads `old`: rc 0; file reads `new`; `[[ ! -e "$RT/kayghd-ci/.kayghd-ci" ]]`; workspace empty.
  - M3 `RT/kayghd-ci` is a regular file: as M1.
  - M4 `run_move RUNNER_TEMP=`: `RC` ≠ 0; `assert_contains "$OUT" RUNNER_TEMP`; `[[ -f "$SANDBOX/ws/.kayghd-ci/.github/scripts/x.sh" ]]`.
  - M5 (Review Focus 1) `export RUNNER_TEMP="$SANDBOX/runner temp"; mkdir -p "$RUNNER_TEMP"`: as M1 under the spaced path.
  - M6 (Review Focus 2) `run_capture env -u RUNNER_TEMP bash --noprofile --norc -eo pipefail "$MOVE_SH"`: as M4.
  - M7 (Review Focus 3) `mkdir "$SANDBOX/elsewhere"; echo old >"$SANDBOX/elsewhere/x.sh"; ln -s "$SANDBOX/elsewhere" "$RT/kayghd-ci"`: rc 0; `[[ -d "$RT/kayghd-ci" && ! -L "$RT/kayghd-ci" ]]`; `x.sh` under it reads `new`; `"$SANDBOX/elsewhere/x.sh"` still reads `old`; workspace empty.
- Then add `MOVE`/`MOVE_STEP` and the contract check to `check-shared-steps.sh` (header: one sentence that python-test.yml `test` carries "Move the shared scripts out of the workspace", pinned key for key except `if`), and the `MOVE` insertion to `check-skip-additive.sh` `expect_python_test`.

- [ ] **Step 2: Run to verify it fails**

Run: `bash tests/test_shared_scripts_move.sh; echo rc=$?; bash tests/check-shared-steps.sh; echo rc=$?; bash tests/check-skip-additive.sh; echo rc=$?`
Expected: first `no step named 'Move the shared scripts out of the workspace'`, non-zero rc; second `python-test.yml job 'test' step 'Move …' differs from the contract` (got `None`) or the exactly-one line, rc 1; third a `steps are […], expected […]` line for python-test.yml job test, rc 1.

- [ ] **Step 3: Add the step to `.github/workflows/python-test.yml`** immediately after "Check out the shared scripts", with the Global Constraints comment, name, `if` and `run`. Script calls stay at `.kayghd-ci/…` until Task 3.

- [ ] **Step 4: Run to verify it passes, then probe P6**

Run: `bash tests/test_shared_scripts_move.sh; bash tests/check-shared-steps.sh; bash tests/check-skip-additive.sh; uvx --from actionlint-py==1.7.12.25 actionlint; echo rc=$?`
Expected: no failure lines from the move test, `check-shared-steps.sh: ok`, `check-skip-additive.sh: ok`, actionlint per Global Constraints. P6 (scratch copy): drop `:?` from python-test's MOVE `run` → `differs from the contract`.

- [ ] **Step 5: Commit**

```bash
git add tests/test_shared_scripts_move.sh .github/workflows/python-test.yml tests/check-shared-steps.sh tests/check-skip-additive.sh
git commit -m "fix(python-test): move the shared scripts out of the workspace after checkout" \
  -m "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

### Task 2: The move step in the other four jobs (implements spec §4.2, §4.4 per-job rules, §4.5 items 1-2; §8 phases 2-3)

Effort: 0.25 d. Depends on Task 1 (`MOVE`, `MOVE_STEP`, python-test's step).

**Files:**
- Modify: `.github/workflows/rust-pyo3.yml` (after `:132-139` and `:308-315`), `.github/workflows/coverage-gates.yml` (after `:92-99`), `.github/workflows/python-lint.yml` (`:77-85`: comment and "Keep the shared scripts out of the lint run" replaced by the move step)
- Modify: `tests/check-shared-steps.sh` (header; per-job loop; coverage-gates no-`if` loop `:327-332` and chain `:336`)
- Modify: `tests/check-skip-additive.sh` (header `:9-36`; `expect_rust_pyo3` `:395`; `expect_python_lint` `:388`; delete `LINT_KEEP_OUT` `:85-89`)

**Interfaces:**
- Consumes: `MOVE`, `MOVE_STEP` (Task 1).
- `check-shared-steps.sh`, for each of `python-test.yml` `test`, `rust-pyo3.yml` `rust` and `python`, `python-lint.yml` `lint`, `coverage-gates.yml` `gate` (`where = f"{file} job {job_id!r}"`), failure lines verbatim: `{where} has no step 'Move the shared scripts out of the workspace'` (0 copies) / `{where} must have exactly one step 'Move …'` (>1); `{where} step 'Move …' must come immediately after 'Check out the shared scripts'` (index ≠ checkout index + 1); `{where} step 'Move …' differs from the contract: expected …, got …` (minus `if`, compared to `MOVE_STEP`); `{where} step 'Move …' if must equal its 'Check out the shared scripts' if` (both absent or equal strings).
- coverage-gates: the no-`if` loop covers `SHARED + (MOVE,)`; `chain = [SHARED[0], SHARED[1], MOVE, DOWNLOAD_REPORTS, GATES]`.
- `check-skip-additive.sh`: `expect_rust_pyo3` returns `head + new_steps((MOVE,) + NEW_DECISION) + guard_all(rest) + new_steps(NEW_RECORD)`; `expect_python_lint` uses `head += new_steps((MOVE,))` where it appended `LINT_KEEP_OUT`; `LINT_SHARED_IF` stays.
- Header `:33-36` becomes exactly: `# BASELINE stays 5bf399f, the commit before skip-if-tested and testmon: a later change to the three workflows grows the allow-lists` / `# below against it.` (re-wrapped to the file's width). Item (2): the decision steps follow the move step `Move the shared scripts out of the workspace`, which sits right after the shared-scripts checkout in every job (python-lint's after its new checkout); its contents are check-shared-steps.sh's; the `Keep the shared scripts out of the lint run` wording goes.

- [ ] **Step 1: Write the failing checks** — the per-job loop and coverage-gates changes in `check-shared-steps.sh` (header sentence: in each of the five jobs the move step sits immediately after the checkout, equals python-test.yml's key for key except `if`, and its `if` equals that job's checkout `if`; coverage-gates' order gains it after the checkout and it carries no `if`); the `check-skip-additive.sh` expectation, deletion and header changes above.

- [ ] **Step 2: Run to verify they fail**

Run: `bash tests/check-shared-steps.sh; echo rc=$?; bash tests/check-skip-additive.sh; echo rc=$?`
Expected: `has no step 'Move the shared scripts out of the workspace'` for rust-pyo3 `rust`, `python`, python-lint `lint`, coverage-gates `gate` (twice: the per-job rule and the order chain's missing-step line; the order line itself needs every chain step present), rc 1; check-skip-additive `steps are […], expected […]` for rust-pyo3 both jobs and python-lint lint, rc 1.

- [ ] **Step 3: Add the step to the four jobs** — Global Constraints text, the per-job `if`. In python-lint, delete `:77-85` (the four-line comment and the symlink step) and put the move step in their place.

- [ ] **Step 4: Run to verify they pass, then probes P1-P4, P7**

Run: `bash tests/check-shared-steps.sh; bash tests/check-skip-additive.sh; bash tests/test_shared_scripts_move.sh; uvx --from actionlint-py==1.7.12.25 actionlint; echo rc=$?; grep -c 'ln -s' .github/workflows/python-lint.yml`
Expected: both `: ok`; move test no failures; actionlint per Global Constraints; `0`. Scratch-copy probes, each named line present: P1 drop the `rm -rf` line from rust-pyo3 `python`'s MOVE → `differs from the contract`; P2 move python-lint's MOVE after "Find a PR run that tested this state" → `must come immediately after`; P3 delete python-test's MOVE `if` → `if must equal its 'Check out the shared scripts' if`; P4 add `if: ${{ always() }}` to coverage-gates' MOVE → that line plus `must have no if`; P7 remove MOVE from rust-pyo3 `rust` → check-skip-additive `steps are […], expected […]`.

- [ ] **Step 5: Commit**

```bash
git add .github/workflows/rust-pyo3.yml .github/workflows/coverage-gates.yml .github/workflows/python-lint.yml tests/check-shared-steps.sh tests/check-skip-additive.sh
git commit -m "fix(workflows): every shared job moves its scripts out of the workspace" \
  -m "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

### Task 3: Call every script at `$RUNNER_TEMP/kayghd-ci` (implements spec §4.1, §4.4 path predicate, §4.5 items 3-4, §5.2; §8 phases 2-4)

Effort: 0.5 d. Depends on Task 2 (python-lint's symlink is gone, so its calls are broken until this task). Difficulty: the regex must quote each path as one word and never double-quote an already-quoted one.

**Files:**
- Modify: `.github/workflows/{python-test,rust-pyo3,coverage-gates,python-lint}.yml` (28 call sites, spec §3.1 table)
- Modify: `tests/test_gpu_lock_inputs.sh:38-39`; `tests/test_testmon.sh:777-778` (+ case S-space); `tests/test_coverage_gates_workflow.sh:13`, `:41`, `:44`, `:59`, `new_case` (+ case 1s)
- Modify: `tests/check-shared-steps.sh` (header; path predicate); `tests/check-skip-additive.sh` (header item (2); `relocated` inside `guard_all` `:298-300`; mappings `:170`, `:191`, `:220`)

**Interfaces:**
- Sandbox layout in all three tests: after `setup_sandbox`, `mkdir -p "$RUNNER_TEMP/kayghd-ci/.github" && ln -s "$REPO_DIR/.github/scripts" "$RUNNER_TEMP/kayghd-ci/.github/scripts"`; nothing at `ws/.kayghd-ci`. Coverage test: `SCRIPT="$RUNNER_TEMP/kayghd-ci/.github/scripts/coverage_gate.py"` set in `new_case` after `setup_sandbox`; the `:41` comment says the scripts are reached through `$RUNNER_TEMP/kayghd-ci`.
- `check-shared-steps.sh` path predicate: for every step of every job of the four workflows whose `run` is a string containing `.kayghd-ci/`, the line `{file} job '{id}' step '{name}' run names .kayghd-ci/: call the scripts at "$RUNNER_TEMP/kayghd-ci/.github/scripts/"`.
- `check-skip-additive.sh`: `relocated(step) -> dict` — when `step["run"]` is a `str`, a copy with `re.sub(r'\.kayghd-ci/(\.github/scripts/[\w.-]+)', r'"$RUNNER_TEMP/kayghd-ci/\1"', run)`; else the step unchanged. `guard_all` applies it to every step (idempotent on new text, so the testmon mappings pass through unchanged). Mappings become `run: bash "$RUNNER_TEMP/kayghd-ci/.github/scripts/testmon.sh" plan`, `… testmon.sh" decide`, and `'  pytest_cmd=(bash "$RUNNER_TEMP/kayghd-ci/.github/scripts/testmon-passes.sh" "${#cov_args[@]}" "${cov_args[@]}")\n'`. Header item (2) gains: a guarded baseline step's `.kayghd-ci/.github/scripts/<file>` is compared as `"$RUNNER_TEMP/kayghd-ci/.github/scripts/<file>"`.

- [ ] **Step 1: Write the failing tests** — the three sandbox layouts and the two predicates above, plus:
  - S-space in `test_testmon.sh` (Review Focus 4): `export RUNNER_TEMP="$SANDBOX/runner temp"; mkdir -p "$RUNNER_TEMP"` before `run_pytest_step` with S3's two-pass arguments; `assert_eq 0 "$RC"` and the pytest log equals S3's expected two lines.
  - 1s in `test_coverage_gates_workflow.sh` (Review Focus 5): case 1's run with `RUNNER_TEMP="$SANDBOX/runner temp"` exported before `SCRIPT` is set; the logged argv starts with `$(base_argv)` (the space shows as `runner\ temp`, one word).

- [ ] **Step 2: Run to verify they fail**

Run: `for t in test_gpu_lock_inputs test_testmon test_coverage_gates_workflow check-shared-steps check-skip-additive; do bash tests/$t.sh >/dev/null 2>&1; echo "$t rc=$?"; done; bash tests/check-shared-steps.sh 2>&1 | grep -c 'run names .kayghd-ci/'`
Expected: every rc non-zero (the step bodies look for `.kayghd-ci/…`, which the sandboxes no longer build; check-skip-additive `key 'run' differs`); the count is non-zero, with at least one line naming each of the four workflow files.

- [ ] **Step 3: Rewrite the 28 paths** with `perl -pi -e 's{\.kayghd-ci/(\.github/scripts/[\w.-]+)}{"\$RUNNER_TEMP/kayghd-ci/$1"}g' .github/workflows/*.yml`, then read the diff: every changed line matches a spec §4.1 "After" form.

- [ ] **Step 4: Run to verify they pass, then probes P5, P8**

Run: `for t in test_gpu_lock_inputs test_testmon test_coverage_gates_workflow test_shared_scripts_move check-shared-steps check-skip-additive; do bash tests/$t.sh || echo "$t FAILED"; done; uvx --from actionlint-py==1.7.12.25 actionlint; echo rc=$?; grep -rn '\.kayghd-ci/' .github/workflows; grep -c 'RUNNER_TEMP/kayghd-ci/.github/scripts/' .github/workflows/*.yml; grep -rn '""\$RUNNER_TEMP\|runner.temp }}/kayghd-ci' .github/workflows; git diff 6e17316 -- .github/workflows | grep '^[-+] *[a-z-]*:' | grep -v 'run:\|name:\|if:'`
Expected: no `FAILED`; the coverage test's end-to-end cases still show `**Floor check:** skipped`; actionlint per Global Constraints; first grep empty; counts `coverage-gates.yml:1 python-lint.yml:3 python-test.yml:9 rust-pyo3.yml:15` (sum 28); third grep empty; last pipeline shows no `on:`, `inputs`, `outputs` or `runs-on` line. Probes: P5 revert coverage-gates' call to `.kayghd-ci/.github/scripts/coverage_gate.py` → `run names .kayghd-ci/`; P8 revert rust-pyo3 "Set up Rust" → check-shared-steps `run names .kayghd-ci/` and check-skip-additive `key 'run' differs`.

- [ ] **Step 5: Commit**

```bash
git add .github/workflows tests/test_gpu_lock_inputs.sh tests/test_testmon.sh tests/test_coverage_gates_workflow.sh tests/check-shared-steps.sh tests/check-skip-additive.sh
git commit -m "fix(workflows): call the shared scripts at \$RUNNER_TEMP/kayghd-ci" \
  -m "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

### Task 4 (orchestrator-run, not dispatched): live caller verification (implements spec §5.4, ruling Q5; §8 phase 5)

Effort: 0.25 d. Runs at the orchestrator's verify step, after Tasks 1-3 and `bash tests/run.sh` (`all 13 file(s) passed`). No implementer task depends on it.

**Setup:**
1. Push the branch; `FIX=$(git rev-parse HEAD)` (full SHA).
2. Per caller (`flash-maxsim`, `tslp-tools`): a worktree under that repo's `.claude/worktrees/` on new branch `scratch/kayghd-32-verify` from `origin/main`.
3. Pin: `sed -i -E "s#(KayGHD/KayGHD/\.github/workflows/(python-test|coverage-gates|python-lint|rust-pyo3)\.yml)@v2#\1@$FIX#" .github/workflows/*.yml`; `grep -rn 'KayGHD/KayGHD/.github/workflows' .github/workflows` shows flash-maxsim `test.yml` (python-test, coverage-gates) and `lint.yml` (python-lint), tslp-tools `ci.yml:30` (rust-pyo3), all at `@$FIX`.
4. flash-maxsim only: `grep -n -B3 'kayghd-ci' .gitignore`, then delete the `.kayghd-ci/` line and its comment lines; `grep -c kayghd-ci .gitignore` prints `0`.
5. Add the temporary test as `tests/test_zz_kayghd_workspace.py` (flash-maxsim) and `bindings/python/tests/test_zz_kayghd_workspace.py` (tslp-tools):

```python
"""Temporary check: the shared CI jobs leave no .kayghd-ci entry in this workspace."""

import os
import subprocess


def _git(*args: str, cwd: str | None = None) -> str:
    """Run git and return its stdout."""
    return subprocess.run(
        ["git", *args], cwd=cwd, capture_output=True, text=True, check=True
    ).stdout


def test_no_kayghd_ci_entry_in_the_workspace() -> None:
    """No untracked or ignored path, and no file or link, is named .kayghd-ci."""
    top = _git("rev-parse", "--show-toplevel").strip()
    listing = _git("status", "--porcelain", "--ignored", "--untracked-files=all", cwd=top)
    bad = [line for line in listing.splitlines() if line[3:].lstrip('"').startswith(".kayghd-ci")]
    assert not bad and not os.path.lexists(os.path.join(top, ".kayghd-ci")), listing
```

   The file is black-formatted at line length 100. If a caller's own lint or docstring gate flags it, adjust the file there; only the assertion is the property under test.
6. Commit, push, `gh pr create --draft --title "scratch: verify KayGHD shared scripts out of workspace" --body "Verification only; closed unmerged."` in each repo.

**Verification** (read with `gh run view <id> --json jobs` and `gh run view <id> --log`):
- V1 flash-maxsim `pull_request` run: `test / test`, `coverage-gates / gate`, `lint / lint (3.12)` conclude `success`; pytest reports `test_zz_kayghd_workspace.py` passed and `test_published_files_equals_git_selection`, `test_published_files_is_the_mirror_selection`, `test_published_text_carries_no_provenance` passed.
- V2 tslp-tools `pull_request` run: `rust-pyo3 / rust`, `rust-pyo3 / python` conclude `success`; pytest reports `test_zz_kayghd_workspace.py` passed.
- V3 every V1/V2 job log: "Move the shared scripts out of the workspace" concluded `success`; `gh run view <id> --log | grep -c 'No such file or directory\|kayghd-ci/.kayghd-ci'` prints `0`.
- V4 `gh api repos/KayGHD/<repo>/actions/runs/<id>/artifacts --jq '.artifacts[].name'`: a `kayghd-tested-*` record for python-test `test`, python-lint `lint` (3.12 leg), rust-pyo3 `rust` and `python`; flash-maxsim also has `reports`.
- V5 flash-maxsim `test / test` summary: the coverage and pyright lines it shows on `v2` appear unchanged; no `Ran in full: … shared scripts were not checked out` line.

**Teardown:** `gh pr close <n> --delete-branch` in both repos; remove both worktrees; record run ids and results in the ledger.

## Review triage

Plan review round 1 (`~/.local/state/kayghd-orchestration/KayGHD/32/plan-review/triage.jsonl`):

- pr1-A1 (python-lint calls broken between the Task 2 and Task 3 commits): rebutted — accepted by orchestrator: squash merge, v2 moves only after merge; header sentence under **Architecture** records it
- pr1-A2 (same intermediate-commit class for python-test, rust-pyo3 and coverage-gates): rebutted — accepted by orchestrator: squash merge, v2 moves only after merge; same header sentence
- pr1-A3 (Task 2 Step 2 expected the coverage-gates order line): applied — Task 2 Step 2 Expected now names the chain's missing-step line
- pr1-A4 (docstring-hygiene constraint vs the `BASELINE 5bf399f` header): applied — Global Constraints docstring-hygiene line excepts `5bf399f`

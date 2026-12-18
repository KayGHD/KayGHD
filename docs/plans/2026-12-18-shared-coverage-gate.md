---
Spec: docs/specs/2026-12-18-shared-coverage-gate.md
Status: Draft for review
Effort: about 1.75 days (Task 1 0.25 d, Task 2 0.5 d, Task 3 0.5 d, Task 4 0.25 d, Task 5 0.25 d); spec §5.4 dogfood and §8 phase 6 are the orchestrator's and excluded
Dependencies: #20, #21, #26, #27 merged (`b7a642e`, this branch's base); spec commit `23bd232`. External: kayghd-toolkit commit `d6388435` reachable from `~/source/repos/kayghd-toolkit` (fetch first if `git cat-file -t` fails).
Last revised: 2026-12-18 (plan review r1 triaged)
Skeleton:
  - "Task 1: carry coverage_gate.py and its three test files verbatim from kayghd-toolkit d6388435; add tests/test_coverage_gate_py.sh (153 passed)"
  - "Task 2: --no-ratchet in coverage_gate.py (parser, pyproject read split out of read_floor, main, render_summary); §5.1 cases and the _real_report branch keyword"
  - "Task 3: extract_run JOB argument; tests/test_coverage_gates_workflow.sh (§5.2); .github/workflows/coverage-gates.yml (§4.2); actionlint entry (§4.3)"
  - "Task 4: check-shared-steps.sh covers coverage-gates.yml job gate (shared steps equal, no if, step order) with negative probes"
  - "Task 5: README Coverage gates section and the testmon caller-contract bullet; byte-unchanged workflow check"
---

# One coverage gate, shipped from the shared workflows Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** ship `coverage_gate.py` once from this repo, behind a new reusable workflow `coverage-gates.yml` (job `gate`), with a `--no-ratchet` flag that the workflow passes when the caller's `testmon-line-coverage` is `'true'`.

**Architecture:** the kayghd-toolkit script and its pytest suites are carried verbatim into `.github/scripts/` and `tests/coverage_gate/`, run by a `uvx` bash wrapper that `tests/run.sh` picks up. The script gains `--no-ratchet`, which skips `read_floor` and `ratchet` but keeps the TOML read of `--pyproject`. `coverage-gates.yml` checks out the workspace at depth 2, checks out the shared scripts at `job.workflow_sha` with the same two steps python-test.yml uses, downloads `reports`, and runs the script from one inline bash step that a new shell test exercises. `python-test.yml`, `python-lint.yml` and `rust-pyo3.yml` do not change.

**Tech Stack:** Python 3.11+ stdlib (`argparse`, `tomllib`), bash 5, GitHub Actions reusable workflows, `uvx` with pytest 9.2.0, coverage 7.18.0, pyyaml 6.0.2, actionlint-py 1.7.12.25, ruff, black (line length 100).

**Spec:** `docs/specs/2026-12-18-shared-coverage-gate.md` at `23bd232` (Plan-ready; spec review rounds 1-2 and orchestrator O1/O2 applied). Rulings: `~/.local/state/kayghd-orchestration/KayGHD/29/progress.md` `## Rulings` (R-Q2 opt-in, R-Q3 caller-passed roots, R-Q4 script location, R-Q5 uvx wrapper, R-noci, R-version: no tag move).

## Global Constraints

- Verbatim source: kayghd-toolkit `d6388435`, files `.github/scripts/coverage_gate.py` (sha256 prefix `2adc8004339b`), `tests/ci/test_coverage_gate.py`, `tests/ci/test_coverage_gate_git.py`, `tests/ci/_script_loader.py`. Take them with `git -C ~/source/repos/kayghd-toolkit show d6388435:<path>`, never from a working tree.
- Destinations: `.github/scripts/coverage_gate.py`; `tests/coverage_gate/{test_coverage_gate.py,test_coverage_gate_git.py,_script_loader.py}`. No path edit (`parents[2]` already resolves to the repo root). No `pyproject.toml` in this repo.
- Suite command, verbatim: `PYTHONDONTWRITEBYTECODE=1 uvx --python 3.12 --from pytest==9.2.0 --with coverage==7.18.0 pytest -q -p no:cacheprovider tests/coverage_gate`.
- Pins: `actions/checkout@v7`; `actions/download-artifact@v8`; `astral-sh/setup-uv@36300bab3f61b84e19f32b6bd26b7897f3c7e951 # v10.4.2` with `enable-cache: false`; `uvx --from pyyaml==6.0.2`; `uvx --from actionlint-py==1.7.12.25 actionlint`.
- Summary copy, verbatim: floor row `| Floor (\`fail_under\`) | not checked |`; floor line `**Floor check:** skipped — a line-only (testmon) report; the floor is checked on full runs`; `--no-ratchet` help `skip the floor ratchet and the fail_under read (a line-only testmon report); diff coverage still runs`; workflow error `::error::testmon-line-coverage is '<v>': pass python-test.yml's testmon-line-coverage output ('true', 'false' or empty)`.
- `python-test.yml`, `python-lint.yml`, `rust-pyo3.yml` and `tests/check-skip-additive.sh` stay byte-unchanged: `git diff b7a642e -- .github/workflows/python-test.yml .github/workflows/python-lint.yml .github/workflows/rust-pyo3.yml tests/check-skip-additive.sh` is empty after every task.
- No tag moves, no push, no action in any other repository (dogfood §5.4 is the orchestrator's).
- Docstrings and comments state contracts only: no issue/PR numbers, SHAs, dates, spec-§ labels or measurements in code, comments, test names or test docstrings (`~/.claude/reference/docstring-hygiene.md`). Header comments of new test files follow the existing `tests/*.sh` style.
- Tests: each task runs only its focused tests, as blocking calls. The orchestrator runs `bash tests/run.sh` between tasks; after Task 3 it expects `tests/run.sh: all 12 file(s) passed` (today's 10 plus 2).
- Lint for Python touched by Task 2: `uvx ruff check` and `uvx black -l 100 --check` on `.github/scripts/coverage_gate.py` and `tests/coverage_gate/`. The verbatim carry has a ruff baseline under this host's settings (6 findings: FURB188 `coverage_gate.py:124`; PLW1510 `coverage_gate.py:508`, `:547`, `test_coverage_gate.py:1221`; RUF100 `test_coverage_gate.py:14`, `test_coverage_gate_git.py:20`), which Task 1 records; carried lines are never reformatted or fixed. Task 2 adds no finding beyond that baseline. Black passes on the carry.
- Commits: one per task on `feat/29-shared-coverage-gate`, `<type>(<scope>): <summary>`, no closing keyword before `#29`, staged by path only (the plan and spec are the orchestrator's), ending with:

```
Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
Claude-Session: https://claude.ai/code/session_01UUcb45JrcPuQRR2TgZxRbT
```

## Review Focus

1. **A `testmon-line-coverage` value that is close to `true` but not it** (`True`, ` true`): a person would expect the step to refuse it, not to ratchet a line-only report. Test case 4b in Task 3.
2. **A source root containing a space** (`src/my pkg`): it must reach the script as one `--source-root=src/my pkg` argument, not two. Test case 1b in Task 3.
3. **`reports` was never uploaded** (the suite died first; the download step continued): the gate must exit 2 with `cannot read coverage report`, not pass. Test case 7b in Task 3.
4. **A malformed `fail_under` under `--no-ratchet`** (`fail_under = "high"`): the floor is not checked on that run, so it must exit 0, while the same file without the flag exits 2. Test `test_no_ratchet_ignores_a_malformed_fail_under` in Task 2.
5. **A `pyproject.toml` that exists but is not TOML, under `--no-ratchet`**: still exit 2 with `cannot read`, distinct from the missing-file case the spec names. Test `test_no_ratchet_still_refuses_malformed_toml` in Task 2.

---

### Task 1: Carry the script and its suites (implements spec §4.3 script location, §4.8; §8 phase 1)

Effort: 0.25 d. Critical path: Tasks 2 and 3 build on these files.

**Files:**
- Create: `.github/scripts/coverage_gate.py`, `tests/coverage_gate/test_coverage_gate.py`, `tests/coverage_gate/test_coverage_gate_git.py`, `tests/coverage_gate/_script_loader.py` (verbatim, Global Constraints)
- Create: `tests/test_coverage_gate_py.sh`

**Interfaces:**
- Produces: `tests/test_coverage_gate_py.sh` — header comment in the house style (what it runs and why `uvx`), `cd "$REPO_DIR"` via `lib.sh`'s `REPO_DIR` (or `$(dirname "$0")/..`), then the suite command from Global Constraints; its exit status is pytest's.

- [ ] **Step 1: Write the wrapper first** — `tests/test_coverage_gate_py.sh` as above, before the carried files exist.

- [ ] **Step 2: Run to verify it fails**

Run: `bash tests/test_coverage_gate_py.sh; echo rc=$?`
Expected: non-zero rc; pytest reports `no tests ran` / `file or directory not found: tests/coverage_gate`.

- [ ] **Step 3: Carry the four files verbatim** with `git show d6388435:<path> > <dest>`; check `sha256sum .github/scripts/coverage_gate.py` starts `2adc8004339b` and `diff <(git -C ~/source/repos/kayghd-toolkit show d6388435:tests/ci/test_coverage_gate.py) tests/coverage_gate/test_coverage_gate.py` (and the other two) prints nothing.

- [ ] **Step 4: Run to verify it passes**

Run: `bash tests/test_coverage_gate_py.sh; echo rc=$?; git status --short -uall; uvx ruff check --output-format concise .github/scripts/coverage_gate.py tests/coverage_gate > /tmp/ruff29-baseline.txt; cat /tmp/ruff29-baseline.txt`
Expected: `153 passed`, `rc=0`; `git status` lists only the five new files (four carried plus the wrapper; no `__pycache__`, no `.pytest_cache`); the ruff baseline holds exactly the six findings named in Global Constraints. Record it in the task report.

- [ ] **Step 5: Commit**

```bash
git add .github/scripts/coverage_gate.py tests/coverage_gate tests/test_coverage_gate_py.sh
git commit -m "feat(coverage-gate): carry coverage_gate.py and its suites into the shared repo (#29)" \
  -m "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
Claude-Session: https://claude.ai/code/session_01UUcb45JrcPuQRR2TgZxRbT"
```

### Task 2: `coverage_gate.py --no-ratchet` (implements spec §4.5; tests §5.1; §8 phase 2)

Effort: 0.5 d. Depends on Task 1. Difficulty: subtle (the TOML read must survive while `fail_under` stops mattering; `render_summary` positional callers must keep working).

**Files:**
- Modify: `.github/scripts/coverage_gate.py` (module docstring ratchet bullet, `read_floor`, new pyproject-read helper, `_parser`, `main`, `render_summary`)
- Test: `tests/coverage_gate/test_coverage_gate.py` (new cases at the end, using its `_cov`, `_pyproject`, `_file` helpers); `tests/coverage_gate/test_coverage_gate_git.py` (`_real_report` keyword, one new case)

**Interfaces:**
- Produces: `_read_pyproject(pyproject: Path) -> dict` — `tomllib.loads(pyproject.read_text())`, `OSError`/`TOMLDecodeError` → `GateError(f"cannot read {pyproject}: {e}")` (the message `read_floor` raises today). `read_floor` calls it; `main` calls it alone under `--no-ratchet`.
- Produces: `render_summary(t, floor: float | None, r: RatchetResult | None, ...)` — `floor is None` → row cell `not checked`; `r is None` → the skipped floor line (Global Constraints). Existing positional-float callers unchanged.
- Produces: `main` exit `0 if ((r is None or r.ok) and diff_ok) else 1`; `r = None if args.no_ratchet else ratchet(...)`.
- Test helper changes in `test_coverage_gate_git.py`: `_real_report(..., branch: bool = True)` drops `--branch` from its `coverage run` argv when false, and its docstring states the keyword; `_run_gate(..., fail_under: float | None = <its current floor>)` writes no `fail_under` line when `None` (the carried helper hard-codes it in its pyproject); defaults keep every carried caller's behaviour.

- [ ] **Step 1: Write the failing tests** — the eight §5.1 cases, names and assertions exactly as the spec rows: `test_no_ratchet_skips_a_missing_fail_under`, `test_without_no_ratchet_a_missing_fail_under_is_still_an_input_error`, `test_no_ratchet_passes_a_total_far_above_the_floor`, `test_no_ratchet_passes_a_total_below_the_floor`, `test_no_ratchet_keeps_diff_coverage` (summary has `25.00% (1/4 lines, 0/0 branches; needs 90%) FAIL`), `test_render_summary_without_floor_or_ratchet` (`render_summary(t, None, None, None, diff_threshold=90.0)`), `test_no_ratchet_still_runs_the_source_root_checks`, `test_no_ratchet_still_refuses_an_unreadable_pyproject`. Review Focus: `test_no_ratchet_ignores_a_malformed_fail_under` (`fail_under = "high"`: with the flag 0; without it 2 and `fail_under must be a number`); `test_no_ratchet_still_refuses_malformed_toml` (pyproject text `[tool.coverage`: with the flag 2 and `cannot read`). In the git suite: the `_real_report` and `_run_gate` keywords and `test_end_to_end_no_ratchet_on_a_line_only_report` (`_real_report(..., branch=False)`, merge HEAD, `--base HEAD^1 --no-ratchet`, `_run_gate(..., fail_under=None)`; 0, summary diff cell has `0/0 branches`).

- [ ] **Step 2: Run to verify it fails**

Run: `bash tests/test_coverage_gate_py.sh`
Expected: exit 1. Every new `main([... "--no-ratchet"])` case fails with argparse `unrecognized arguments: --no-ratchet` (SystemExit 2); `test_render_summary_without_floor_or_ratchet` fails with a `TypeError`/formatting error on `None`; `test_without_no_ratchet_a_missing_fail_under_is_still_an_input_error` passes (guard); the 153 carried tests pass.

- [ ] **Step 3: Implement in `.github/scripts/coverage_gate.py`** — the §4.5 function-by-function changes: docstring bullet "(every event, unless `--no-ratchet`, which skips the floor and its `fail_under` read for a line-only report)"; `_parser` adds `--no-ratchet` (`store_true`, help verbatim); `main` calls `read_floor` only without the flag, else `_read_pyproject(args.pyproject)` and `floor = None`; `ratchet` and the exit as in Interfaces; `render_summary` signature and docstring state both `None` cases. Nothing else in the file changes.

- [ ] **Step 4: Run to verify it passes**

Run: `bash tests/test_coverage_gate_py.sh; uvx ruff check --output-format concise .github/scripts/coverage_gate.py tests/coverage_gate; uvx black -l 100 --check .github/scripts/coverage_gate.py tests/coverage_gate`
Expected: `164 passed` (153 + 8 spec + 2 Review Focus + 1 git; at least 162 per spec §5.1); ruff prints the six baseline findings by rule and file (line numbers may shift with Task 2's insertions) and no other, so none on a line Task 2 adds or changes; black `4 files would be left unchanged`.

- [ ] **Step 5: Commit**

```bash
git add .github/scripts/coverage_gate.py tests/coverage_gate/test_coverage_gate.py tests/coverage_gate/test_coverage_gate_git.py
git commit -m "feat(coverage-gate): --no-ratchet skips the floor for line-only reports (#29)" \
  -m "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
Claude-Session: https://claude.ai/code/session_01UUcb45JrcPuQRR2TgZxRbT"
```

### Task 3: `coverage-gates.yml` and its step test (implements spec §4.2, §4.3 actionlint entry, §4.7, §4.9 `extract_run` and new test; tests §5.2, §5.3 actionlint; §8 phases 3-4 part)

Effort: 0.5 d. Depends on Task 2 (case 7 needs the `--no-ratchet` script). Critical path.

**Files:**
- Modify: `tests/lib.sh` (`extract_run`: optional fourth argument `JOB`, default `test`; header comment says so)
- Create: `tests/test_coverage_gates_workflow.sh`
- Create: `.github/workflows/coverage-gates.yml`
- Modify: `.github/actionlint.yaml` (fourth `'**/coverage-gates.yml'` entry, identical to the other three)

**Interfaces:**
- Produces: `extract_run WORKFLOW STEP_NAME DEST [JOB]` → reads `jobs[JOB].steps`. Existing three-argument callers unchanged.
- Produces: `coverage-gates.yml`, `on: workflow_call` only; inputs exactly the §4.2 table (`runs-on`, `python-version`, `testmon-line-coverage` required string, `source-roots`, `diff-threshold`, `ratchet-slack`, `timeout-minutes`, with those types and defaults); no secrets, no outputs; job `gate` with the §4.2 blueprint's six steps in that order, step names verbatim (Task 4 pins them). "Locate this workflow's commit" and "Check out the shared scripts" are python-test.yml job `test`'s steps copied key for key, minus any `if`.
- Produces (test-only): a stub `uv` at `$SANDBOX/bin/uv`, on `PATH` first, appending `printf '%q '` of its argv to `$SANDBOX/uv.log` and exiting `${FAKE_UV_RC:-0}`; case 7 swaps in a stub that drops `run --no-project python` and execs `python3` on the rest, with `.kayghd-ci/.github/scripts` symlinked to `$REPO_DIR/.github/scripts` (as `test_gpu_lock_inputs.sh` does).

- [ ] **Step 1: Write the failing test** — `tests/test_coverage_gates_workflow.sh`: python3 ≥ 3.11 guard as `test_testmon.sh` does; `extract_run "$WORKFLOW" "Coverage gates" "$STEP" gate` once; each case `setup_sandbox`, `REPORTS=$SANDBOX/reports`, runs `bash --noprofile --norc -eo pipefail "$STEP"` under `run_capture env ...`. Cases 1-7 and 5a exactly as the spec §5.2 table, argv compared exactly for case 1 and by the named suffix/absence for the rest. Review Focus: **1b** `EVENT_NAME=push LINE_ONLY=false SOURCE_ROOTS='src/my pkg'` → the log holds the single argument `--source-root=src/my\ pkg`; **4b** `LINE_ONLY=True`, then `LINE_ONLY=' true'` → rc 1, `::error::testmon-line-coverage is 'True'` (resp. `' true'`), empty `uv` log; **7b** case 7's end-to-end stub with no `$REPORTS/coverage.json` → rc 2 and `cannot read coverage report` in `$OUT` or `$GITHUB_STEP_SUMMARY`. Ends with `finish` (prints `test_coverage_gates_workflow.sh: ok`).

- [ ] **Step 2: Run to verify it fails**

Run: `bash tests/test_coverage_gates_workflow.sh; echo rc=$?`
Expected: non-zero rc; the extraction fails (`.github/workflows/coverage-gates.yml` missing, or `KeyError: 'gate'` before `extract_run` takes `JOB`).

- [ ] **Step 3: Implement** — `extract_run` fourth argument; `coverage-gates.yml` from the §4.2 blueprint, `fetch-depth: 2` with the depth comment, "Download the test job's reports" with `continue-on-error: true` into `${{ runner.temp }}/kayghd-reports`, and a "Coverage gates" run body that: validates `LINE_ONLY` ∈ {`true`, `false`, ``} else prints the error and `exit 1`; builds a bash array `args` in the §5.2 case-1 order; reads `SOURCE_ROOTS` line by line, trims leading/trailing whitespace, skips blank lines, appends `--source-root=<line>`; appends `--no-ratchet` when `LINE_ONLY == true`, then `--base HEAD^1` when `EVENT_NAME == pull_request`; ends `uv run --no-project python .kayghd-ci/.github/scripts/coverage_gate.py "${args[@]}"`. Use only shell constructs python-test.yml's run bodies already use (spec §7 row 11). Comments in `coverage-gates.yml` cite python-test.yml steps by step name, never by line number, and carry no issue/PR numbers, SHAs or dates (docstring hygiene). Add the actionlint entry.

- [ ] **Step 4: Run to verify it passes**

Run: `bash tests/test_coverage_gates_workflow.sh && bash tests/test_gpu_lock_inputs.sh && uvx --from actionlint-py==1.7.12.25 actionlint; echo rc=$?; command -v shellcheck`
Expected: `test_coverage_gates_workflow.sh: ok`, `test_gpu_lock_inputs.sh: ok` (three-argument `extract_run` unchanged), actionlint prints nothing, `rc=0`. If `shellcheck` is on `PATH` actionlint has run it on the new body; if not, say so in the task report.

- [ ] **Step 5: Commit**

```bash
git add tests/lib.sh tests/test_coverage_gates_workflow.sh .github/workflows/coverage-gates.yml .github/actionlint.yaml
git commit -m "feat(coverage-gates): reusable coverage-gates.yml workflow, job gate (#29)" \
  -m "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
Claude-Session: https://claude.ai/code/session_01UUcb45JrcPuQRR2TgZxRbT"
```

### Task 4: `check-shared-steps.sh` covers `coverage-gates.yml` (implements spec §4.9 check; tests §5.3 check-shared-steps and its negative probes; §8 phase 4 part)

Effort: 0.25 d. Depends on Task 3.

**Files:**
- Modify: `tests/check-shared-steps.sh` (fourth workflow argument, header comment rule, three checks)

**Interfaces:**
- Consumes: job `gate` step names from Task 3; the existing `load`, `shared_steps`, `step_names`, `reference` in the embedded Python.
- Produces: failure messages containing `differs from python-test.yml`, `must have no if`, `must be ordered` (the probe strings below).

- [ ] **Step 1: Write the probe harness (the failing test)** — a throwaway script outside the repo (e.g. `/tmp/probe29.sh`, not committed) that for each probe copies `tests/` and `.github/` into a fresh `mktemp -d`, applies one edit to its `coverage-gates.yml` with `uvx --from pyyaml==6.0.2 python` (P1: drop `persist-credentials` from "Check out the shared scripts"; P2: add `if: always()` to "Locate this workflow's commit"; P3: move "Coverage gates" before "Download the test job's reports"), runs `bash <copy>/tests/check-shared-steps.sh`, and prints PASS only when the exit is non-zero and output contains `differs from python-test.yml`, `must have no if`, `must be ordered` respectively.

- [ ] **Step 2: Run to verify it fails**

Run: `bash /tmp/probe29.sh`
Expected: three probe failures: each copy prints `check-shared-steps.sh: ok` because the check does not read `coverage-gates.yml` yet.

- [ ] **Step 3: Implement** — pass `"$REPO_DIR/.github/workflows/coverage-gates.yml"` as the fourth argument; require job `gate`; both `SHARED` steps present and equal to `reference` (same predicate as rust-pyo3); neither carries `if` (checked on the full step, not the `if`-dropped copy); the order is workspace checkout (first step, `uses: actions/checkout@v7`, no `name` required) < "Locate this workflow's commit" < "Check out the shared scripts" < "Download the test job's reports" < "Coverage gates", "Coverage gates" the last step. Extend the header comment with the rule.

- [ ] **Step 4: Run to verify it passes**

Run: `bash tests/check-shared-steps.sh && bash /tmp/probe29.sh && bash tests/check-skip-additive.sh`
Expected: `check-shared-steps.sh: ok`; three probe PASS lines; `check-skip-additive.sh: ok` (unchanged).

- [ ] **Step 5: Commit**

```bash
git add tests/check-shared-steps.sh
git commit -m "test(shared-steps): pin coverage-gates.yml's shared steps and step order (#29)" \
  -m "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
Claude-Session: https://claude.ai/code/session_01UUcb45JrcPuQRR2TgZxRbT"
```

### Task 5: README (implements spec §4.10, §4.11 guarantee; tests §5.3 byte-unchanged diff; §8 phase 5)

Effort: 0.25 d. Depends on Tasks 2-3 (documents their contract). Docs-only, so the check is text-presence where the text is the property.

**Files:**
- Modify: `README.md` (new `## Coverage gates: coverage-gates.yml` section after the `## Python tests: python-test.yml` section; the caller-contract bullet at `README.md:160`)

**Interfaces:**
- Consumes: the §4.2 input table, the §4.6 caller job and rules, check name `coverage-gates / gate`, exit codes 0/1/2, the `--no-ratchet` behaviour on testmon runs.

- [ ] **Step 1: Write the failing check**

Run: `grep -c '^## Coverage gates: coverage-gates.yml$' README.md; grep -c 'coverage-gates / gate' README.md; grep -c "Pass \`testmon-line-coverage\` to \`coverage-gates.yml\`" README.md; grep -c "The caller's \`coverage-gates\` job skips its ratchet" README.md`
Expected now: `0`, `0`, `0`, `1`.

- [ ] **Step 2: Write the section** — the five §4.10 items, the §4.6 YAML caller job and its rules (pin a SHA, `'false'` literal for non-testmon callers, `b7a642e`-or-later python-test pin for testmon callers, the `if`, `source-roots`, thresholds at defaults, check rename). Replace the bullet with the §4.10 sentence verbatim: "Pass `testmon-line-coverage` to `coverage-gates.yml`: when it is `'true'` (record and selected runs), the gate skips its ratchet and keeps diff coverage."

- [ ] **Step 3: Verify**

Run: the Step 1 greps, then `git diff b7a642e -- .github/workflows/python-test.yml .github/workflows/python-lint.yml .github/workflows/rust-pyo3.yml tests/check-skip-additive.sh | wc -l`
Expected: `1`, at least `1`, `1`, `0`; then `0`.

- [ ] **Step 4: Commit**

```bash
git add README.md
git commit -m "docs(readme): coverage-gates.yml contract and the testmon caller bullet (#29)" \
  -m "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
Claude-Session: https://claude.ai/code/session_01UUcb45JrcPuQRR2TgZxRbT"
```

## Not in this plan (orchestrator-owned)

- Spec §5.4 dogfood D1-D5 and §8 phase 6: pushes scratch branches and PRs in marginalia and kayghd-toolkit.
- `bash tests/run.sh` between task groups and at the end (`tests/run.sh: all 12 file(s) passed`).
- Simplify, code review, verification, PR and merge.

## Review triage

Plan review r1 (`~/.local/state/kayghd-orchestration/KayGHD/29/plan-review/triage.jsonl`):

- P1: applied — Global Constraints lint bullet names the six-finding ruff baseline on the carry; Task 1 Step 4 records it to `/tmp/ruff29-baseline.txt`; Task 2 Step 4 runs ruff and black with `;` and expects only baseline findings plus black's `4 files would be left unchanged`.
- P2: applied — Task 1 Step 4 uses `git status --short -uall` and expects five new files (orchestrator corrected the count).
- P3: applied — Task 2 Interfaces add `_run_gate(..., fail_under=None)` (default unchanged) and the `_real_report` docstring update; Step 1's git case uses both keywords.
- P4: applied — Task 3 Step 3 requires `coverage-gates.yml` comments to cite python-test.yml steps by name, never by line number.

---
Spec: docs/specs/2026-12-17-testmon-coverage-source.md
Status: Draft for review
Effort: about 1 day (Tasks 1-3 0.6 d; Task 5 0.4 d); Task 4 is the orchestrator's and excluded
Dependencies: #21 and #24 merged (`a8bf8ad`, `73f430c`, this branch's base). Task 5 needs a marginalia checkout on msi (spec §5.3).
Last revised: 2026-12-17
Skeleton:
  - "Task 1: line-coverage-config.py rewrites run.source package names to workspace directories; test helpers, C1-C4/C6 changes, C22-C24, C27-C30, C33-C36, C38-C41, D10-D12"
  - "Task 2: dotted names and import side effects: exceptions, SystemExit, fds 1/2 silenced with flushes, no bytecode; C25, C25b, C25c, C26"
  - "Task 3: run.source_pkgs moves into run.source; docstring, testmon.sh header, README bullet; C31, C32, C37, C42; ruff, black"
  - "Task 4 (orchestrator): local gates, open the PR, then review it"
  - "Task 5 (orchestrator runs): spec §5.3 marginalia real-suite check on msi"
---

# testmon coverage source as directories Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** the line-only coverage config that `testmon.sh decide` derives names every package-name entry of `[tool.coverage.run] source` and `source_pkgs` by its workspace-relative directory, as the job venv resolves it, so a testmon run reports the same executed lines as a run without testmon; entries it cannot so name are refused with one line.

**Architecture:** one new pass in `.github/scripts/line-coverage-config.py`, `source_entries(table, workspace)`, called by `derive` on the copied `run` table before `branch` is set; the round-trip check then compares against the rewritten table. Every refusal is the existing `Refusal`, which `testmon.sh decide` already turns into `die` (record) or a whole-suite fallback (select), so `testmon.sh` changes only its header comment.

**Tech Stack:** Python 3.11+ stdlib (`importlib.util`, `os`, `tomllib`), bash 5, `uvx ruff`, `uvx black -l 100`, actionlint-py 1.7.12.25.

**Spec:** `docs/specs/2026-12-17-testmon-coverage-source.md` at `eae57da` (review rounds 1 and 2 applied). Its §4.4 corrections to `docs/specs/2026-12-16-testmon-selection.md` are already committed; no task here.

## Global Constraints

- Refusal strings verbatim (spec §4.1); `<key>` is `run.source` or `run.source_pkgs`, whichever the entry came from:
  - `<key> is not an array`; `<key>: <repr(entry)> is not a string`
  - `<key>: <entry> contains $, which coverage expands from the environment`
  - `<key>: cannot resolve <entry>: <ExceptionType>: <message on one line>` (one line via `' '.join(str(exc).split())`)
  - `<key>: <entry> is not importable from the job venv (install the project editable)`
  - `<key>: <entry> resolves to <realpath>, outside the workspace (install the project editable)`
  - `<key>: <entry> has no source file`; `<key>: <entry> is a submodule, which testmon runs cannot measure by name`
- Workspace = `os.path.realpath(pyproject.parent)`; inside = `realpath == workspace` or `realpath.startswith(workspace + "/")`; a rewritten entry is `os.path.relpath(os.path.realpath(location), workspace)`.
- The directory test is `os.path.isdir(os.path.join(workspace, entry))`, for `source` only, never `source_pkgs`.
- Resolution is `importlib.util.find_spec(entry)` from the running interpreter; no emulation of pytest's `sys.path` (spec §4.2, §6).
- `source_dirs` and `include` pass through unchanged. `testmon.sh` and `python-test.yml` get no code change.
- Docstring and comments: contract only; no issue/PR numbers, versions, measurements, spec-§ labels or dates (`~/.claude/reference/docstring-hygiene.md`), in the script, `testmon.sh` and test comments.
- Tests: implementers run only `bash tests/test_testmon.sh`, as a blocking call. The orchestrator runs `bash tests/run.sh` between tasks (expected `tests/run.sh: all 10 file(s) passed`).
- Commits: `fix(<scope>): <summary> (#27)`, no closing keyword, ending with the two trailer lines below; stage by path only (other agents share this worktree); never push; never stage the spec.

```
Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
Claude-Session: https://claude.ai/code/session_01UUcb45JrcPuQRR2TgZxRbT
```

## Review Focus

1. **A rewritten path containing `$`** (a package under a directory named `d$x`): step 7 must refuse it, since coverage.py would expand it. Test C38, Task 1.
2. **A sibling directory sharing the workspace's prefix** (`$SANDBOX/ws2/sibpkg` beside workspace `$SANDBOX/ws`): a bare `startswith(workspace)` accepts it; the `workspace + "/"` rule refuses it. Test C39, Task 1.
3. **A package directory that is a symlink out of the workspace** (`src/lnpkg -> $SANDBOX/outside/lnpkg`): `find_spec` reports the in-tree path; only `realpath` shows it is outside, where testmon omits it. Test C40, Task 1.
4. **An empty `source` list**: stays `[]`, not dropped or rewritten. Test C41, Task 1.
5. **A `source_pkgs` entry that is a directory name** (`source_pkgs = ["scripts/w"]` with `scripts/w` present): coverage.py never treats `source_pkgs` as directories, so it must reach `find_spec` and be refused, not kept. Test C42, Task 3.

---

### Task 1: Rewrite `run.source` package names to directories (implements spec §4.1 steps 1-5, 7, §4.3 `derive`; tests §5.1 helpers, C1-C4, C6, C22-C24, C27-C30, C33-C36, D10-D12)

Difficulty: subtle (realpath vs. the path `find_spec` reports, namespace portions, test-sandbox `PYTHONPATH`). Effort: 0.3 d.

**Files:**
- Modify: `.github/scripts/line-coverage-config.py` (new functions before `derive`; `derive` after the `run` type check)
- Test: `tests/test_testmon.sh` (`decide_ws`, `run_lcc`, new `mk_pkg`, `assert_out`; C1-C4, C6; new C cases after C21; D10-D12 after D9b)

**Interfaces:**
- Produces: `source_entries(table: dict, workspace: str) -> None` — applies the rule to `table["run"]` in place, raises `Refusal`. `resolve(entry: str, key: str, workspace: str) -> list[str] | None` — the relative directories replacing a package entry, `None` for a top-level in-workspace module kept as is; raises `Refusal` (steps 3-5, 7). Task 2 changes only how `resolve` calls `find_spec`; Task 3 extends `source_entries` to `source_pkgs`.
- Test helpers: `run_lcc [VAR=VAL…]` → `run_capture env "$@" python3 "$LCC" pyproject.toml "$SANDBOX/out/coverage.toml"`; `mk_pkg DIR…` (mkdir -p each, empty `DIR/__init__.py`); `assert_out ID JSON` (out file via `tomllib` and `json.dumps(sort_keys=True)` equals `JSON` canonicalised the same way; whole `{"tool": {"coverage": …}}` document).

- [ ] **Step 1: Write the failing tests** — helpers above; `decide_ws` gains `mkdir -p pkg` before `"$@"`. Every package-name case sets `S=$SANDBOX/ws/src` after `setup_sandbox` and passes `"PYTHONPATH=$S"` to `run_lcc` unless noted. Every input has `branch = true`; each success case uses `assert_out` with the full `run` table; each refusal asserts `assert_eq <message> "$OUT"`, exit 1, and `[[ ! -e $SANDBOX/out/coverage.toml ]]`. Cases exactly as the spec §5.1 rows:
  - Changed: C1 (`mk_pkg src/marginalia`; `run` `{"source": ["src/marginalia"], "branch": false}`, `report` as input, `fail_under` 96.5 kept), C2 (`mk_pkg src/parsim`; `run` with `parallel`, `patch` kept), C3 (`mkdir -p src/governalia`, no `PYTHONPATH`), C4 (`mkdir pkg`), C6 (`mkdir a`); C3/C4/C6 keep `assert_roundtrip`.
  - New: C22, C23, C24, C27, C28, C29, C30, C33, C34 (two runs), C35, C36.
  - Review Focus: C38 `source = ["pkg"]`, `mk_pkg 'd$x/pkg'`, `PYTHONPATH=$SANDBOX/ws/d\$x` → exit 1, `$OUT` starts with `run.source: ` and ends with `contains $, which coverage expands from the environment`, no out file. C39 `mk_pkg "$SANDBOX/ws2/sibpkg"`, `PYTHONPATH=$SANDBOX/ws2`, `source = ["sibpkg"]` → exit 1, `$OUT` ends with `, outside the workspace (install the project editable)` and contains `/ws2/sibpkg`. C40 `mk_pkg "$SANDBOX/outside/lnpkg"`, `mkdir src && ln -s "$SANDBOX/outside/lnpkg" src/lnpkg`, `source = ["lnpkg"]` → exit 1, outside refusal containing `/outside/lnpkg`. C41 `source = []` → exit 0, `assert_roundtrip C41`.
  - Decide: D10, D11, D12 exactly as the spec §5.1 decide rows (D10 uses `assert_decision` with D1's values and checks the derived file; D11 asserts `assert_eq "" "$(out_value pytest-args)"` and no `pytest-args=` line; D12 uses `assert_decision D12 false full false "" "<summary>"`).

- [ ] **Step 2: Run to verify it fails**

Run: `bash tests/test_testmon.sh`
Expected: exit 1. `FAIL:` lines for C1, C2, C22, C24, C27, C29, C30, C33, C34, C35, C36, C38, C39, C40, D10, D11, D12 (each because the script passes `source` through unchanged and exits 0). C3, C4, C6, C23, C28, C41, D1, D4 and every other case pass (guards: directory entries and top-level modules stay as they are).

- [ ] **Step 3: Implement in `.github/scripts/line-coverage-config.py`** — `source_entries` reads `run.get("source")` (absent → nothing to do): not a list → refuse; per entry, in order: non-string → refuse with `repr`; `$` → refuse; directory → keep; else `resolve`, replacing the entry in place by the returned list, or keeping it on `None`. `resolve`: `find_spec`; `None` → not importable; non-empty `submodule_search_locations` → every location's `realpath` inside (else outside refusal with that realpath) → relpaths in `find_spec` order; no locations: `not spec.has_location` → no source file; `.` in entry → submodule; `realpath(spec.origin)` outside → outside refusal; else `None`. Any rewritten relpath containing `$` → the step 1 `$` refusal (spec step 7; C38 pins only its prefix and suffix). `derive`: after the `run` type check, `table["run"] = dict(run)`, `source_entries(table, os.path.realpath(pyproject.parent))`, then `table["run"]["branch"] = False`; the round-trip check is unchanged.

- [ ] **Step 4: Run to verify it passes**

Run: `bash tests/test_testmon.sh`
Expected: `test_testmon.sh: ok`, exit 0.

- [ ] **Step 5: Commit**

```bash
git add .github/scripts/line-coverage-config.py tests/test_testmon.sh
git commit -m "fix(testmon): name package coverage sources by workspace directory (#27)" \
  -m "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
Claude-Session: https://claude.ai/code/session_01UUcb45JrcPuQRR2TgZxRbT"
```

### Task 2: Resolve dotted names without side effects (implements spec §4.1 step 3 fds/exceptions, bytecode paragraph; tests §5.1 C25, C25b, C25c, C26)

Difficulty: subtle (fd save/restore ordering, buffered `sys.stdout`, `SystemExit` outside `Exception`). Effort: 0.15 d. Depends on Task 1.

**Files:**
- Modify: `.github/scripts/line-coverage-config.py` (`resolve`, new `find_spec_quietly`, `main` or `source_entries` for `sys.dont_write_bytecode`)
- Test: `tests/test_testmon.sh` (new cases after Task 1's)

**Interfaces:**
- Consumes: `resolve(entry, key, workspace)` from Task 1.
- Produces: `find_spec_quietly(name: str) -> importlib.machinery.ModuleSpec | None` — `find_spec` with fds 1 and 2 on `/dev/null`; lets exceptions propagate after restoring. `resolve` catches `(Exception, SystemExit)` around it.

- [ ] **Step 1: Write the failing tests** — C25, C25b, C25c, C26 exactly as the spec §5.1 rows, `PYTHONPATH=$S`. C25 also asserts `assert_not_contains "$OUT" Traceback` and `assert_eq 1 "$(wc -l <<<"$OUT")"`. C25b's `src/ex/__init__.py`: `import sys; sys.stderr.write("bye\n"); sys.exit(3)`. C25c's `src/noisy/__init__.py`: `import logging, os, sys` then the four writes in spec order; `$OUT` (stdout and stderr, a pipe under `run_capture`) equals the `kayghd_absent_pkg` refusal exactly. C26 asserts `assert_out` with `run.source` `["src/rp/sub"]` and `[[ ! -e src/rp/__pycache__ ]]`.

- [ ] **Step 2: Run to verify it fails**

Run: `bash tests/test_testmon.sh`
Expected: exit 1; `FAIL:` only for C25 (Python traceback, not the one line), C25b (exit 3 and `bye`), C25c (noise lines in `$OUT`), C26 (`src/rp/__pycache__` exists). Its `run.source` assertion already passes.

- [ ] **Step 3: Implement** — `find_spec_quietly`: `sys.stdout.flush()`, `sys.stderr.flush()`, save fds 1 and 2 with `os.dup`, `os.dup2` a `/dev/null` fd onto both, call `importlib.util.find_spec`; in the `finally`: flush both again, `os.dup2` the saved fds back, close the saved and `/dev/null` fds. The second flush must come before the restore (spec §4.1 step 3: otherwise `out noise` buffered in `sys.stdout` is written after the restore). `resolve` wraps the call in `except (Exception, SystemExit) as exc` → `cannot resolve` refusal with `type(exc).__name__`. Set `sys.dont_write_bytecode = True` before the first resolution.

- [ ] **Step 4: Run to verify it passes**

Run: `bash tests/test_testmon.sh`
Expected: `test_testmon.sh: ok`.

- [ ] **Step 5: Commit**

```bash
git add .github/scripts/line-coverage-config.py tests/test_testmon.sh
git commit -m "fix(testmon): resolve dotted coverage sources without output or bytecode (#27)" \
  -m "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
Claude-Session: https://claude.ai/code/session_01UUcb45JrcPuQRR2TgZxRbT"
```

### Task 3: Move `source_pkgs` into `source`; document the contract (implements spec §4.1 step 6, §4.3 docstring, `testmon.sh` header, README; tests §5.1 C31, C32, C37; §5.2 ruff/black)

Difficulty: routine. Effort: 0.15 d. Depends on Task 2.

**Files:**
- Modify: `.github/scripts/line-coverage-config.py` (`source_entries`, module docstring)
- Modify: `.github/scripts/testmon.sh` (header comment, the `--cov-config` sentence)
- Modify: `README.md` (`### pytest-testmon selection` caller contract, new bullet after the line-only bullet)
- Test: `tests/test_testmon.sh` (new cases after Task 2's)

**Interfaces:**
- Consumes: `source_entries`, `resolve` (Tasks 1-2); `resolve` already takes `key`.

- [ ] **Step 1: Write the failing tests** — C31, C32, C37 exactly as the spec §5.1 rows, `PYTHONPATH=$S`, `assert_out` with the full `run` table (C31 has no `source_pkgs` key; C32 keeps `source_pkgs = ["single"]` and gains `source = ["src/pkg"]`). Review Focus C42: `source_pkgs = ["scripts/w"]`, `mkdir -p scripts/w` → exit 1, `$OUT` exactly `run.source_pkgs: scripts/w is not importable from the job venv (install the project editable)`.

- [ ] **Step 2: Run to verify it fails**

Run: `bash tests/test_testmon.sh`
Expected: exit 1; `FAIL:` only for C31, C32 (`source_pkgs` passed through), C37, C42 (exit 0).

- [ ] **Step 3: Implement** — `source_entries` treats `source_pkgs` with the same per-entry checks under key `run.source_pkgs`, skipping the directory test; entries `resolve` rewrites are appended to `source` (created when absent) after its own entries; `source_pkgs` keeps the entries left as they were, and the key is deleted when none is left. Docstring per spec §4.3: replace "with `run.branch` set to false and nothing else changed" by the contract (branch false; each package-name entry of `run.source` and `run.source_pkgs` named by its directory relative to the directory of `<pyproject.toml>`, as the running interpreter resolves it; `source_pkgs` rewrites land in `source`); add the new refusal causes (not a list or string, `$`, cannot resolve, not importable, outside that directory, no source file, submodule); state it must run under the job venv's interpreter with cwd = that directory. `testmon.sh` header: "a line-only copy of the pyproject coverage settings" → "a line-only copy of the pyproject coverage settings, package sources named by directory". README bullet, spec §4.3 text: "With `coverage` on, each package named in `[tool.coverage.run] source` or `source_pkgs` must import from the job venv to a directory inside the repository, as the editable install of `uv sync` gives. Testmon runs name it by that directory, because pytest-testmon drops the lines of a source named by package. A package that does not resolve that way turns selection off and fails a record run, and so does a dotted submodule. This includes a top-level module at the repository root of a project that is not installed."

- [ ] **Step 4: Run to verify it passes, then the static checks**

Run: `bash tests/test_testmon.sh && uvx ruff check .github/scripts/line-coverage-config.py && uvx black --check -l 100 .github/scripts/line-coverage-config.py`
Expected: `test_testmon.sh: ok`, ruff `All checks passed!`, black `1 file would be left unchanged`; exit 0.

- [ ] **Step 5: Commit**

```bash
git add .github/scripts/line-coverage-config.py .github/scripts/testmon.sh tests/test_testmon.sh README.md
git commit -m "fix(testmon): move source_pkgs coverage sources to directories; document the contract (#27)" \
  -m "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
Claude-Session: https://claude.ai/code/session_01UUcb45JrcPuQRR2TgZxRbT"
```

### Task 4 (orchestrator): local gates, open the PR, then review it

Not an implementer task; no failing-test or implementation steps; no day estimate.

1. Local gates: `bash tests/run.sh` (`tests/run.sh: all 10 file(s) passed`), `uvx --from actionlint-py==1.7.12.25 actionlint` (exit 0), and C14 unchanged (`python3 .github/scripts/line-coverage-config.py pyproject.toml` prints the usage line).
2. `/superpowers:finishing-a-development-branch`, option 2 "Push and create a Pull Request"; body ends `closes #27` (spec front matter) and names the gates run; arm `kayghd:pr-checks-watch` if the repo has checks.
3. `/pr-review-toolkit:review-pr` over `git diff origin/main...HEAD`; post the summary with `gh pr comment <n> --body-file <file>`.
4. `/superpowers:receiving-code-review`: fix confirmed findings on the branch (re-run `bash tests/test_testmon.sh` and the gates), push back with evidence otherwise; push.

Verification: the review summary is a PR comment; every Critical/Important finding is fixed (commit named) or answered with evidence; the gates pass on the PR head. Merging and moving `v2` are out of scope.

### Task 5 (orchestrator runs): marginalia real-suite check on msi (implements spec §5.3)

Not an implementer task. Effort: 0.4 d. Depends on Task 3. Run in the foreground on msi before merge; each pytest run takes about 8 minutes. The commands, verbatim from spec §5.3:

```bash
W=/tmp/kayghd-27-verify; K=/home/jakko/source/repos/KayGHD/.claude/worktrees/agent-a674014fbec3db071
rm -rf "$W"; mkdir -p "$W/m"
git -C ~/source/repos/marginalia fetch -q origin
git -C ~/source/repos/marginalia archive origin/main | tar -x -C "$W/m"
cd "$W/m" && uv sync --locked --extra dev        # editable install of marginalia into $W/m/.venv
git -C "$K" show origin/main:.github/scripts/line-coverage-config.py >"$W/lcc-main.py"
.venv/bin/python "$W/lcc-main.py" pyproject.toml "$W/pkg.toml"                       # today's
.venv/bin/python "$K/.github/scripts/line-coverage-config.py" pyproject.toml "$W/dir.toml"  # patched
export OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMBA_NUM_THREADS=1
base=(-m "not integration and not slow" -q --ci-tmp-data-dir --cov --cov-fail-under=0 --cov-report=)
run() { name=$1 cfg=$2; shift 2; rm -f .testmondata* .coverage*
  .venv/bin/pytest "${base[@]}" --cov-config="$W/$cfg.toml" --cov-report=json:"$W/$name.json" "$@" \
    >"$W/$name.log" 2>&1; echo "$name rc=$? $(tail -1 "$W/$name.log")"; }
run ref pkg -n 8
run ctl dir -n 8
run tm  dir -n 8 --testmon --testmon-noselect
python3 - "$W" <<'PY'
import json, sys
w = sys.argv[1]
r = {n: json.load(open(f"{w}/{n}.json")) for n in ("ref", "ctl", "tm")}
f = {n: d["files"] for n, d in r.items()}
for a, b in (("ctl", "tm"), ("ref", "ctl")):
    assert set(f[a]) == set(f[b]), (a, b, sorted(set(f[a]) ^ set(f[b]))[:10])
    bad = [k for k in f[a] if set(f[a][k]["executed_lines"]) != set(f[b][k]["executed_lines"])
           or f[a][k]["summary"]["covered_lines"] != f[b][k]["summary"]["covered_lines"]]
    assert not bad, (a, b, len(bad), bad[:10])
    print(a, b, "files", len(f[a]), "covered", r[a]["totals"]["covered_lines"],
          r[b]["totals"]["covered_lines"], "statements", r[a]["totals"]["num_statements"])
unexec = {n: sorted(k for k, v in f[n].items()
                    if v["summary"]["num_statements"] and not v["executed_lines"]) for n in f}
assert unexec["ref"] == unexec["ctl"] == unexec["tm"], unexec
print("never-executed files, identical in all three:", unexec["ref"])
assert all(not d["meta"]["branch_coverage"] for d in r.values())
PY
```

Verification (spec §5.3 Expected): (1) `grep -n '"source"' "$W/pkg.toml" "$W/dir.toml"` shows `["marginalia"]` and `["src/marginalia"]`, both with `"branch" = false`; (2) the three `run` lines end with the same passed, failed, skipped and error counts; (3) the Python block exits 0, printing `ctl tm` and `ref ctl` with equal file counts, equal totals and the same statement count; (4) the never-executed-files list is identical in all three. Any difference: stop, keep `$W`, debug before merge. Delete `$W` afterwards. This check discriminates: on the unpatched config the `ctl tm` pair differs (7,030 vs 24,691 covered in the issue's probe).

## Spec coverage

| Spec item | Task |
|---|---|
| §4.1 steps 1, 2, 3 (resolve, None), 4, 5, 7 | 1 |
| §4.1 step 3 (exceptions, `SystemExit`, fds and flushes), `dont_write_bytecode` | 2 |
| §4.1 step 6, `run.source_pkgs` messages | 3 |
| §4.3 `derive` wiring | 1 |
| §4.3 docstring, `testmon.sh` header, README bullet | 3 |
| §4.4 | already committed |
| §5.1 helpers, C1-C4, C6, C22-C24, C27-C30, C33-C36, D1/D4 unchanged, D10-D12 | 1 |
| §5.1 C25, C25b, C25c, C26 | 2 |
| §5.1 C31, C32, C37 | 3 |
| §5.2 ruff, black / `run.sh`, C14 | 3 / 4 |
| §5.3 | 5 |

## Review triage

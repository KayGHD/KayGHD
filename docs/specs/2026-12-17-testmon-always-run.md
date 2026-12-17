---
Date: 2026-12-17
Last revised: 2026-12-17 (spec review r1: s1–s10 triaged)
Status: Plan-ready
Branch: feat/24-testmon-always-run
Roadmap: KayGHD/KayGHD#24 (follows #21, `docs/specs/2026-12-16-testmon-selection.md`)
Effort: about 2 days (see §8)
Depends on: #21, merged as `a8bf8ad` on `main`; caller verification needs a marginalia scratch branch (§5.4)
Origin: issue #24 and the user's ruling (2026-12-17, option C: fix it in the shared workflow); scratch dir `~/.local/state/kayghd-orchestration/KayGHD/24/`
closes: ["#24"]
---

# testmon always-run paths in python-test.yml

## 1. Overview

`python-test.yml` gains one input, `testmon-always-run` (default `''`): newline-separated paths
or bash globs of test files that pytest-testmon cannot select. On a testmon **selected** run
(and only there) the `pytest` step runs pytest twice:

1. **Pass 1, the selection:** today's testmon run (`--testmon-forceselect`, the line-only
   config, `--cov-fail-under=0`), plus one `--ignore=<file>` per always-run file, so those
   files are not collected.
2. **Pass 2, the always-run files:** `--no-testmon`, `--cov-append` with the same line-only
   config and `--cov-fail-under=0`, the caller's `pytest-args`, and the always-run files as
   positional arguments.

Each always-run file runs once. A failure in either pass fails the job. `coverage.json` holds
both passes. On record runs, full runs and every caller without the input, nothing changes:
the files run as part of the suite in the one pytest invocation, exactly as today.

The plan step resolves the input against the tracked files on every event that runs it, and
refuses the input without `testmon: true`, a line that matches no tracked test file, and a
resolved path that pytest could not take as one argument.

## 2. Why this exists

pytest-testmon links a test only to the code that runs in the test's own process (issue #24;
base spec §2, `process_code.py:75`). Two kinds of test are therefore stable for ever and never
selected, whatever a pull request changes:

- guard tests that read source as text or parse it as an AST and import nothing they check
  (marginalia's `tests/test_architecture/`, a directory on marginalia `main`, `gh api`
  this session);
- tests that exercise code only in a child process (marginalia's `tests/test_identity.py`).

The issue records the effect: with pytest-testmon 2.4.2 a selected run reported "no tests
ran" where a plain run had one failure. A guard test exists to catch exactly that PR, so a
selected run that skips it is a hole in the gate, not a slower path. The user ruled (C) that
the shared workflow fixes it, rather than a per-repo conftest hook or accepting the gap.
marginalia's adoption (marginalia#506) waits on this.

## 3. Current state

Verified this session by Read, grep or a command. Line numbers are at `a8bf8ad`
(`origin/main`, this branch's base).

### 3.1 python-test.yml

- Inputs: `testmon` (`:108-117`) and `testmon-data-paths` (`:118-125`) follow `native-module`
  (`:100-107`); `skip-if-tested` is last (`:126-135`). Outputs `testmon-selected` and
  `testmon-line-coverage` (`:136-144`, job-level `:155-157`).
- `Locate this workflow's commit` `if` (`:203`) and `Check out the shared scripts` `if`
  (`:215`) each list `inputs.testmon || inputs.testmon-data-paths != ''`.
- `Testmon plan` (`:423-432`): `if` `G && (inputs.testmon || inputs.testmon-data-paths != '')`
  (G is #20's `steps.tested.outputs.skip != 'true'`); env `TESTMON`, `DATA_PATHS`,
  `INPUTS_JSON`. `Restore testmon data` (`:434-441`). `Testmon decide` (`:443-452`): env
  `MODE`, `REASON`, `PREFIX`, `MATCHED`, `COVERAGE`.
- `pytest` (`:454-572`): env `TESTMON_ARGS` (`:457`). `cov_args=()` then
  `read -ra tm_args <<<"$TESTMON_ARGS"` (`:463-464`); `cov_args` is filled when `COVERAGE` is
  true (`:465-474`). Two invocations: plain, `.venv/bin/pytest "${cov_args[@]}" "${tm_args[@]}"
  ${{ inputs.pytest-args }}` then `exit` (`:475-478`); under the GPU queue, the same words
  after `sh -c '...; exec "$@"' sh` with `0<&0 &` (`:546-549`). The GPU path forwards TERM/INT
  to the queue and its child (`stop`, `:534-540`; traps `:551-552`) and launches with
  `env --default-signal=INT,QUIT` and the step's stdin (comment `:523-530`).
- `Coverage summary` reads `coverage.json` once after pytest (`:574-590`). `Save testmon data`
  runs only in `record` mode on success (`:604-609`). `Record the tested state` takes
  `SELECTION` from `steps.testmon-decide.outputs.selection || 'full'` (`:635`).

### 3.2 .github/scripts/testmon.sh

- `plan` (`:102-138`): refuses `DATA_PATHS` without `TESTMON=true` (`:105-107`), refuses a venv
  without the `testmon` module (`:108-109`), builds `prefix` from `INPUTS_JSON` (`:111-114`),
  picks the mode by event (`:116-134`), and writes `mode`, `reason`, `prefix`, `key` in one
  append (`:136-137`).
- Data-path matching is bash `[[ $path == $glob ]]` over `git diff --name-only -z` paths
  (`force_full_reason`, `:63-100`); `trim` (`:54-58`) strips blanks from each line.
- `decide` (`:173-228`) writes `selected`, `selection`, `line-coverage`, `pytest-args` in one
  append plus one summary line (`emit`, `:142-146`). The only `selected=true` outcome is the
  last line (`:226-227`): `--testmon-forceselect$cfg_args`, where `cfg_args` is
  ` --cov-config=$RUNNER_TEMP/kayghd-testmon/coverage.toml --cov-fail-under=0` when
  `COVERAGE=true` (`:176-180`).

### 3.3 Tests and checks

- `tests/run.sh` runs every `tests/test_*.sh` and `tests/check-*.sh` (`:7`, `:12-14`): 9 files
  at `a8bf8ad` (`ls tests`).
- `tests/test_testmon.sh`: plan cases P1–P12 run `run_plan` (`:72-78`) in a plain or git
  sandbox; P9 pins exactly 4 plan output lines (`:248-249`); decide cases D1–D9b; D6d pins 4
  decide output lines and 1 summary line (`:475-476`); S1/S2 run the extracted `pytest` step
  with a stub `.venv/bin/pytest` (`run_pytest_step`, `:540-553`; `extract_run`,
  `tests/lib.sh:77-96`).
- `tests/check-skip-additive.sh` (`BASELINE=5bf399f`, `:32`) pins python-test.yml's testmon
  additions as constants: `LOCATE_IF` (`:68-71`), `TEST_SHARED_IF` (`:72-76`),
  `TESTMON_INPUTS` (`:94-113`, placed `offset` after `native-module`, `:377-384`),
  `TESTMON_PRE_PYTEST` (`:137-168`), `PYTEST_ENV_ADDED` (`:181-185`) and the pytest `run`
  edits `PYTEST_RUN_EDITS` (`:188-195`), applied by `expected_pytest` (`:297-312`). The
  baseline pytest `run` holds `.venv/bin/pytest "${cov_args[@]}" ${{ inputs.pytest-args }}`
  twice and `if [[ "$GPU_LOCK" != true ]]; then` once (grep of `git show 5bf399f:…`).
- `tests/check-shared-steps.sh` compares `Locate this workflow's commit` and `Check out the
  shared scripts` across workflows key for key except `if` (header `:1-5`), so widening their
  `if` does not touch it.

### 3.4 pytest-testmon 2.4.2 (sdist unpacked at `/tmp/t24src/pytest_testmon-2.4.2/`, read, not run)

- `TestmonSelect.pytest_ignore_collect` returns True for a file in `deselected_files`, the
  files whose tests are all stable (`testmon/pytest_testmon.py:617`, `:631-635`). A file named
  on the command line is collected, but its stable tests are deselected by name
  (`:609-616` comment, `:665-672`). So neither a marker nor a positional argument makes a
  stable file run under `--testmon-forceselect`. One invocation cannot run a testmon selection
  and an unconditional set together.
- `--no-testmon` turns testmon off before any other check
  (`_get_notestmon_reasons`, `testmon/configure.py:24-26`; option `pytest_testmon.py:87-95`).
  Without any testmon option it is off anyway ("not mentioned", `configure.py:28-38`).
- Exit 5 to 0: when testmon deselected anything and the session would end with
  `NO_TESTS_COLLECTED`, it sets `ExitCode.OK` (`pytest_testmon.py:688-695`).
- After collection, `sync_db_fs_tests` forgets only tests of files that were collected or of
  plan files with no stable tests; a file that exists and has stable tests but was not
  collected keeps them (`testmon/testmon_core.py:549-590`, docstring `:550-562`).

### 3.5 pytest 9.2.0 and pytest-cov 7.1.0 (wheels unpacked under `/tmp/t24src/`, read)

- `--ignore` paths are made absolute against the invocation directory and compared with each
  collection path (`_pytest/main.py:448-453`).
- A `.py` file given on the command line is collected whatever `python_files` says
  (`_pytest/python.py:215-226`: the pattern check is skipped for `isinitpath`). The
  `python_files` default is `["test_*.py", "*_test.py"]` (`_pytest/python.py:96-101`).
- `testscollected = len(items)` after `pytest_collection_modifyitems` (`_pytest/main.py:875-885`),
  so tests removed by `-m` count as not collected, and the session exits
  `NO_TESTS_COLLECTED` (5) when none is left and none failed (`_pytest/main.py:389-392`).
- `--cov-append`: "Do not delete coverage but append to current" (`pytest_cov/plugin.py:154-157`).
  The single-process controller and the xdist controller both skip `cov.erase()` under it
  (`pytest_cov/engine.py:259-260`, `:309-310`); the finish step loads the data file and
  combines into it (`engine.py:273-276`).

### 3.6 Callers

- marginalia `main`: `[tool.pytest.ini_options] testpaths = ["tests"]` and no `python_files`
  (`gh api …/pyproject.toml`, lines 105-119); `test.yml` `pytest-args` is
  `-m "not integration and not slow" -rA -n 8 --ci-tmp-data-dir` (base spec §3.7): options
  only, no test paths.
- No KayGHD repository sets `testmon: true` (`gh search code "testmon: true" --owner KayGHD`
  returned `[]` this session; code search covers default branches only).

## 4. Desired state

### 4.1 Input

Appended after `testmon-data-paths` in `on.workflow_call.inputs` (so `skip-if-tested` stays
last):

```yaml
      testmon-always-run:
        description: >
          With testmon, newline-separated paths or globs of test files that testmon cannot
          select (tests that read source as text, tests that run code only in a child
          process). On a selected run they run in a second pytest pass without testmon;
          on every other run they run with the suite. Bash pattern rules: * also matches /,
          and a directory names the test files under it.
        required: false
        type: string
        default: ''
```

No new output. `testmon-selected` and `testmon-line-coverage` keep their meaning: a selected
run with always-run files is still a subset of the suite and still line-only.

### 4.2 Steps

1. `Locate this workflow's commit` and `Check out the shared scripts`: each `if` gains
   `|| inputs.testmon-always-run != ''` right after `inputs.testmon-data-paths != ''`. Nothing
   else changes. Needed so that the input set without `testmon` reaches the refusal in `plan`.
2. `Testmon plan`: `if` becomes
   `${{ G && (inputs.testmon || inputs.testmon-data-paths != '' || inputs.testmon-always-run != '') }}`;
   env gains `ALWAYS_RUN: ${{ inputs.testmon-always-run }}`.
3. `Testmon decide`: env gains `ALWAYS_RUN_FILES: ${{ steps.testmon-plan.outputs.always-run }}`.
4. `pytest`: env gains
   `ALWAYS_RUN_ARGS: ${{ steps.testmon-decide.outputs.always-run-args }}` and
   `ALWAYS_RUN_PATHS: ${{ steps.testmon-decide.outputs.always-run-paths }}`. In `run`, right
   before `if [[ "$GPU_LOCK" != true ]]; then` (after the `cov_args` block, so it sees the
   final `cov_args`):

   ```bash
   pytest_cmd=(.venv/bin/pytest "${cov_args[@]}" "${tm_args[@]}")
   if [[ -n "$ALWAYS_RUN_PATHS" ]]; then
     pytest_cmd=(bash .kayghd-ci/.github/scripts/testmon-passes.sh "${#cov_args[@]}" "${cov_args[@]}")
   fi
   ```

   and both invocations change from `.venv/bin/pytest "${cov_args[@]}" "${tm_args[@]}"
   ${{ inputs.pytest-args }}` to `"${pytest_cmd[@]}" ${{ inputs.pytest-args }}`. With
   `ALWAYS_RUN_PATHS` empty, pytest gets exactly today's argv (S1/S2 pin it). A comment above
   the block: `# With testmon-always-run on a selected run, testmon-passes.sh runs the
   selection, then the always-run files without testmon.`

No step is added or reordered. `Coverage summary`, the reports upload, `Save testmon data` and
the #20 record steps are unchanged: they read the step's exit status and `coverage.json`,
which now covers both passes.

Why the helper is a script and not shell in the step: under the GPU lock the queued command is
`exec`ed by `sh` (`python-test.yml:546-549`), so a bash function cannot be the command; and the
two-pass exit rule (§4.5) is logic worth a unit test, which the house style keeps out of a
driver.

The background launch with `env --default-signal`, `0<&0` and a TERM/INT forward then exists
twice: in the step's GPU path and in `testmon-passes.sh`. It stays so. Routing the no-input
path through the script would change today's step for every `@v2` caller, which the additive
rule forbids, and the step's copy is pinned by `check-skip-additive.sh`.

### 4.3 `testmon.sh plan`: validate and resolve

Order in `plan`, after the `DATA_PATHS` refusal (`:105-107`) and before the import check:

1. `TESTMON != true` while `ALWAYS_RUN` is non-empty → `::error::testmon-always-run is set but
   testmon is not true`, exit 1. Same rule and wording pattern as `testmon-data-paths` (P1).

After the import check, before the mode:

2. When `ALWAYS_RUN` is empty (no non-blank line), `files` is empty and `git` is not called.
   Every caller without the input keeps today's plan, git calls included.
3. Otherwise list the tracked files with `git -c core.quotePath=false ls-files -z`. A failure
   → `::error::testmon-always-run: cannot list tracked files (<git's message>)`, exit 1.
4. Keep only test files: basename matching `test_*.py` or `*_test.py`, pytest's
   `python_files` default (§3.5). This keeps `conftest.py`, `__init__.py` and helpers out:
   pytest would collect any `.py` named on the command line (§3.5), and `--ignore` of a
   `conftest.py` would drop it for the rest of pass 1. A caller with a custom `python_files`
   names files that match the default, or the line is refused (step 6).
5. Each non-blank line `L` of `ALWAYS_RUN` (trimmed with `trim`, trailing `/` removed) matches
   a test file `F` when `[[ $F == $L ]] || [[ $F == $L/* ]]`: a file, a glob (bash rules, `*`
   crosses `/`, as for data paths) or a directory.
6. A line that matches no test file → `::error::testmon-always-run: <L> matches no tracked
   test file (test_*.py or *_test.py)`, exit 1. The error names the line; checking every line
   on every run is what keeps a renamed or deleted guard file from silently dropping out.
7. A matched file containing whitespace → `::error::testmon-always-run: <F> contains
   whitespace`, exit 1 (the outputs are word-split, §4.4, as `$RUNNER_TEMP` is in #21's
   decide). A matched file starting with `-` → `::error::testmon-always-run: <F> starts with
   -`, exit 1 (pytest would read it as an option).
8. `always-run` = the matched files, each once, in `git ls-files` order, joined by one space.

The plan's one append (`:136-137`) gains `always-run=<list>` as a fifth line, on every mode.
Validation runs on every event that runs `plan` (record, select, full), so a stale path fails
a push or a scheduled run as loudly as a pull request.

### 4.4 `testmon.sh decide`: the always-run arguments

`decide` reads `ALWAYS_RUN_FILES` and its one append gains two lines, `always-run-args` and
`always-run-paths` (`emit` takes two more arguments). Both are empty on every row of the
#21 decide table except the two `selected=true` rows. There, with `ALWAYS_RUN_FILES`
non-empty:

| `COVERAGE` | `pytest-args` (pass 1) | `always-run-args` (pass 2) | `always-run-paths` |
|---|---|---|---|
| `true` | `--testmon-forceselect <cfg> --cov-fail-under=0 --ignore=<f1> --ignore=<f2> …` | `--no-testmon --cov-append <cfg> --cov-fail-under=0` | `<f1> <f2> …` |
| `false` | `--testmon-forceselect --ignore=<f1> …` | `--no-testmon` | `<f1> <f2> …` |

`<cfg>` is the same `--cov-config=$RUNNER_TEMP/kayghd-testmon/coverage.toml` word (§3.2). With
`ALWAYS_RUN_FILES` empty the selected rows are exactly today's, with both new outputs empty.

The selected run writes a second summary line after its existing one:
`testmon: always-run, outside the selection and without testmon (<n> file(s)): <f1>, <f2>, …`.
Every other row writes its one line as today.

Decisions in this table, with reasons:

- **Excluded from pass 1 with `--ignore`, not `--deselect`.** `--ignore` keeps the files out
  of collection (`_pytest/main.py:448-453`), so their import side effects and any collection
  error happen once, in pass 2. `--deselect` would still import them in pass 1 and report a
  collection error in both passes, and it sets testmon's `narrowed()` (`pytest_testmon.py:552-561`).
  `--ignore-glob` is not needed: `plan` already resolved the globs to files.
- **What `--ignore` does to testmon's database:** nothing that outlives the run. A selected
  run never saves `.testmondata` (`Save testmon data` runs only in `record` mode,
  `python-test.yml:604-609`). Within the run, an ignored file with stable tests keeps them
  (`testmon_core.py:549-590`). Record runs pass no `--ignore`, so the saved record still
  fingerprints the always-run tests; they stay stable and testmon would deselect them anyway.
- **`--no-testmon` in pass 2** although no testmon option is passed: it wins over any testmon
  option a caller's `pytest-args` or `addopts` might carry (`configure.py:24-26`), so pass 2
  never selects and never touches `.testmondata`.
- **Coverage: same line-only config, `--cov-append`, floor off.** Pass 1 erases and writes
  `.coverage` and `coverage.json`; pass 2 appends to `.coverage` and rewrites `coverage.json`
  and the terminal report from the union (`engine.py:259-260,309-310,273-276`), with or
  without xdist. Both passes use the one derived config, so both record line data only; mixing
  in branch data would make the combine fail (my reading of coverage.py's data model, not run
  here; the design avoids the case rather than relying on it). `--cov-fail-under=0` on pass 2
  because its report is the run's total and the floor is off on selected runs (base spec §4.5).
  Diff coverage then sees the always-run tests' in-process lines.
- **`selection` stays `partial`, `selected` stays `true`.** The always-run files make the run
  bigger, not whole. #20's record and the ratchet skip are unchanged.
- **Editing the list resets selection until the next record.** `plan` hashes the whole
  `INPUTS_JSON` into the cache prefix (`testmon.sh:111-112`), so a caller that changes its
  `testmon-always-run` lines has no record under the new prefix, and its pull requests run the
  whole suite until a record run saves one. That is the safe direction, and the same as for any
  other input change; the README says so (§4.7).
- **`testmon-data-paths` is unchanged.** A data-path hit makes `mode=full` in `plan`, `decide`
  takes the full row, both new outputs are empty, and the files run with the suite.
- **Record and full runs:** both new outputs empty, `pytest_cmd` is today's command, one
  invocation, the files run once as part of the suite. Nothing changes.

### 4.5 New script: `.github/scripts/testmon-passes.sh`

```
testmon-passes.sh <n> <coverage word 1> … <coverage word n> <caller pytest-args…>
```

Reads `TESTMON_ARGS`, `ALWAYS_RUN_ARGS` and `ALWAYS_RUN_PATHS` from the environment (each
word-split with `read -ra`, as the step splits `TESTMON_ARGS`). Run from the workspace root.

1. Refuse, `::error::usage: testmon-passes.sh <n> <n coverage words> <pytest args...>` and exit
   1, when `<n>` is not a whole number, fewer than `n` words follow it, or `ALWAYS_RUN_PATHS`
   is empty.
2. Pass 1: `.venv/bin/pytest <cov words> <TESTMON_ARGS words> <caller words>`, the order the
   step uses today, so pass 1's argv equals what pytest gets without the input plus the
   `--ignore` words.
3. Pass 2, always run after pass 1 unless the step was cancelled (step 6):
   `.venv/bin/pytest <cov words> <ALWAYS_RUN_ARGS words> <caller words> <ALWAYS_RUN_PATHS words>`.
   The paths go last, after every option word.
4. Exit status:
   - pass 1 exit 5 (no tests collected) counts as 0, with the log line
     `testmon: pass 1 selected no tests; the always-run pass decides`. Pass 1's set is the
     testmon selection minus the always-run files, and an empty one is a legitimate outcome:
     testmon already turns it into 0 when it deselected anything (§3.4), and this covers the
     rest, the base spec's open risk 3 (exit 5 under xdist) included, for runs with the input;
   - pass 2 exit 5 stays a failure, with `::error::testmon-always-run: the always-run pass
     collected no tests; its files hold no test that the caller's -m and -k select`. The
     caller named those files to run; none running means the input or the marker expression
     is wrong. Fail loud;
   - the script exits with pass 1's status when that is non-zero (after the 5→0 rule), else
     with pass 2's. Before exiting it logs `testmon: pass 1 exit <a>, pass 2 exit <b>`, the
     statuses pytest returned, before the 5→0 rule. Before launching each pass it logs
     `testmon: pass <k>: .venv/bin/pytest <words>`, each word through `printf %q`: pytest does
     not print its own argv, and §5.4 reads both commands from the job log. R1 asserts both
     command lines.
5. Each pass is launched as `env --default-signal=INT,QUIT .venv/bin/pytest … 0<&0 &` and
   waited for, the way the step launches the GPU queue (`python-test.yml:523-530,546-549`):
   pytest keeps the step's stdin and default INT/QUIT handling although it is a background
   job. Each status is captured as `rc=0; wait "$pid" || rc=$?`, so `set -e` never ends the
   script on a failing pass: pass 2 and the exit rule still run.
6. Traps: on TERM or INT the script sends TERM to the running pytest, waits for it with
   `wait "$pid" || true` (so `set -e` cannot turn the trap's own `wait` status into the exit
   code), and exits 143 for TERM or 130 for INT, without starting pass 2. Under the GPU lock the script is the queue's direct
   child, which `stop` signals (`python-test.yml:534-540`); without the forward, pytest would
   outlive a cancelled job.

The script has `set -euo pipefail`, constants for nothing, and a header comment stating this
contract (no issue numbers, per the docstring rules).

### 4.6 The additive check: `tests/check-skip-additive.sh`

`BASELINE=5bf399f` stays; the allow-list grows, as #21 extended it (base spec §4.9). Exactly:

- `TESTMON_INPUTS` gains `testmon-always-run` with the §4.1 mapping, after `testmon-data-paths`
  (the existing `offset` rule places it 3 after `native-module`).
- `LOCATE_IF` and `TEST_SHARED_IF` gain `|| inputs.testmon-always-run != ''` (§4.2 step 1).
- `TESTMON_PRE_PYTEST`: `Testmon plan`'s `if` and `env.ALWAYS_RUN`; `Testmon decide`'s
  `env.ALWAYS_RUN_FILES` (§4.2 steps 2–3).
- `PYTEST_ENV_ADDED` gains `ALWAYS_RUN_ARGS` and `ALWAYS_RUN_PATHS`.
- `PYTEST_RUN_EDITS` becomes: `cov_args=()\n` → `cov_args=()\nread -ra tm_args
  <<<"$TESTMON_ARGS"\n` (1, unchanged); `.venv/bin/pytest "${cov_args[@]}" ${{ inputs.pytest-args }}`
  → `"${pytest_cmd[@]}" ${{ inputs.pytest-args }}` (2); and `if [[ "$GPU_LOCK" != true ]]; then`
  → the §4.2 step 4 comment and block followed by that line (1), indented like the baseline
  line. The floor-comment edit stays.
- The header's assertion list names the new input, the widened `if`s, the env additions and
  the `pytest_cmd` edit.

`check-shared-steps.sh` needs no change (it drops `if`, §3.3).

### 4.7 README

`### pytest-testmon selection` (`README.md:137`) gains:

- a table row: `testmon-always-run` (input) | string, `''` | the §4.1 description, plus
  "Setting it without `testmon` fails the job; a line that matches no tracked test file fails
  the job on every event";
- in the Select bullet: on a selected run the always-run files are left out of the selection
  (`--ignore`) and run afterwards in a second pytest pass with `--no-testmon` and
  `--cov-append`; a failure in either pass fails the job; the summary lists them;
- caller contract lines: when `testmon-always-run` is set, `pytest-args` holds options only
  (a test path in it would widen pass 2 to that path, so its tests could run twice; documented,
  not refused, as `-k` with selection is, base spec §4.8); always-run files must match
  `test_*.py` or `*_test.py`; the always-run pass takes the caller's `pytest-args` whole,
  `-m`, `-k` and `-n` included;
- caller contract: the record key's prefix hashes every input (`toJSON(inputs)`,
  `testmon.sh:111-112`), so editing the `testmon-always-run` list, like any input change,
  leaves no matching record: pull requests run the whole suite until the next record run;
- runner contract, appended to the line at `README.md:162`: when `testmon-always-run` is set,
  `git` must be able to list the workspace's tracked files on every event (the plan step fails
  otherwise, §4.3 step 3, where today a git fault only turns a pull request into a whole-suite
  run), and `env` must support `--default-signal` (GNU coreutils 8.31 or later: coreutils
  `NEWS`, the 8.31 section), which `testmon-passes.sh` uses on every selected
  run, not only under the GPU lock.

The opt-in sentence at `README.md:139` ("a caller that sets neither input below runs the same
steps as before") becomes "a caller that sets none of the inputs below runs the same steps as
before", since there are three.

The section is overlap-exempt (profile).

## 5. Validation

### 5.1 `tests/test_testmon.sh` additions

Plan (`run_plan`, git sandbox from `mk_pr_repo` unless stated):

| Id | Setup | Expected |
|---|---|---|
| A1 | `TESTMON=false`, `ALWAYS_RUN=tests/test_a.py` | exit 1; `::error::testmon-always-run is set but testmon is not true`; `$GITHUB_OUTPUT` empty |
| A2 | tracked `tests/arch/test_g.py`, `tests/arch/conftest.py`, `tests/arch/__init__.py`, `tests/arch/helper.py`, `tests/test_identity.py`, `tests/test_other.py`; `ALWAYS_RUN=$'tests/arch/\n  tests/test_identity.py  \n\n'` | exit 0; `always-run=tests/arch/test_g.py tests/test_identity.py`; `mode=select` (merge changes `src/m.py` only) |
| A3 | as A2, `ALWAYS_RUN=$'tests/arch/*\ntests/arch/test_g.py'` | `always-run=tests/arch/test_g.py` (glob crosses `/`, duplicate once) |
| A4 | as A2, a second line `tests/gone_test.py` (not tracked) | exit 1; message names `tests/gone_test.py` and `matches no tracked test file`; no outputs |
| A5 | as A2, `ALWAYS_RUN=tests/arch/conftest.py` | exit 1 (not a test file) |
| A6 | `tests/test_new.py` present in the worktree, untracked; `ALWAYS_RUN=tests/test_new.py` | exit 1 (tracked files only) |
| A7 | tracked `tests/test_a b.py`, `ALWAYS_RUN='tests/test_a b.py'` | exit 1; `contains whitespace` |
| A8 | tracked `-x/test_y.py` added with `git add -- -x/test_y.py`, `ALWAYS_RUN='-x/*'` | exit 1; `starts with -` |
| A9 | `GITHUB_EVENT_NAME=push` and `schedule` with A2's tree and input | `mode=full` / `record`; `always-run` as A2 (validated and resolved on every event) |
| A10 | `ALWAYS_RUN` empty, a non-git sandbox (as P3) | exit 0; `always-run=` present and empty; no `git` call needed |
| A11 | non-git sandbox, `ALWAYS_RUN=tests/test_a.py` | exit 1; `cannot list tracked files` |
| P9 (changed) | as today | exactly 5 output lines: `mode`, `reason`, `prefix`, `key`, `always-run` |

Decide (`run_decide`, `decide_ws touch .testmondata`, `MATCHED=${DPFX}20261208-1-1`):

| Id | Setup | Expected |
|---|---|---|
| E1 | `MODE=select`, `ALWAYS_RUN_FILES='tests/a_test.py tests/test_b.py'` | `selected=true`, `selection=partial`, `line-coverage=true`; `pytest-args=--testmon-forceselect $(cfg_args) --ignore=tests/a_test.py --ignore=tests/test_b.py`; `always-run-args=--no-testmon --cov-append $(cfg_args)`; `always-run-paths=tests/a_test.py tests/test_b.py`; summary is exactly two lines, the D4 line then `testmon: always-run, outside the selection and without testmon (2 file(s)): tests/a_test.py, tests/test_b.py` |
| E2 | E1 with `COVERAGE=false` | `pytest-args=--testmon-forceselect --ignore=tests/a_test.py --ignore=tests/test_b.py`; `always-run-args=--no-testmon` |
| E3 | `MODE=record`, `ALWAYS_RUN_FILES` as E1 | as D1; `always-run-args=` and `always-run-paths=` empty; one summary line |
| E4 | `MODE=full`, and `MODE=select` with a 9-day record (D5), each with E1's files | as D2 / D5; both new outputs empty |
| E5 | E1 with `ALWAYS_RUN_FILES=` | exactly D4's outputs, both new outputs empty, one summary line |
| D6d (changed) | as today | 6 output lines, 1 summary line |

Step (`run_pytest_step`, extended with `ALWAYS_RUN_PATHS` and `ALWAYS_RUN_ARGS` arguments; the
sandbox gets `.kayghd-ci/.github/scripts` as a symlink to `$REPO_DIR/.github/scripts`; the
stub pytest appends one line per call):

| Id | Setup | Expected |
|---|---|---|
| S1, S2 | as today, `ALWAYS_RUN_PATHS=` | unchanged expectations: one call, today's argv |
| S3 | `TESTMON_ARGS='--testmon-forceselect --ignore=tests/test_g.py'`, `ALWAYS_RUN_ARGS=--no-testmon`, `ALWAYS_RUN_PATHS=tests/test_g.py`, `COVERAGE=false` | two calls: `[--testmon-forceselect][--ignore=tests/test_g.py][-m][not slow][-rA]` then `[--no-testmon][-m][not slow][-rA][tests/test_g.py]` |

### 5.2 `tests/test_testmon_passes.sh` (new, `tests/lib.sh` style)

A stub `.venv/bin/pytest` in the sandbox appends `printf '[%s]' "$@"` plus a newline to
`$SANDBOX/calls`, reads its exit status for call `k` from `FAKE_RC_<k>` (default 0), and, with
`FAKE_SLEEP=1`, writes its pid to `$SANDBOX/pid`, traps TERM to write `$SANDBOX/got-term`,
kill its sleep and exit, and runs `sleep 30 & wait` (a shell runs a trap only once a foreground command returns,
so a bare `sleep` would delay the trap by its whole length). Common setup: `ALWAYS_RUN_PATHS=tests/test_g.py`, `ALWAYS_RUN_ARGS='--no-testmon
--cov-append'`, `TESTMON_ARGS='--testmon-forceselect --ignore=tests/test_g.py'`, argv
`3 --cov --cov-report=json:coverage.json --cov-report=term-missing:skip-covered -m 'not slow' -rA`.

| Id | Setup | Expected |
|---|---|---|
| R1 | all exits 0 | exit 0; line 1 `[--cov][--cov-report=json:coverage.json][--cov-report=term-missing:skip-covered][--testmon-forceselect][--ignore=tests/test_g.py][-m][not slow][-rA]`; line 2 `[--cov][--cov-report=json:coverage.json][--cov-report=term-missing:skip-covered][--no-testmon][--cov-append][-m][not slow][-rA][tests/test_g.py]`; output contains the line `testmon: pass 1: .venv/bin/pytest --cov --cov-report=json:coverage.json --cov-report=term-missing:skip-covered --testmon-forceselect --ignore=tests/test_g.py -m not\ slow -rA` and the matching `testmon: pass 2: …` line (words as `printf %q` writes them), and `testmon: pass 1 exit 0, pass 2 exit 0` |
| R2 | `FAKE_RC_1=1` | exit 1; two calls (pass 2 still runs) |
| R3 | `FAKE_RC_2=1` | exit 1 |
| R4 | `FAKE_RC_1=5` | exit 0; output contains `pass 1 selected no tests` and `testmon: pass 1 exit 5, pass 2 exit 0` (the raw status) |
| R5 | `FAKE_RC_2=5` | exit 5; output contains `::error::testmon-always-run: the always-run pass collected no tests` |
| R6 | `FAKE_RC_1=2`, `FAKE_RC_2=1` | exit 2 |
| R7 | argv `0 -rA` | exit 0; line 1 `[--testmon-forceselect][--ignore=tests/test_g.py][-rA]` |
| R8 | argv `x -rA`; argv `4 --cov`; `ALWAYS_RUN_PATHS=` | each exit 1 with the usage error; no call |
| R9 | `FAKE_SLEEP=1`; the script started in the background, TERM sent to it once `$SANDBOX/pid` exists | script exits 143; `$SANDBOX/got-term` exists; `calls` has one line |
| R9b | as R9, the script launched as `env --default-signal=INT bash …/testmon-passes.sh … &` (a background job of a non-interactive shell starts with INT ignored, and bash cannot trap a signal ignored on entry), INT sent in place of TERM | script exits 130; `$SANDBOX/got-term` exists (pytest gets TERM); `calls` has one line |
| R10 | `echo hello \|` the script, stub also copies stdin to `$SANDBOX/stdin` | `$SANDBOX/stdin` is `hello` (stdin reaches pass 1) |

### 5.3 Static checks

- `tests/check-skip-additive.sh` → `ok` with §4.6. Negative probe by hand, not committed: drop
  `|| inputs.testmon-always-run != ''` from `Testmon plan`'s `if` → a `python-test.yml: (2)`
  failure naming that step.
- `tests/check-shared-steps.sh` → `ok`, unchanged.
- `uvx --from actionlint-py==1.7.12.25 actionlint` → exit 0, no new ignore.
- `bash tests/run.sh` → `tests/run.sh: all 10 file(s) passed` (9 today, plus
  `test_testmon_passes.sh`).

### 5.4 Caller verification (marginalia, real suite; how, not done here)

A behaviour change here is verified from a caller's run (profile). The adoption branch
`ci/506-testmon-selection` stays draft and untouched. A scratch branch
`ci/testmon-always-run-pilot` in `KayGHD/marginalia`, built from current `origin/main` right
before the runs and never merged, set up as the base spec's §5.3 pilot (pytest-testmon in the
dev extra and the lock; `workflow_dispatch:`; the `testmon-outputs` job; `coverage-gates`
skipped on `testmon-line-coverage == 'true'`) plus:
`uses: KayGHD/KayGHD/.github/workflows/python-test.yml@feat/24-testmon-always-run`,
`testmon: true`, the base spec's data paths, and
`testmon-always-run: |` with `tests/test_architecture` and `tests/test_identity.py`. Load
`penstock:gpu-run-serialization` first (shared runner host). Stages:

- **W0 baseline:** a draft PR from a branch off the scratch branch that drops the three testmon
  inputs. Keep its `-rA` lines (`gh run view --log`) as the baseline: every
  `PASSED tests/test_architecture/…` and `PASSED tests/test_identity.py::…` id appears once.
- **W1 record:** `gh workflow run test.yml --ref ci/testmon-always-run-pilot`. Green; one pytest
  invocation; the always-run ids appear once, as in W0; the summary has no always-run line.
- **W2 selected PR:** a behaviour-neutral edit inside a function body of a `src/marginalia`
  module that W1's `coverage.json` lists as executed (base spec V2 rule). Expect: the summary's
  second testmon line lists the resolved files; the log shows the script's two
  `testmon: pass <k>: .venv/bin/pytest …` lines (§4.5), the first with
  `--ignore=tests/test_architecture/…` words, the second with `--no-testmon --cov-append` and
  the paths last; each always-run test id appears exactly once in the job's
  `-rA` lines, after pass 1's summary line; `coverage.json` has `meta.branch_coverage ==
  false`; outputs line `testmon-selected=true`; the #20 record's `preimage.selection` is
  `partial`. Record pass 2's wall time (its pytest timing line), since xdist start-up on a few
  files is not measured anywhere else.
- **W3 the missed failure (positive control):** a PR, stacked on W2's, that breaks one
  architecture guard from a `src/` change only: `import transformers` under an `if False:` in
  a function body of a `src/marginalia` module, which
  `tests/test_architecture/test_no_worker_side_imports.py` refuses (its scan is `ast.walk`,
  which descends into function bodies and dead branches: that file's `:94`, and its control
  case `"def f():\n    import torch\n"` at `:161`). The branch never runs, so no selected
  test meets a `ModuleNotFoundError` (transformers is not in marginalia's light client env).
  It is a selected run (no force-full path). Expect the job red, the failing test reported by
  pass 2, and exactly `testmon: pass 1 exit 0, pass 2 exit 1` in the log: pass 1 green and
  pass 2 red is what proves the always-run pass caught it. Any other pair makes W3
  inconclusive; stop and debug. Without this change that PR was green (the issue's
  reproduction).
- **W4 data-path PR:** as base spec V3. Expect one pytest invocation, no `--ignore`, the
  always-run ids once, and both new decide outputs empty.

The pilot's two lines are a representative set, not the adoption's list: marginalia has
source-reading guards outside `tests/test_architecture`, and which files its always-run list
names is marginalia#506's to settle.

Close the PRs, delete the branches and the scratch cache entry afterwards. marginalia runs
without `gpu-lock`, so the GPU-lock branch of the step is covered by S1–S3 (same
`pytest_cmd`), R9, R9b, R10 and the additive check's text pin, not by a caller run.

## 6. Out of scope

- marginalia's adoption (marginalia#506, branch `ci/506-testmon-selection`, stays draft).
- Moving the `v2` tag; that happens after the merge, per the profile.
- A per-repo conftest hook (rejected by the user's ruling C).
- Running always-run files outside testmon on record runs: there they are part of the suite.
- Reading a caller's `python_files`: the default patterns are the contract (§4.3 step 4).
- Parsing `pytest-args` to drop `-n` or refuse test paths: the workflow never parses it (§4.7).

## 7. Design questions

Every question the issue and the brief list is settled; none blocks the plan.

| # | Question | Resolution |
|---|---|---|
| 1 | One pytest invocation or two? | Two (§4.4, §4.5). One cannot work: under `--testmon-forceselect` a stable file is not collected, and a named one has its stable tests deselected (§3.4). |
| 2 | How are the files kept out of the testmon pass, and what does that do to testmon's database? | `--ignore=<file>` per resolved file (§4.4). No effect beyond the run: selected runs never save `.testmondata`, and within the run an ignored file with stable tests keeps them (§3.4). |
| 3 | Does pass 2 take the caller's `-n`? | Yes: pass 2 takes `pytest-args` whole, because it also carries options the suite needs (marginalia's `--ci-tmp-data-dir`), and the workflow never parses it. The xdist start-up cost on a few files is measured in W2, not assumed. |
| 4 | Validation | `plan` refuses the input without `testmon: true` (A1), a line that matches no tracked test file (A4–A6), whitespace and a leading `-` (A7, A8), on every event (A9). |
| 5 | #20's `partial` record | Unchanged: the run is still selected, `selection=partial` (§4.4). |
| 6 | `testmon-data-paths` | Unchanged: a data-path hit is a full run and the files run with the suite (§4.4, W4). |
| 7 | Record and full runs | Unchanged: one invocation, the files run once in the suite (E3, E4, W1, W4). |
| 8 | Summary | A second line on selected runs names the files as always-run (E1). |
| 9 | Coverage of pass 2 | `--cov-append`, same line-only config, `--cov-fail-under=0`; `coverage.json` is rewritten from both passes (§4.4, §3.5). |
| 10 | `-m` and `pytest-args` in pass 2 | Applied whole; a test path in `pytest-args` is a documented caller-contract item, not refused (§4.7). |
| 11 | Pass 1 selects nothing (exit 5) | Counts as passed; pass 2 decides (§4.5, R4). Pass 2 exit 5 fails the job (R5). |
| 12 | Does adding the input change `toJSON(inputs)`, and so every testmon caller's record prefix? | Not verified whether defaulted inputs appear in `toJSON(inputs)`. If they do, every testmon caller runs full PRs until its next record, which is the safe direction. No caller sets `testmon: true` today (§3.6), so it affects none. Editing a caller's always-run list later has the same effect, by design (§4.4), and the README says so (§4.7). |

## 8. Build sequence

| Phase | Work | Size |
|---|---|---|
| 1 | `tests/test_testmon.sh`: A1–A11, P9 change, E1–E5, D6d change, S3 (red) | 0.25 d |
| 2 | `testmon.sh` `plan` (§4.3) and `decide` (§4.4), header comment updated; to green | 0.5 d |
| 3 | `tests/test_testmon_passes.sh` R1–R10 and R9b (red), then `.github/scripts/testmon-passes.sh` (§4.5) to green | 0.5 d |
| 4 | `python-test.yml` (§4.1, §4.2); `check-skip-additive.sh` (§4.6) with the negative probe; README (§4.7); `bash tests/run.sh`; actionlint | 0.25 d |
| 5 | Caller verification W0–W4 (§5.4) | 0.5 d |

Corpus research: skipped. The brief's `Corpora:` line is `none`, and the profile's
`research_corpora` is `[]`.

## Review triage

Spec review r1 (`spec-review-r1/triage.jsonl`, reviewed at `ab44495`; rulings in `design-rulings.md`; s1..s10 = kept rows in order):

- s1: applied — §4.5 step 4 logs each pass's command (`printf %q`) before launch and the raw statuses; §5.2 R1 and R4 assert the lines; §5.4 W2 reads them.
- s2: applied — §4.7 rewords the opt-in sentence at `README.md:139` for three inputs.
- s3: applied — §4.4 bullet "Editing the list resets selection until the next record" (`testmon.sh:111-112`); §4.7 caller-contract line; §7 row 12.
- s4: applied — §4.5 step 5 `rc=0; wait "$pid" || rc=$?`, step 6 trap `wait "$pid" || true` and 130 for INT; §5.2 R9b (launched with `env --default-signal=INT`, since a background job of a non-interactive shell starts with INT ignored).
- s5: applied — §5.2 stub runs `sleep 30 & wait` and exits from its TERM trap.
- s6: applied — §5.4 W3 puts the import under `if False:` in a function body (the guard's `ast.walk`, marginalia `test_no_worker_side_imports.py:94`, control `:161`) and requires exactly `pass 1 exit 0, pass 2 exit 1`.
- s7: applied — §4.7 runner contract names `env --default-signal`, GNU coreutils 8.31 or later (coreutils `NEWS`, 8.31 section).
- s8: applied — §4.7 runner contract: `git` must list tracked files on every event when the input is set.
- s9: applied — §5.4 note: the pilot's two lines are representative; the adoption's list is marginalia#506's (DEFER).
- s10: applied — §4.2 paragraph on why the background-launch pattern stays in both places (ACCEPT-AS-IS).

Spec review r2 (`spec-review-r2/`, verify-only at `9484fd9`): s1..s10 resolved; two new Advisory rows applied by the orchestrator:

- r2-1: applied — §5.2 stub's TERM trap kills its sleep.
- r2-2: applied — coreutils `NEWS` line number dropped (version-dependent).

Plan review r1 (`plan-review-r1/triage.jsonl`):

- p1: applied — §5.1 A7 tracks `tests/test_a b.py`: `tests/test a.py` is not a test file (basename fails `test_*.py`), so §4.3 step 6 refused it before the whitespace check.

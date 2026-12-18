---
Date: 2026-12-17
Last revised: 2026-12-17
Status: Implemented
Branch: fix/27-testmon-coverage-source
Roadmap: KayGHD/KayGHD#27 (corrects #21, `docs/specs/2026-12-16-testmon-selection.md`)
Effort: about 1 day (see §8)
Depends on: #21 and #24, merged on `main` (`a8bf8ad`, `73f430c`); the real-suite check needs a marginalia export on msi (§5.3)
Origin: issue #27 and its root-cause comment (probes on msi under `/home/jakko/.claude/jobs/3e391af6/tmp/tmcov/`); user decisions in memory `artifacts/ci-test-selection-decisions.md`
closes: "#27"
---

# testmon runs: name coverage sources as directories

## 1. Overview

The line-only coverage config that `testmon.sh decide` derives for testmon runs
(`.github/scripts/line-coverage-config.py`) gains one rewrite. Each `[tool.coverage.run] source`
entry that coverage.py treats as a package name, and each `source_pkgs` entry, is replaced by
the package's directory, relative to the workspace, as the job venv resolves it. Entries that
coverage.py already treats as directories stay as they are. When an entry cannot be named by a
directory inside the workspace, the script refuses with one line. That reuses the existing
paths: a record run fails loudly, and a select run falls back to the whole suite.

With a directory source, a testmon run reports the same per-file executed lines as a run
without testmon. With a package-name source, it does not: it drops every line that runs inside a
test body. The spec also corrects `docs/specs/2026-12-16-testmon-selection.md`, which claimed
that testmon runs give a usable line-coverage measurement and checked only the measured file
set (its §5.3 V1, §7 rows 2 and 11).

Corpus research: skipped. The brief's `Corpora:` line is `none`.

## 2. Why this exists

A testmon run of `python-test.yml` reports most of the lines it ran as not covered. On
marginalia's real suite (9,620 passed in each run, the same tree, line-only config,
`source = ["marginalia"]`), the counts were (`summary.txt` in the probe directory):

| run | covered / statements |
|---|---|
| no testmon, `-n 8` | 24,691 / 25,325 |
| `--testmon --testmon-noselect`, `-n 8` | 7,030 / 25,325 |
| `--testmon --testmon-noselect`, no xdist | 7,030 / 25,325 |

With `source = ["src/marginalia"]`, the same pair of runs both covered 24,691 / 25,325
(`path_summary.txt`). Recomputed in this session from the probe's `coverage.json` files: the
package-source non-testmon run (`ctl_n8.json`), the directory-source non-testmon run
(`path_ctl.json`) and the directory-source testmon run (`path_tm.json`) have the same 169 files,
and every file has the same `executed_lines` and the same `missing_lines` in all three.

The output `testmon-line-coverage` (`python-test.yml:151-155`) and the README (`README.md:152`,
"diff coverage still applies") tell callers that a testmon run gives a line-coverage
measurement. On a package-name source it does not. A changed line that runs only inside a test
body reads as uncovered, so diff coverage fails when it should pass. marginalia already skips
`coverage-gates` on testmon runs (its `test.yml` `coverage-gates` `if`, `gh api` this session).
Any other caller that turns testmon on would get the false gate.

## 3. Current state

Line numbers are at `73f430c` (this branch's base), read in this session.

### 3.1 `.github/scripts/line-coverage-config.py`

- The docstring (`:2-17`) promises the `tool.coverage` table "copied whole, with `run.branch`
  set to false and nothing else changed".
- `derive` (`:108-123`): `check_sources(pyproject.parent)` (`:110`), `load_coverage_table`
  (`:111`), refuses a non-table `run` (`:112-114`), sets `table["run"] = {**run, "branch":
  False}` (`:115`), emits, then requires the text to parse back to exactly that table
  (`:117-122`).
- Refusals are `Refusal` (`:28-29`), printed as the single stderr line with exit 1 by `main`
  (`:135-137`). Exception text is flattened to one line with `' '.join(str(exc).split())`
  (`:45`).
- Stdlib only. It imports nothing from the caller's project and never resolves a module.

### 3.2 `.github/scripts/testmon.sh`

- `derive_config` (`:233-251`) runs `.venv/bin/python "$(dirname "$0")/line-coverage-config.py"
  pyproject.toml "$RUNNER_TEMP/kayghd-testmon/coverage.toml"` from the workspace root
  (`:245-246`). That is the job venv's interpreter with cwd = workspace. On failure it prints the
  one-line reason, or `line-coverage-config.py exited without a reason` (`:247-249`).
- `decide`: with `COVERAGE=true`, `cfg_args` adds `--cov-config=…/coverage.toml
  --cov-fail-under=0` (`:256-260`). On a record run a derivation failure is
  `die "testmon: cannot derive a line-only coverage config: $why"` (`:263-265`). On a select
  run it is `whole_suite "cannot derive a line-only coverage config: $why"` (`:302-305`).
- The header comment (`:27-31`) describes the config as "a line-only copy of the pyproject
  coverage settings".

### 3.3 `python-test.yml` and the README

- The project is installed by `uv sync --locked` with no `--no-editable` (`python-test.yml:335-361`).
  `uv sync --help` (uv 0.12.19) lists `--no-editable`: "Install any editable dependencies,
  including the project and any workspace members, as non-editable". So without that flag the
  workspace project is editable.
- pytest runs as `.venv/bin/pytest` (`python-test.yml:494`), not `python -m pytest`, so the
  interpreter puts no cwd entry on `sys.path`.
- README caller contract: `README.md:160-161` (coverage-gates and line-only bullets),
  `:164` (every coverage setting in `pyproject.toml`).

### 3.4 Tests

- `tests/run.sh` runs every `tests/test_*.sh` and `tests/check-*.sh` (`:7`, `:12-14`). Today
  that is 10 files: 8 `test_*.sh` and 2 `check-*.sh` (`ls tests`).
- `tests/test_testmon.sh`:
  - `mk_venv_stub` (`:18-34`) answers the testmon import check and runs every other call as
    `exec python3 "$@"` (`:31`), so `derive_config` uses the host `python3` with the caller's
    environment.
  - `run_decide` (`:425-428`) passes its `VAR=VAL` arguments through `env`.
  - `decide_ws` (`:440-445`) writes `[tool.coverage.run] source = ["pkg"]`, `branch = true`.
    `assert_derived` (`:447-452`) expects that file to come back as `{"run": {"source":
    ["pkg"], "branch": false}}`. D1 and D4 use them (`:462-469`, `:543-550`).
  - `run_lcc` (`:777-780`) runs `python3 "$LCC" pyproject.toml "$SANDBOX/out/coverage.toml"`.
    `assert_roundtrip` (`:782-799`) expects the input table with only `run.branch` changed.
  - Cases that set a package-name source: C1 `["marginalia"]` (`:801-817`), C2 `["parsim"]`
    (`:819-836`), C4 `["pkg"]` (`:855-885`), C6 `["a"]` (`:897-903`). C3 sets
    `["src/governalia"]` (`:838-853`), but no such directory exists in the sandbox. Cases run
    up to C21 (`:1054-1061`). None of these names exists in the host `python3` (`find_spec`
    returned `None` for `pkg`, `a`, `marginalia`, `parsim`).

### 3.5 pytest-testmon 2.4.2: why package names lose lines

Source read from the installed package (`/home/jakko/.claude/jobs/3e391af6/tmp/tmcov/m/.venv/lib/python3.14/site-packages/testmon/testmon_core.py`,
dist-info `pytest_testmon-2.4.2`):

- `setup_coverage` (`:877-939`) pushes pytest-cov's Coverage onto `coverage_stack` (`:899-900`)
  and runs its own per-test Coverage. That Coverage's `include` is `rootdir/*` plus
  `os.path.abspath(source)/*` for each `source` entry (`:901-910`). Its `omit` is every
  `sysconfig` path whose key ends in `lib` (`:892-897`): in the job venv that is `stdlib`,
  `platstdlib`, `purelib` and `platlib`, the last two being `site-packages` (printed in this
  session). It raises `TestmonException` when `cov.config.branch` is set (`:916-920`).
- After each batch, `forward_lines` (`:986-997`) adds the batch's lines to every Coverage below
  it on the stack, keeping only files for which `should_include(cov, file)` holds.
  `should_include` is `cov._should_trace(str(filename), None).trace` (`:107-109`). It passes
  **no frame**.

### 3.6 coverage.py 7.16.2: how `source` is classified and matched

Read from the same venv (`coverage/inorout.py`, `coverage/files.py`, `coverage/tomlconfig.py`):

- **Classification.** `InOrOut.__init__` copies `config.source_pkgs` and `config.source_dirs`.
  It then puts each `source` entry in `source_dirs` when `os.path.isdir(src)`, and otherwise in
  `source_pkgs` (`inorout.py:216-222`). The test is relative to the process cwd. pytest-cov
  runs coverage from its `topdir`, the cwd at start-up (`pytest_cov/engine.py:71`, the
  `_ensure_topdir` wrapper `:33-49`). In this job that is the workspace root.
- **Matching.** `check_include_omit_etc` takes `modulename = name_for_module(filename,
  frame)` (`inorout.py:452`). It accepts a file when `source_pkgs_match` matches that module
  name, or when `source_match` (a `TreeMatcher` over `source_dirs`) matches the file name
  (`:458-470`). With `frame=None`, `name_for_module` has no `__name__` or `__spec__` and falls
  back to `inspect.getmodulename(filename)`, the file's stem (`:70-86`). `ModuleMatcher.match`
  accepts the name itself or a dotted descendant (`files.py:300-313`). So without a frame a
  package-name entry `pkg` matches only a file whose stem is `pkg`. Every file of a package is
  rejected, and a top-level single-module source `mod` still matches `mod.py`.
- **Third-party.** A directory source inside `site-packages` is added to
  `source_in_third_paths` (`inorout.py:335-338`), so the "inside --source, but is third-party"
  exclusion (`:473-474`) does not apply to it.
- **Resolution.** coverage.py resolves a package name with `importlib.util.find_spec(modulename)`
  and ignores every exception (`file_and_path_for_module`, `inorout.py:105-123`). It does this
  under `sys_modules_saved()` (`:313-327`).
- **Unimported files.** `find_possibly_unexecuted_files` (`inorout.py:576-588`) does two things.
  For a package name, it walks the directory of `sys.modules[pkg].__file__`, and only when the
  package was imported and has a file, so a never-imported package or a namespace package adds
  nothing. For a directory, it always walks the directory. Both walks go through
  `_find_executable_files` → `find_python_files(src_dir, self.include_namespace_packages)`
  (`:596-618`).
- **Config values.** A TOML list option must be a list of strings, and each element goes
  through `substitute_variables(…, os.environ)` (`tomlconfig.py:188-199`). A non-list or a
  non-string element raises `ValueError` (`:152-176`).
- `config.py:428-429` reads both `run:source_pkgs` and `run:source_dirs`.

### 3.7 Spikes run in this session (toy project `/tmp/spec27/toy`, marginalia's probe venv)

The toy project has `src/toypkg/__init__.py` (a function whose body runs only inside a test),
`src/toypkg/m.py`, a top-level module `src/toymod.py`, and tests that call them and
`iniconfig`. pytest-cov 7.1.0, coverage 7.16.2, pytest-testmon 2.4.2. The table gives each
config's `executed_lines`, without testmon → with `--testmon --testmon-noselect`:

| `[tool.coverage.run]` | without testmon | with testmon |
|---|---|---|
| `source = ["toypkg", "toymod"]` | `toypkg/__init__.py` `[1..5]`, `toymod.py` `[1,2,3]` | `toypkg/__init__.py` `[1]`, `toymod.py` `[1,2,3]` |
| `source = ["src/toypkg", "toymod"]` | `[1..5]`, `[1,2,3]` | `[1..5]`, `[1,2,3]` |
| `source_pkgs = ["toypkg"]` | `__init__.py` `[1..5]`, `m.py` `[1,2,3]` | `[1]`, `[1]` |
| `source = ["toypkg.m"]` (a submodule) | `m.py` `[1,2,3]` | `m.py` `[1]` |
| `source = ["<venv>/site-packages/iniconfig"]` | `__init__.py` 11 lines, `_parse.py` 45 lines | every file `[]` |

So:
- a package name in `source` or `source_pkgs` loses its test-body lines (§3.6 matching);
- a directory source keeps all of them;
- a top-level single module keeps them, by the stem fallback;
- a dotted submodule loses them;
- a directory in `site-packages` gets nothing on a testmon run, because testmon's own Coverage
  omits `purelib` (§3.5).

`include_namespace_packages` with a regular package, without testmon (toy with
`src/toypkg/unimp2.py` and `src/toypkg/nsdir/unimp.py`, neither imported, `nsdir` without
`__init__.py`):

| `include_namespace_packages` | `source = ["toypkg"]` files | `source = ["src/toypkg"]` files |
|---|---|---|
| `true` | `__init__.py`, `m.py`, `nsdir/unimp.py`, `unimp2.py` | the same four |
| `false` | `__init__.py`, `m.py`, `unimp2.py` | the same three |

Resolution with `importlib.util.find_spec` in the probe venv's Python 3.14.7, under
`/tmp/spec27/res/ws` with `PYTHONPATH=src:lib2`:
- `rp` gives `origin` `src/rp/__init__.py` and locations `['src/rp']`;
- `rp.sub` gives `['src/rp/sub']`, after printing `PARENT IMPORTED`: the parent's
  `__init__` ran;
- a namespace package `ns` gives `origin=None`, `has_location=False` and locations
  `['src/ns', 'lib2/ns']`;
- `single` gives `origin` `src/single.py`, `has_location=True` and no locations;
- `sys` gives `origin` `built-in` and `has_location=False`;
- `missing`, `src/gone` and `''` give `None`;
- `missing.child` raises `ModuleNotFoundError`;
- `boom.child`, whose parent raises in `__init__`, raises `RuntimeError: needs a GPU`;
- `marginalia`, from the probe venv's editable install (a `.pth` path entry), gives
  `…/m/src/marginalia`.

### 3.8 Callers

`[tool.coverage.run]` and `[tool.pytest.ini_options] pythonpath`, from each repository's
`pyproject.toml` on its default branch (`gh api`, this session):

| repo | `source` | `include_namespace_packages` | pytest `pythonpath` | build backend |
|---|---|---|---|---|
| marginalia | `["marginalia"]` | true | none | setuptools |
| penstock | `["penstock", "_penstock_render", "scripts/dask_worker"]` | true | `["src"]` | setuptools (`packages.find where=["src"]`) |
| parsim | `["parsim"]` (+ `parallel`, `patch`) | true | none | setuptools |
| plant-peeper | `["plant_peeper"]` | true | `["src", "tests"]` | hatchling |
| memory-arc-mcp | `["memory_arc"]` | true | none | hatchling |
| governalia | `["src/governalia"]` | unset | none | setuptools |

None sets `source_pkgs`, a dotted name, a single-module source or `$` in an entry. penstock's
`_penstock_render` is a package (`src/_penstock_render/__init__.py` is in its tree). Every one
has a build backend, so `uv sync` installs it editable (§3.3).

The `v2` tag is `5bf399f`, from before testmon existed (`git rev-parse --short v2`). No `@v2`
caller can reach `derive_config`. marginalia pins `python-test.yml@73f430ca…` with `testmon:
true` (its `test.yml:31`, `:43`).

## 4. Desired state

### 4.1 The rule

For `[tool.coverage.run] source` and `[tool.coverage.run] source_pkgs`, the script decides each
entry as follows. The **workspace** is `realpath` of the directory holding the `pyproject.toml`
argument; `derive_config` runs with cwd = that directory (§3.2). A **location** is inside the
workspace when its `realpath` starts with workspace + `/`. The workspace itself is not inside:
a package whose directory is the workspace root would be rewritten to `.` and measure the whole
workspace, tests included, where the name matched only its own modules. A location is
**installed** when its `realpath` is the `realpath` of a `sysconfig.get_paths()` value whose key
ends in `lib`, or lies under one. In the running interpreter those keys are `stdlib`,
`platstdlib`, `purelib` and `platlib`. These are exactly the paths that testmon's own Coverage
omits (`testmon_core.py:892-897`, §3.5). The job's `.venv` sits inside the workspace, so
without this check a non-editable install would pass as inside and be rewritten to
`.venv/lib/python3.x/site-packages/<pkg>`, which reports zero lines on a testmon run. Spike
(this session, `/tmp/spec27/p1.py`, a `python3 -m venv` at `/tmp/spec27/p1/ws/.venv` run with
its own python):
- `vpkg`, copied into the venv's `purelib`, resolves to
  `.venv/lib/python3.15/site-packages/vpkg`: inside the workspace, and under `purelib`;
- `epkg`, an editable-style `.pth` pointing at `src`, resolves to `src/epkg`, under no `*lib`
  path;
- the `*lib` keys printed were `stdlib` `/usr/lib64/python3.15`, `platstdlib`
  `…/ws/.venv/lib64/python3.15`, `purelib` `…/ws/.venv/lib/python3.15/site-packages` and
  `platlib` `…/ws/.venv/lib64/python3.15/site-packages`.

1. **Shape.** The value must be a list (`run.source is not an array`) and each entry a string
   (`run.source: <repr> is not a string`). coverage.py rejects both anyway (§3.6 config
   values). An entry containing `$` is refused (`run.source: <entry> contains $, which coverage
   expands from the environment`), because coverage.py substitutes environment variables into
   list entries (§3.6) and the script cannot know the job's values.
2. **Directory, `source` only.** When `os.path.isdir(workspace / entry)` holds, the entry stays
   as it is. This is coverage.py's own test (`inorout.py:218-222`), applied from the same cwd
   that pytest-cov uses (§3.6). `source_pkgs` entries skip this step, because coverage.py never
   treats them as directories (`:216`).
3. **Resolve.** `importlib.util.find_spec(entry)`, the call coverage.py itself makes
   (`inorout.py:105-123`). An `Exception` or a `SystemExit` raised during the call (a parent
   `__init__` may call `sys.exit`, which `except Exception` would let through) →
   `run.source: cannot resolve <entry>: <ExceptionType>: <message on one line>`. `None` →
   `run.source: <entry> is not importable from the job venv (install the project editable)`,
   except for an entry containing `/` that is not a directory under the workspace, which can
   never be a module name: `run.source: <entry> is neither a directory nor an importable name`.
   During the call, file descriptors 1 and 2 point at `/dev/null` (saved with `os.dup`, set
   with `os.dup2`, restored in a `finally`). The script calls `sys.stdout.flush()` and
   `sys.stderr.flush()` before it points them at `/dev/null` and again before it restores
   them. Without the second flush, text that an import left in a Python buffer is written after
   the restore and leaks. Under `run_capture`, stdout is a pipe and `sys.stdout` is
   block-buffered. Under `derive_config` (`2>&1 >/dev/null`, `testmon.sh:245-246`) stdout is
   `/dev/null` and the captured channel is stderr, where an unterminated write stays in
   `sys.stderr`'s line buffer. With both flushes, nothing an imported parent writes through
   Python's `sys.stdout` or `sys.stderr`, or straight to fd 1 or 2, reaches the script's
   output. The refusal stays the one line `derive_config` reads (`testmon.sh:245-249`). Text
   that libc buffers itself, such as a `printf` through `ctypes`, is not covered. Under
   `derive_config` it lands on `/dev/null`, so the refusal line is unaffected. Spike (this session,
   `/tmp/spec27/s4.py`, host `python3`): a parent that prints, writes to `sys.stderr`, writes
   to fd 2 with `os.write` and calls `logging.warning` gave no output, and a parent calling
   `sys.exit(3)` came back as `SystemExit: 3`.
4. **Package** (`spec.submodule_search_locations` non-empty): each location, in the order
   `find_spec` gives, must be inside the workspace and not installed. The installed check comes
   first: an installed location →
   `run.source: <entry> resolves to <realpath>, an installed copy in the job venv (install the project editable)`. Any other location
   that is not inside the workspace, the workspace root included →
   `run.source: <entry> resolves to <realpath>, outside the workspace (install the project editable)`.
   Otherwise the entry is replaced, in place, by each location written as
   `os.path.relpath(realpath(location), workspace)`. A regular package gives one directory; a
   namespace package gives one per portion.
5. **Module** (no locations):
   - without `spec.has_location` (built-in, frozen): `run.source: <entry> has no source file`;
   - with a `.` in the entry (a submodule): `run.source: <entry> is a submodule, which testmon
     runs cannot measure by name`;
   - with an installed `origin`, or an `origin` that is not inside the workspace: the step 4
     refusals, checked in the same order;
   - otherwise (a top-level module in the workspace) it stays as it is, because the stem
     fallback already forwards its lines (§3.6, §3.7).
6. **Placement.** Rewritten `source` entries keep their positions. Rewritten `source_pkgs`
   entries are appended to `source`, which is created when absent, after its own entries.
   `source_pkgs` keeps only the entries that step 5 left as they were, and the key is dropped
   when none is left. coverage.py takes the union of `source` and `source_pkgs`
   (`inorout.py:216-222`), so moving an entry from one to the other does not change which files
   it selects.
7. **Result check.** A rewritten path that contains `$` is refused:
   `run.source: <entry> resolves to <relpath>, which contains $, which coverage expands from the
   environment`. The message names the rewritten path, because the entry itself has no `$`.

Messages say `run.source_pkgs` for entries from that key. Every refusal is one `Refusal` line.
`decide` already turns that into `die` on a record run and into a whole-suite fallback on a
select run (§3.2), so `testmon.sh` needs no code change.

`source_dirs` and `include` are left alone. Both are matched by file name, so the missing frame
does not affect them (§3.6).

Before resolving, the script sets `sys.dont_write_bytecode = True`. A dotted name imports its
parents (§3.7), and this keeps that import from writing `__pycache__` into the caller's tree.
coverage.py makes the same import inside the pytest process (§3.6 resolution), so the script
adds no import that a coverage run would not make.

### 4.2 Why these choices

- **Relative directory, not absolute.** The derived config is read from the workspace cwd
  (§3.6). A relative path keeps the `coverage.json` keys as the plain run writes them: relative
  paths under the workspace, the same 169 keys in §2.
- **Outside the workspace is refused, not written as an absolute path.** testmon's own Coverage
  omits `site-packages` (§3.5). The §3.7 spike shows a `site-packages` directory source gives
  zero executed lines on a testmon run. An absolute path would still under-report, the bug this
  spec removes. The remedy is the editable install that `uv sync` does by default (§3.3).
- **A name importable only through pytest is refused.** A name that pytest's `pythonpath`
  option or rootdir insertion makes importable is not importable from a plain interpreter. Such
  a name fails step 3 with `is not importable from the job venv`. Emulating pytest's `sys.path`
  rules (ini `pythonpath`, `rootdir`/`conftest` insertion, import modes) would duplicate pytest
  and still miss cases. A flat-layout package at the workspace root is already a directory,
  caught by step 2 before any resolution. A flat-layout top-level *module* (`mod.py` at the
  workspace root, project not installed) is not: coverage.py classifies `source` entries only
  by `os.path.isdir` (§3.6), so no file path can stand for it. The script's `sys.path` holds
  its own directory, not the workspace, so step 3 refuses it, and the refusal's remedy, install
  the project editable, makes it resolve to a module inside the workspace (step 5). No caller
  has this layout (§3.8). penstock and plant-peeper set `pythonpath = ["src"]`,
  but both are installed editable and resolve (§3.8).
- **Namespace packages are rewritten to every portion.** That is the directory set coverage.py
  would match by name, as long as every portion is inside the workspace. One reporting
  difference remains, the documented cost: a never-imported file in a namespace package source
  is now listed as unexecuted, where the package name listed nothing (§3.6 unimported files).
  The difference makes the report more complete, on runs whose floor is off. No caller uses a
  namespace package source (§3.8).
- **A top-level single module is left alone.** Its lines are forwarded already (§3.7). No
  directory can name one module without widening the source.
- **`source_pkgs` is handled, not refused.** It is the same failure (§3.7 row 3), and
  refusing it would leave a valid caller config with no testmon coverage at all.

On a run that imports the package (every whole-suite run), `include_namespace_packages`
reporting stays the same for regular packages. Both forms walk the same directory with the same
flag (§3.6 unimported files), and the toy spike lists the same files under both settings
(§3.7). For marginalia, §5.3 check 4 shows it on the real suite. On a select run that never
imports the package, the result differs, and that is an accepted cost. testmon does not collect
deselected test files (`pytest_ignore_collect`, `testmon/pytest_testmon.py:631-635`), so the
package may never be imported. The name form then walks nothing (`inorout.py:581-583`), and the
directory form lists the package's files as unexecuted. Only the total of that run drops. The
floor is off on testmon runs (§3.2 `cfg_args`), and diff coverage reads only the changed lines.
§5.3 does not check select runs.

### 4.3 Code changes

`.github/scripts/line-coverage-config.py`:
- New `source_entries(table: dict, workspace: str) -> None`. It applies §4.1 to `table["run"]`
  in place and raises `Refusal`. Helper split (one resolver for one name, one placement step)
  is left to the plan.
- `derive`: after the `run` type check (`:112-114`), call it on the copied `run` table with
  `os.path.realpath(pyproject.parent)`, then set `branch`. The round-trip check (`:117-122`)
  then compares against the rewritten table, as it does today against the branch change.
- Module docstring: replace "with `run.branch` set to false and nothing else changed" with the
  contract: `run.branch` false, and each package-name entry of `run.source` and
  `run.source_pkgs` named by its directory relative to the directory of `<pyproject.toml>`, as
  the running interpreter resolves it (§4.1 rule, the refusal causes listed). Also state that it
  must run under the job venv's interpreter with cwd = that directory. Follow docstring hygiene:
  no issue numbers, versions or measurements.

`.github/scripts/testmon.sh`: the header comment (`:27-28`) changes "a line-only copy of the
pyproject coverage settings" to "a line-only copy of the pyproject coverage settings, package
sources named by directory". There is no code change.

`README.md`, caller contract after `:161`: a new bullet. With `coverage` on, each package
named in `[tool.coverage.run] source` or `source_pkgs` must import from the job venv to a
directory inside the repository, as the editable install of `uv sync` gives. Testmon runs name
it by that directory, because pytest-testmon drops the lines of a source named by package. A
package that does not resolve that way turns selection off and fails a record run, and so does
a dotted submodule. This includes a top-level module at the repository root of a project that is
not installed.

`python-test.yml`: there is no change. The `testmon-line-coverage` description stays true: the
report is line-only, and now it is complete.

### 4.4 Correction to `docs/specs/2026-12-16-testmon-selection.md`

Short corrections are written into that spec, current state with no dates. Each one names the
mechanism and points to this spec:
- §1, the select bullet ("diff coverage counts changed statements"), and §4.5 "Testmon runs"
  plus the caller contract: a testmon run measures usable line coverage only with directory
  sources. The derived config now names package sources by directory. The mechanism is §3.5
  and §3.6 of this spec.
- §4.3a step 2: `source` and `source_pkgs` no longer pass through unchanged.
- §5.3 V1: the `files` key-set comparison is replaced by a per-file executed-line and
  covered-count comparison against a non-testmon run through the same derived config (this
  spec §5.3).
- §7 rows 2, 9 and 11: corrected resolutions. Row 11 reports the hand-written
  directory-source probe and leaves the settling check to this spec's §5.3.
- §3.8, the `src/gov` spike: a matching file set is not evidence of a usable measurement.
- §5.1 C1/C2: the expected `source` is now `["src/marginalia"]` and `["src/parsim"]` (this
  spec §5.1).
- §5.3 V4: its `files` key set is no longer kept as a baseline.

## 5. Validation

### 5.1 `tests/test_testmon.sh`

Helper changes:
- `run_lcc [VAR=VAL…]` → `run_capture env "$@" python3 "$LCC" pyproject.toml "$SANDBOX/out/coverage.toml"`.
- New `mk_pkg DIR…`: creates each `DIR/__init__.py` (empty).
- New `assert_out ID JSON`: the out file, parsed with `tomllib` and dumped with
  `json.dumps(sort_keys=True)`, equals `JSON` canonicalised the same way.
- `decide_ws` gains `mkdir -p pkg` before `"$@"`. `pkg` is then a directory, so it stays
  unchanged and `assert_derived` holds as written.
- `S=$SANDBOX/ws/src` below stands for the absolute path. Every package-name case passes
  `PYTHONPATH=$S` unless the table says otherwise.

Changed cases:

| Id | Setup | Expected |
|---|---|---|
| C1 | as today, plus `mk_pkg src/marginalia` | exit 0; `assert_out` with `run` = `{"source": ["src/marginalia"], "branch": false}` and `report` as the input; `fail_under` 96.5 |
| C2 | as today, plus `mk_pkg src/parsim` | exit 0; `run` = `{"source": ["src/parsim"], "branch": false, "parallel": true, "patch": ["subprocess"]}`; `report` as the input |
| C3 | as today, plus `mkdir -p src/governalia`, no `PYTHONPATH` | exit 0; `assert_roundtrip C3` (unchanged) |
| C4 | as today, plus `mkdir pkg` | exit 0; `assert_roundtrip C4` (unchanged) |
| C6 | as today, plus `mkdir a` | exit 0; `assert_roundtrip C6` (unchanged) |

New cases (`source` means `[tool.coverage.run] source`; `branch = true` in every input):

| Id | Setup | Expected |
|---|---|---|
| C22 | penstock's shape: `source = ["penstock", "_penstock_render", "scripts/dask_worker"]`; `mk_pkg src/penstock src/_penstock_render`; `mkdir -p scripts/dask_worker` | exit 0; `run.source` = `["src/penstock", "src/_penstock_render", "scripts/dask_worker"]` |
| C23 | flat layout: `source = ["pkg"]`; `mk_pkg pkg`; no `PYTHONPATH` | exit 0; `run.source` = `["pkg"]` (a directory by coverage's rule) |
| C24 | `source = ["kayghd_absent_pkg"]` | exit 1; stderr exactly `run.source: kayghd_absent_pkg is not importable from the job venv (install the project editable)`; no out file |
| C25 | `source = ["boom.child"]`; `mk_pkg src/boom/child`; `src/boom/__init__.py` holds `raise RuntimeError("needs a GPU")` | exit 1; stderr exactly `run.source: cannot resolve boom.child: RuntimeError: needs a GPU`; one line; no `Traceback`; no out file |
| C25b | `source = ["ex.child"]`; `mk_pkg src/ex/child`; `src/ex/__init__.py` writes `bye` to `sys.stderr` then calls `sys.exit(3)` | exit 1; stderr exactly `run.source: cannot resolve ex.child: SystemExit: 3`; no out file |
| C25c | `source = ["noisy.child", "kayghd_absent_pkg"]`; `mk_pkg src/noisy/child`; `src/noisy/__init__.py` runs `print("out noise")`, `sys.stderr.write("err noise\n")`, `os.write(2, b"fd2 noise\n")`, `logging.warning("log noise")`, `sys.stderr.write("partial err")` (no newline) | exit 1; stdout+stderr exactly `run.source: kayghd_absent_pkg is not importable from the job venv (install the project editable)` (no noise line). Without the stdout flush before the restore, `out noise` leaks (stdout is a pipe under `run_capture`). Without the stderr flush, `partial err` is glued to the front of the refusal. Either way the case fails |
| C25d | `source = ["so.child", "kayghd_absent_pkg"]`; `mk_pkg src/so/child`; `src/so/__init__.py` runs `print("out noise")`, then sets `sys.stdout = None` | exit 1; stdout+stderr exactly `run.source: kayghd_absent_pkg is not importable from the job venv (install the project editable)` (no noise, and the refusal still prints); no out file |
| C25e | `source = ["se.child"]`; `mk_pkg src/se/child`; `src/se/__init__.py` sets `sys.stderr = io.StringIO()`, then raises `RuntimeError("needs a GPU")` | exit 1; stderr exactly `run.source: cannot resolve se.child: RuntimeError: needs a GPU`; no out file |
| C25f | `source = ["sc.child", "kayghd_absent_pkg"]`; `mk_pkg src/sc/child`; `src/sc/__init__.py` runs `print("out noise")`, then `sys.stdout.close()` | exit 1; stdout+stderr exactly `run.source: kayghd_absent_pkg is not importable from the job venv (install the project editable)` (no noise, and the refusal still prints); no out file |
| C25g | `source = ["sg.child", "kayghd_absent_pkg"]`; `mk_pkg src/sg/child`; `src/sg/__init__.py` runs `sys.stderr.write("partial err")`, then `sys.stderr.close()` | exit 1; stdout+stderr exactly `run.source: kayghd_absent_pkg is not importable from the job venv (install the project editable)` (no noise, and the refusal still prints); no out file |
| C26 | dotted package: `source = ["rp.sub"]`; `mk_pkg src/rp src/rp/sub` | exit 0; `run.source` = `["src/rp/sub"]`; no `src/rp/__pycache__` afterwards |
| C27 | namespace package: `source = ["ns"]`; `src/ns/a.py` and `lib2/ns/b.py` (no `__init__.py`); `PYTHONPATH=$S:$SANDBOX/ws/lib2` | exit 0; `run.source` = `["src/ns", "lib2/ns"]` |
| C28 | top-level module: `source = ["single"]`; `src/single.py` | exit 0; `run.source` = `["single"]` |
| C29 | submodule: `source = ["rp.mod"]`; `mk_pkg src/rp`; `src/rp/mod.py` | exit 1; stderr exactly `run.source: rp.mod is a submodule, which testmon runs cannot measure by name` |
| C30 | outside the workspace: `source = ["extpkg"]`; package at `$SANDBOX/outside/extpkg/__init__.py`; `PYTHONPATH=$SANDBOX/outside` | exit 1; stderr starts with `run.source: extpkg resolves to ` and ends with `, outside the workspace (install the project editable)`; contains `/outside/extpkg` |
| C31 | `source_pkgs = ["pkg"]`, `source = ["scripts/w"]`, `source_dirs = ["lib"]`, `include = ["src/*"]`; `mk_pkg src/pkg`; `mkdir -p scripts/w lib` | exit 0; `run` = `{"source": ["scripts/w", "src/pkg"], "source_dirs": ["lib"], "include": ["src/*"], "branch": false}` (no `source_pkgs` key; `source_dirs` and `include` unchanged) |
| C32 | `source_pkgs = ["pkg", "single"]`, no `source`; `mk_pkg src/pkg`; `src/single.py` | exit 0; `run` = `{"source_pkgs": ["single"], "source": ["src/pkg"], "branch": false}` |
| C33 | workspace reached through a symlink: `mk_pkg src/pkg`; `ln -s "$SANDBOX/ws" "$SANDBOX/wslink"`; `cd "$SANDBOX/wslink"`; `PYTHONPATH=$SANDBOX/wslink/src`; `source = ["pkg"]` | exit 0; `run.source` = `["src/pkg"]` |
| C34 | `source = [1]`; then, separately, `source = "pkg"` | exit 1, stderr `run.source: 1 is not a string`; exit 1, stderr `run.source is not an array` |
| C35 | `source = ["$SRC/pkg"]` (literal `$` in TOML) | exit 1; stderr exactly `run.source: $SRC/pkg contains $, which coverage expands from the environment` |
| C36 | built-in: `source = ["sys"]`, no `PYTHONPATH` | exit 1; stderr exactly `run.source: sys has no source file` |
| C37 | `source_pkgs = ["kayghd_absent_pkg"]` | exit 1; stderr exactly `run.source_pkgs: kayghd_absent_pkg is not importable from the job venv (install the project editable)` |
| C38 | `source = ["pkg"]`; `mk_pkg 'd$x/pkg'`; `PYTHONPATH=$SANDBOX/ws/d$x` (literal `$`) | exit 1; stderr exactly `run.source: pkg resolves to d$x/pkg, which contains $, which coverage expands from the environment`; no out file |
| C39 | sibling directory: `source = ["sibpkg"]`; `mk_pkg "$SANDBOX/ws2/sibpkg"`; `PYTHONPATH=$SANDBOX/ws2` | exit 1; stderr starts with `run.source: sibpkg resolves to `, ends with `, outside the workspace (install the project editable)` and contains `/ws2/sibpkg`; one line; no out file |
| C40 | symlink out of the workspace: `source = ["lnpkg"]`; `mk_pkg "$SANDBOX/outside/lnpkg"`; `ln -s "$SANDBOX/outside/lnpkg" src/lnpkg`; `PYTHONPATH=$S` | exit 1; stderr starts with `run.source: lnpkg resolves to `, ends with `, outside the workspace (install the project editable)` and contains `/outside/lnpkg`; one line; no out file |
| C41 | `source = []`, no `PYTHONPATH` | exit 0; `assert_roundtrip C41`: `run` = `{"source": [], "branch": false}` |
| C42 | `source_pkgs = ["scripts/w"]`; `mkdir -p scripts/w`; no `PYTHONPATH` | exit 1; stderr exactly `run.source_pkgs: scripts/w is not importable from the job venv (install the project editable)` (no directory shortcut for `source_pkgs`); no out file |
| C43 | flat-layout module, project not installed: `source = ["mod"]`; `mod.py` at the workspace root; no `PYTHONPATH` | exit 1; stderr exactly `run.source: mod is not importable from the job venv (install the project editable)`. An implementation that put the cwd on `sys.path` fails here |
| C44 | installed copy in a workspace venv: `python3 -m venv .venv` in the workspace; `mk_pkg "$(.venv/bin/python -c 'import sysconfig; print(sysconfig.get_paths()["purelib"])')/vpkg"`; `mk_pkg src/epkg`; a `.pth` in that `purelib` holding `$SANDBOX/ws/src`; the script run with `.venv/bin/python`, no `PYTHONPATH`. (a) `source = ["epkg"]`; (b) `source = ["vpkg"]` | (a) exit 0, `run.source` = `["src/epkg"]`: an editable-style install still rewrites. (b) exit 1; stderr starts with `run.source: vpkg resolves to `, ends with `, an installed copy in the job venv (install the project editable)` and contains `/.venv/lib/`. Without the installed check, (b) exits 0 with `.venv/lib/python3.x/site-packages/vpkg` |
| C45 | package at the workspace root: `touch __init__.py` in the workspace; `PYTHONPATH=$SANDBOX`; `source = ["ws"]` | exit 1; stderr starts with `run.source: ws resolves to `, ends with `, outside the workspace (install the project editable)` and contains `/ws`; not rewritten to `.` |
| C46 | `source_pkgs = ["rp.sub"]`; `mk_pkg src/rp src/rp/sub` | exit 0; `run` = `{"source": ["src/rp/sub"], "branch": false}`; no `src/rp/__pycache__` afterwards |
| C47 | top-level module outside the workspace: `source = ["extmod"]`; empty `$SANDBOX/outside/extmod.py`; `PYTHONPATH=$SANDBOX/outside` | exit 1; stderr starts with `run.source: extmod resolves to `, ends with `, outside the workspace (install the project editable)` and contains `/outside/extmod.py`; one line; no out file |
| C48 | path entry that is not a directory: `source = ["src/gone"]`, no `src/gone`, no `PYTHONPATH` | exit 1; stderr exactly `run.source: src/gone is neither a directory nor an importable name`; no out file |

Decide cases, through `derive_config`, the stub venv and the host `python3`:

| Id | Setup | Expected |
|---|---|---|
| D1, D4 and every `decide_ws` case | as today (`decide_ws` now makes `pkg/`) | unchanged expectations |
| D10 | `decide_ws`, then `rmdir pkg`, `mk_pkg src/pkg`; `run_decide MODE=record PYTHONPATH=$S` | as D1's outputs and summary; the derived file parses to `{"tool": {"coverage": {"run": {"source": ["src/pkg"], "branch": false}}}}` |
| D11 | `decide_ws`, then overwrite `pyproject.toml` with `source = ["kayghd_absent_pkg"]`, `branch = true`; `run_decide MODE=record` | exit 1; output contains `::error::testmon: cannot derive a line-only coverage config: run.source: kayghd_absent_pkg is not importable from the job venv (install the project editable)`; `$GITHUB_OUTPUT` has no `pytest-args` line |
| D12 | D4's setup with D11's `pyproject.toml` | exit 0; `selected=false`, `selection=full`, `line-coverage=false`, `pytest-args=` empty; summary exactly `testmon: whole suite — cannot derive a line-only coverage config: run.source: kayghd_absent_pkg is not importable from the job venv (install the project editable)` |

### 5.2 Static checks

- `bash tests/run.sh` → `tests/run.sh: all 10 file(s) passed`.
- `uvx ruff check .github/scripts/line-coverage-config.py` and
  `uvx black --check -l 100 .github/scripts/line-coverage-config.py` → exit 0.
- `python3 .github/scripts/line-coverage-config.py` with one argument still prints the usage
  line (C14 unchanged).

### 5.3 Real-suite check: marginalia on msi (ran before merge; passed)

The check runs the same tree three times, as `run.sh` in the probe directory did: a reference
with today's derived config (package source, no testmon), then a control and a testmon record
run through the **patched** script's config. Run it in the foreground on msi. Each run takes
about 8 minutes. The scratch copy is not a git checkout, so some tests fail or error. The
issue's runs had 4 failed and 23 errors on an older tree. The criterion is not those numbers but
identical counts in all three runs (Expected 2).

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

Expected:
1. `grep -n '"source"' "$W/pkg.toml" "$W/dir.toml"` shows `["marginalia"]` and
   `["src/marginalia"]`. Both have `"branch" = false`.
2. The three `run` lines end with the same passed, failed, skipped and error counts.
3. The Python block exits 0. It prints `ctl tm` and `ref ctl` with equal file counts, equal
   totals and the same statement count. The testmon run's executed lines equal the non-testmon
   run's for every file.
4. The never-executed-files list is the same in all three runs, which is the
   unimported-file check (§4.2). On the probe tree it was `['src/marginalia/__main__.py']`,
   recomputed this session from `ctl_n8.json`. marginalia has no package directory without
   `__init__.py` under `src/marginalia` (`find` this session), so the namespace-subdirectory
   half of `include_namespace_packages` is covered by §3.7's toy, not by this run.

Any difference: stop, keep `$W`, and debug before merge. Delete `$W` afterwards.

Result (msi, marginalia `origin/main` `fdb08d0`): passed. `pkg.toml` named `["marginalia"]` and
`dir.toml` `["src/marginalia"]`, both with branch off. The reference run (package-name config,
no testmon), the control run (patched script's config, no testmon) and the testmon run
(patched script's config, `--testmon --testmon-noselect -n 8`) each ended with 4 failed, 9663
passed, 17 skipped and 23 errors. Each measured 169 files and 24,721 of 25,343 lines, with
identical per-file executed lines in all three. The never-executed list was
`['src/marginalia/__main__.py']` in all three, and branch coverage was off in all three. The
script was then at `aa2fc0b`; the final `f34c40f` derives a byte-identical config.

## 6. Out of scope

- Branch coverage on testmon runs: pytest-testmon refuses it (§3.5).
- Moving the `v2` tag.
- marginalia's workflow, and its decision to skip `coverage-gates` on testmon runs.
- Fixing `forward_lines` upstream (passing a frame, or matching by path). That is a
  pytest-testmon change. This spec works around it in the config it controls.
- Emulating pytest's `sys.path` rules (ini `pythonpath`, rootdir insertion) during resolution
  (§4.2).
- Expanding `$VAR` entries the way coverage.py would: refused (§4.1 step 1).

## 7. Design questions

| # | Question | Resolution |
|---|---|---|
| 1 | How is an entry classified as path or package? | coverage.py's own rule: `os.path.isdir` from the workspace cwd (§3.6, §4.1 step 2). |
| 2 | How is a package resolved? | `importlib.util.find_spec`, the call coverage.py makes, under `.venv/bin/python` (§3.6, §4.1 step 3). |
| 3 | Dotted names | Resolved like coverage.py does, which imports the parents. A parent that raises gives a one-line refusal (C25). Bytecode writing is off (§4.1). A dotted *module* is refused (§3.7, C29). |
| 4 | Namespace package with several locations | Rewritten to every portion inside the workspace. The never-imported-file difference is documented (§4.2, C27). |
| 5 | Single-module source | A top-level module is left as is, since it is forwarded (§3.7, C28). A submodule is refused (C29). A built-in is refused (C36). |
| 6 | Package resolving outside the workspace | Refused, because testmon omits `site-packages`, so an absolute path would not fix the count (§3.5, §3.7, C30). |
| 7 | Importable only through pytest's `pythonpath` or rootdir insertion | Refused as not importable. A flat-layout *package* is a directory already (C23). A flat-layout top-level module of an uninstalled project is refused, with the remedy to install it editable (§4.2, C43). |
| 8 | `source_pkgs` / `source_dirs` | `source_pkgs` is the same bug (§3.7) and gets the same rewrite, into `source` (§4.1 step 6, C31, C32, C37). `source_dirs` and `include` are matched by path and left alone (§4.1). |
| 9 | `include_namespace_packages` unchanged? | Yes for regular packages: same directory walk and flag (§3.6). Toy (§3.7) and the real-suite never-executed list (§5.3 check 4). |
| 10 | Effect on current callers | None on `@v2` (no testmon). marginalia's SHA pin is unaffected until it bumps, and its source resolves (§3.8). |

## 8. Build sequence

| Phase | Work | Size |
|---|---|---|
| 1 | `tests/test_testmon.sh`: helpers, changed C1–C4, C6, `decide_ws`; new C22–C37 with C25b and C25c, C38, C43–C45, D10–D12 (red; C39–C42, C25d–C25g, C46–C48 were added during implementation and review) | 0.25 d |
| 2 | `line-coverage-config.py` `source_entries` and the docstring (§4.3); to green | 0.25 d |
| 3 | `testmon.sh` header comment, README bullet (§4.3); `bash tests/run.sh`, ruff, black (§5.2) | 0.1 d |
| 4 | Real-suite check on msi (§5.3) | 0.4 d |

## Review triage

s1: applied — `2026-12-16-testmon-selection.md` §3.8 `src/gov` spike, §5.1 C1/C2 row, §5.3 V4 baseline; listed in §4.4
s2: applied — §4.2 paragraph after the bullets: claim narrowed to runs that import the package; select-run difference documented as an accepted cost
s3: applied — §5.1 D11/D12 use `kayghd_absent_pkg`
s4: applied — §4.1 step 3 (catch `Exception` and `SystemExit`; fds 1 and 2 to `/dev/null` during `find_spec`, spiked); §5.1 C25b, C25c
s5: applied — §5.3 intro: criterion is identical counts across the three runs
s6: applied — `2026-12-16-testmon-selection.md` §7 row 11 reworded as a hand-written-config probe, §5.3 check pending
s7: applied — §3.4 citation `:1054-1061`
s8: applied — §4.2 pythonpath bullet names the flat-layout top-level module case; refusal remedy `(install the project editable)` on the not-importable message (§4.1 step 3, C24, C37, D11, D12) and the README bullet (§4.3)
r2-N1: applied — §4.1 step 3: flush `sys.stdout` and `sys.stderr` before the redirect and before the restore; C25c states why it fails without the flush
r2-row7: applied — §7 row 7 narrowed to flat-layout packages; the top-level module case is refused (§4.2)
plan-r1-p1: applied — §4.1 definitions (the installed check against the `sysconfig` `*lib` paths, spiked) and steps 4 and 5; §5.1 C44
plan-r1-p2: applied — §5.1 C25c gains an unterminated `sys.stderr.write("partial err")`
plan-r1-p3: applied — §4.1 step 3: stdout is a pipe under `run_capture`; under `derive_config` the captured channel is stderr
plan-r1-p4: applied — §4.1 step 3: claim narrowed to writes through `sys.stdout`/`sys.stderr` and fds 1 and 2; libc-buffered output named as not covered (`/dev/null` under `derive_config`)
plan-r1-p5: applied — §5.1 C43; §7 row 7 cites it
plan-r1-p6: applied — §4.1 step 7 message names the rewritten path; §5.1 C38 asserts it exactly
plan-r1-p7: applied — §5.1 C31 input carries `source_dirs` and `include`, asserted unchanged
plan-r1-p8: applied — §4.1 definitions: inside means under workspace + `/`, the root is refused; §5.1 C45

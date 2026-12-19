---
Date: 2026-12-19
Last revised: 2026-12-19
Status: Plan-ready
Branch: fix/32-shared-scripts-out-of-workspace
Roadmap: KayGHD/KayGHD#32 (follows #31, which moved only python-lint.yml's checkout out of the tree)
Effort: about 1.25 days (see §8)
Depends on: #22, #23, #26, #28, #30 and #31, all merged on `main` (`6e17316`); the dogfood checks in §5.4 need draft pull requests in flash-maxsim and tslp-tools, closed unmerged
Origin: issue #32, research brief and orchestrator rulings Q1-Q5 (`~/.local/state/kayghd-orchestration/KayGHD/32/research-brief.md`, `progress.md` ## Rulings)
closes: ["#32"]
---

# Keep the shared scripts out of the caller's workspace

## 1. Overview

Every shared job checks this repo out at `job.workflow_sha`, sparse to `.github/scripts`, into
`.kayghd-ci/` inside the caller's workspace. Cone mode brings this repo's root files along
(`README.md`, `.gitignore`). Any caller test or tool that walks its own tree then sees those
files as its own. After this change, no job in `python-test.yml`, `rust-pyo3.yml` (jobs `rust`
and `python`), `coverage-gates.yml` or `python-lint.yml` leaves anything at `.kayghd-ci`: no
directory and no symlink. Each job still checks out into `.kayghd-ci`, because
`actions/checkout` only writes under `$GITHUB_WORKSPACE`. A new step, the same in all five jobs,
then moves the checkout to `$RUNNER_TEMP/kayghd-ci`. Every script call reads
`"$RUNNER_TEMP/kayghd-ci/.github/scripts/<file>"`.

No input, output, job id or check name changes. The `tests/check-shared-steps.sh` rules are
extended to cover the move step and to forbid workspace-relative script paths.
`tests/check-skip-additive.sh` grows its allow-lists against the same baseline, and its
contradictory header is settled (§4.5). The three sandbox tests that build `ws/.kayghd-ci` move
to `$RUNNER_TEMP/kayghd-ci`, and one new sandbox test covers the move step. python-lint.yml drops
its #31 symlink and joins the shared layout (ruling Q2).

Corpus research: skipped. The brief's `Corpora:` line is `none`.

## 2. Why this exists

flash-maxsim's published-files gate walks the working tree. On a `python-test.yml@v2` run it
counted `.kayghd-ci/README.md` as a caller file and failed (flash-maxsim PR #160). The caller
worked around it with a `.kayghd-ci/` line in `.gitignore` (flash-maxsim `5f16b66`, still the
last line of its `main` `.gitignore`, `gh api` this session). Any caller with a tree scan
(`os.walk`, `rglob`, `git status` untracked listing) can break the same way on its next run.

#31's symlink does not fix this class. A symlink is still a workspace entry, which non-following
scans list:

- **Git.** Probe this session: a `.kayghd-ci` symlink shows as `?? .kayghd-ci` with a
  `.kayghd-ci/` exclude rule in place (spike S2, §4.6). A dir-only rule does not match a symlink.
- **flash-maxsim's walker.** `tests/_docstring_gate.py` `published_files` runs
  `os.walk(..., followlinks=False)` and treats a symlink as a non-directory entry. It then
  refuses any symlink that no rule ignores: "a published symlink; the mirror refuses to publish
  one" (fetched with `gh api` this session).

So the symlink layout would fail flash-maxsim even with its workaround line. Ruling Q1 settles
the layout: `$RUNNER_TEMP/kayghd-ci` only, with no entry of any kind left at `.kayghd-ci`.

This reverses an accepted trade-off. `docs/specs/2026-12-16-skip-post-merge-if-tested.md` §4.5
(`:464-476`) accepted `.kayghd-ci/` in every python-test and python-lint workspace, and named
"tests that walk Markdown" as a known exposure. That acceptance is superseded here. The old
spec keeps its text as a record.

## 3. Current state

All citations were read or grepped in this worktree at `6e17316` this session.

### 3.1 The shared checkout, per job

Each job runs the same `actions/checkout@v7` step, "Check out the shared scripts", with
`repository: ${{ job.workflow_repository }}`, `ref: ${{ job.workflow_sha }}`,
`path: .kayghd-ci`, `sparse-checkout: .github/scripts` and `persist-credentials: false`:

| Workflow / job | Checkout step | Its `if` | Script calls through `.kayghd-ci/` |
|---|---|---|---|
| `python-test.yml` `test` | `:225-233` | `:226`, native/testmon inputs `\|\| (job.workflow_sha != '' && job.workflow_repository != '')` | `:248` find, `:279` decide `s=`, `:315` setup-rust, `:321` maturin-env, `:401` import-check, `:446` testmon plan, `:467` testmon decide, `:496` `pytest_cmd=(bash .kayghd-ci/…/testmon-passes.sh …)`, `:659` record (9) |
| `rust-pyo3.yml` `rust` | `:132-139` | none | `:154`, `:185`, `:200`, `:229`, `:244`, `:250`, `:256`, `:274` (8) |
| `rust-pyo3.yml` `python` | `:308-315` | none | `:330`, `:361`, `:377`, `:402`, `:416`, `:475`, `:502` (7) |
| `coverage-gates.yml` `gate` | `:92-99` | none (required: `check-shared-steps.sh:327-332`) | `:146` `uv run --no-project python .kayghd-ci/.github/scripts/coverage_gate.py` (1) |
| `python-lint.yml` `lint` | `:67-75` | `:68`, `job.workflow_sha != '' && job.workflow_repository != ''` | `:100`, `:131`, `:215` (3) |

That is 28 call sites (grep, and spike S5 counts the same 28 rewrites).

`python-lint.yml:77-85` is #31's step, "Keep the shared scripts out of the lint run". It runs
`mv .kayghd-ci "$RUNNER_TEMP/kayghd-ci"`, then `ln -s "$RUNNER_TEMP/kayghd-ci" .kayghd-ci`, under
the checkout's `if`. That step is the checkout-then-move precedent this spec generalizes.

`coverage-gates.yml:101-108` already downloads reports to `${{ runner.temp }}/kayghd-reports`,
"Outside the workspace, so a tracked coverage.json cannot collide with it". That is the
precedent for keeping KayGHD artifacts outside the tree.

### 3.2 The scripts do not depend on their location

- No file under `.github/scripts/` names `.kayghd-ci` (`grep -rn kayghd-ci .github/scripts`: no
  output).
- Scripts find their siblings through `$(dirname "$0")`: `testmon.sh:187` (import-check.sh) and
  `testmon.sh:245` (line-coverage-config.py). There is no `cd`, `pushd`, `BASH_SOURCE`,
  `GITHUB_WORKSPACE` use in any script, and the one `__file__` (`import-check.sh:19`) is the imported module's, not the script's (grep).
- Caller files are read relative to `$PWD`, the workspace root (the step's default working
  directory; no step in the four workflows sets `working-directory`, grep). Examples:
  `testmon-passes.sh` calls `.venv/bin/pytest` from the workspace root (its header, `:8`);
  `cargo-each.sh:39-41` resolves workspaces against `$PWD`; `coverage_gate.py` takes
  `--pyproject pyproject.toml` (`coverage-gates.yml:131`).
- The two Python scripts import only the standard library (`coverage_gate.py:35-45`,
  `line-coverage-config.py:32-43`), so the script directory on `sys.path[0]` does not matter.
- `$RUNNER_TEMP` names already in use: `kayghd-tested` (`skip-if-tested.sh:51`),
  `kayghd-testmon` (`testmon.sh:246`), `kayghd-reports` (`coverage-gates.yml:108`) and
  `rustup-init` (`setup-rust.sh:73`). `kayghd-ci` collides with none of them.

### 3.3 Checks and tests that pin the layout

- `tests/check-shared-steps.sh:1-35` (header). It pins "Locate this workflow's commit" and
  "Check out the shared scripts" equal, key for key except `if`, across python-test,
  rust-pyo3 (both jobs) and coverage-gates (`:95-112`, `:313-326`), and the checkout in
  python-lint (`:114-125`). In coverage-gates it requires both steps with no `if`
  (`:327-332`) and the order workspace checkout → Locate → Check out → "Download the test job's
  reports" → "Coverage gates", last (`:333-352`). "Re-publish the PR run's reports" is pinned
  to a fixed mapping (`REPUBLISH_STEP`, `:214-225`, checked `:250-257`). This is the pattern
  for pinning one step's exact content.
- `tests/check-skip-additive.sh`:
  - `BASELINE=5bf399f` (`:40`); `WORKFLOWS` is the three older workflows only, not
    coverage-gates (`:41`).
  - The header holds two sentences that contradict each other (`:33-36`). One says
    "BASELINE stays 5bf399f … a later testmon change grows the allow-lists below against it";
    `git log -L` shows #26 (`73f430c`) added it. The other says "The next change to any of the
    three workflows rebaselines BASELINE to its own pre-change commit, or retires this check";
    #22 (`841d844`) added it. #31 followed the first sentence: it grew `LINT_KEEP_OUT`
    (`:85-89`) and did not rebaseline.
  - Every baseline step after the split point must equal its baseline copy, `if` guarded
    (`guard_all`, `:298-300`; `compare_step`, `:308-322`). The baseline steps that call scripts
    therefore pin `.kayghd-ci/` text: python-test "Set up Rust", "Native build env" and "Import
    the native module" (5bf399f `:207`, `:213`, `:292`), and rust-pyo3 setup-rust, cargo-each,
    maturin-env and import-check (5bf399f `:134-316`, 9 sites; `git show 5bf399f:…` grep).
  - The fixed testmon mappings pin `.kayghd-ci/` at `:170`, `:191` and `:220`.
  - New skip-if-tested steps are checked by name and position only (`new_steps`, `:303-305`):
    "The skip-if-tested steps' contents are check-shared-steps.sh's to check" (`:20-21`).
- The three sandbox tests build `ws/.kayghd-ci/.github/scripts` as a symlink to this repo's
  scripts, then run an extracted `run` body (`extract_run`, `tests/lib.sh:77-96`):
  - `tests/test_gpu_lock_inputs.sh:38-39`;
  - `tests/test_testmon.sh:777-778`, in `run_pytest_step`;
  - `tests/test_coverage_gates_workflow.sh:13` (`SCRIPT=.kayghd-ci/…`, used in the expected
    argv at `:88`) and `:44`, `:59` (`mk_e2e_uv`).

  `setup_sandbox` exports a per-sandbox `RUNNER_TEMP="$SANDBOX/runner-temp"`
  (`tests/lib.sh:18`, `:25`).
- Baseline: `bash tests/run.sh` prints `tests/run.sh: all 12 file(s) passed`, and
  `uvx --from actionlint-py==1.7.12.25 actionlint` exits 0 with no `shellcheck` on `PATH`
  (both run this session; with `shellcheck` on `PATH` it reports 9 pre-existing SC2016 infos
  on `6e17316`, measured by the spec review).
- `README.md` has no `.kayghd-ci` mention (grep: 0 lines). Its shared-scripts sentences
  (`:45`, `:49`) describe what is checked out, not where it lives, so it does not change.

### 3.4 Runner and actions/checkout behaviour (source read this session)

- **`path` must be under the workspace.** actions/checkout `v7` (tag `v7.0.1`, `3d3c42e`) reads
  `path` as "Relative path under $GITHUB_WORKSPACE to place the repository" (`action.yml:56`).
  `src/input-helper.ts:51` throws "Repository path '…' is not under '…'". So the checkout
  cannot target `$RUNNER_TEMP` directly.
- **Clean on the workspace checkout.** `clean` defaults to true: "Whether to execute
  `git clean -ffdx && git reset --hard HEAD` before fetching" (`action.yml:57-59`).
  `prepareExistingDirectory` runs `tryClean()`, which is `git clean -ffdx`
  (`src/git-command-manager.ts:480-481`, `src/git-directory-helper.ts:91-107`). When the
  existing directory has no `.git`, has another fetch URL, or the clean fails, it deletes the
  directory's contents instead (`src/git-directory-helper.ts:26-30`, `:116-123`). Each shared
  job's first checkout step is `- uses: actions/checkout@v7` with no `clean` input (coverage-gates sets only `fetch-depth: 2`)
  (`python-test.yml:208`, `rust-pyo3.yml:116`, `python-lint.yml:65`, `coverage-gates.yml`
  first step, pinned by `check-shared-steps.sh:340-345`). So `clean` is on.
- **Post-step cleanup.** The post step of the shared-scripts checkout returns at once when
  `<path>/.git/config` does not exist (`src/git-source-provider.ts:329-336`, `cleanup`). Once
  `.kayghd-ci` has moved away, that post step is a silent no-op. Under #31's symlink it followed
  the link. With `persist-credentials: false` there are no credentials to remove anyway.
- **`$RUNNER_TEMP` is per job.** actions/runner (`main`, `55f52e5`), `TempDirectoryManager`:
  `InitializeTempDirectory` deletes the temp folder's contents at job start, and
  `CleanupTempDirectory` deletes them at job end (`JobRunner.cs:180`, `:303`, `:392`). Both use
  `continueOnContentDeleteError: true`, so a file the runner cannot delete survives into the
  next job on that runner, silently.

## 4. Desired state

### 4.1 Layout: checkout, then move to `$RUNNER_TEMP/kayghd-ci` (ruling Q1)

**Contract.** After the move step, `$RUNNER_TEMP/kayghd-ci/.github/scripts/` holds the scripts
at `job.workflow_sha`, and nothing named `.kayghd-ci` exists in `$GITHUB_WORKSPACE`. This holds
in every job of the four workflows whose checkout ran.

**Why checkout-then-move, not a hand-written `git` fetch into `$RUNNER_TEMP`.** actions/checkout
cannot write outside the workspace (§3.4). A hand-written fetch would duplicate checkout's
token handling, sparse cone setup and retry logic in five jobs. The move is two shell lines, and
python-lint.yml has run it in production since #31 (`python-lint.yml:84`). Accepted trade-off:
between the checkout step and the move step, `.kayghd-ci` exists in the workspace. No caller
code runs in that window.

**Paths: literal `"$RUNNER_TEMP/kayghd-ci/.github/scripts/<file>"` in each `run`, not an
exported variable.**
- **Accepted cost:** 28 literal path edits (§3.1), not one indirection.
- **No new step-to-step contract.** A `GITHUB_ENV` variable would be one. It would also leak
  into every later step's environment, including the caller's pytest process.
- **`$RUNNER_TEMP` is set for every step.** It is the shell variable python-lint.yml's move step
  and `testmon.sh:237-258` already use.
- **Sandbox tests rule out `${{ runner.temp }}`.** The tests run extracted `run` text with
  `RUNNER_TEMP` exported per sandbox (`tests/lib.sh:25`). An unexpanded `${{ runner.temp }}` in
  that text is a bash "bad substitution". `${{ runner.temp }}` stays where it is today, in
  `with:`/`env:` values (`coverage-gates.yml:108`, `:125`).

Each path is one double-quoted word that ends at the file name:

| Before | After |
|---|---|
| `run: bash .kayghd-ci/.github/scripts/skip-if-tested.sh find` | `run: bash "$RUNNER_TEMP/kayghd-ci/.github/scripts/skip-if-tested.sh" find` |
| `s=.kayghd-ci/.github/scripts/skip-if-tested.sh` | `s="$RUNNER_TEMP/kayghd-ci/.github/scripts/skip-if-tested.sh"` |
| `pytest_cmd=(bash .kayghd-ci/.github/scripts/testmon-passes.sh "${#cov_args[@]}" "${cov_args[@]}")` | `pytest_cmd=(bash "$RUNNER_TEMP/kayghd-ci/.github/scripts/testmon-passes.sh" "${#cov_args[@]}" "${cov_args[@]}")` |
| `uv run --no-project python .kayghd-ci/.github/scripts/coverage_gate.py "${args[@]}"` | `uv run --no-project python "$RUNNER_TEMP/kayghd-ci/.github/scripts/coverage_gate.py" "${args[@]}"` |

The rewrite is mechanical. It is the regex `\.kayghd-ci/(\.github/scripts/[\w.-]+)` →
`"$RUNNER_TEMP/kayghd-ci/\1"` over the four workflow files. Spike S5 applied it to a `/tmp` copy
of the four workflows and got `coverage-gates.yml 1, python-lint.yml 3, python-test.yml 9,
rust-pyo3.yml 15, total 28`. After it, the only `.kayghd-ci` strings left were the five
`path: .kayghd-ci` lines and python-lint's #31 step. With the repo's `.github/actionlint.yaml`,
`uvx --from actionlint-py==1.7.12.25 actionlint` exited 0 on the rewritten copy. (shellcheck was not on
this host's `PATH` for that run; the spec review ran the shellcheck pass, §7 row 6.)

The `path: .kayghd-ci` of each checkout does not change. So "Check out the shared scripts" stays
byte-identical, and its cross-job equality rule (`check-shared-steps.sh:95-125`, `:313-326`)
and its baseline copy in check-skip-additive need no change.

### 4.2 The move step (rulings Q1, Q3)

One step, inserted **immediately after** "Check out the shared scripts" in each of the five
jobs:

```yaml
      # actions/checkout writes only under the workspace; the scripts move to the job's
      # temp directory so no tree scan of the caller's workspace finds them. The rm comes
      # first because mv onto an existing directory moves into it.
      - name: Move the shared scripts out of the workspace
        if: <exactly the same job's "Check out the shared scripts" `if`, or no `if` when it has none>
        run: |
          rm -rf "${RUNNER_TEMP:?}/kayghd-ci"
          mv .kayghd-ci "$RUNNER_TEMP/kayghd-ci"
```

Per job, the `if`:
- **python-test `test`:** the `:226` expression verbatim.
- **python-lint `lint`:** `${{ job.workflow_sha != '' && job.workflow_repository != '' }}`.
- **rust-pyo3 `rust` and `python`, and coverage-gates `gate`:** no `if`. coverage-gates
  requires none on its shared steps (`check-shared-steps.sh:327-332`), and the move step follows
  that rule.

The name is job-neutral (ruling Q3). The comment carries no issue number, SHA or date (docstring
hygiene).

**Failure modes, each with the behaviour chosen:**

1. **Checkout skipped** (python-test without native/testmon inputs on a runner without
   `job.workflow_*`; python-lint likewise). The move's `if` is the checkout's `if`, so the move
   is skipped too. A bare `mv` would otherwise fail on a missing `.kayghd-ci`. Downstream steps
   behave as today:
   - "Skip if tested" tests `[[ -f "$s" ]]`, which is false, and takes its no-scripts branch
     (`python-test.yml:279-288`).
   - find and record fail under `continue-on-error` (the
     `2026-12-16-skip-post-merge-if-tested.md` §4.5 note at `:420`).

   check-shared-steps pins this equality (§4.4).
2. **Locate failed** (native/testmon inputs, no `job.workflow_*`). The job is already failing.
   The move's implicit `success()` skips it, as it skips the checkout.
3. **`$RUNNER_TEMP/kayghd-ci` already exists** (empirical question 3). The runner empties
   `$RUNNER_TEMP` at job start (§3.4), but with `continueOnContentDeleteError`, so a leftover is
   possible. Spike S3 shows that a plain `mv` onto an existing directory **nests silently with
   rc 0** (`…/kayghd-ci/.kayghd-ci/…`). Every later script call would then miss its file. That
   is why `rm -rf` runs first:
   - with `rm -rf` first, the stale directory is replaced (S3b);
   - with a stale *file* at that path, plain `mv` fails, while `rm -rf` then `mv` succeeds
     (S3c);
   - if `rm -rf` cannot delete the leftover, the step fails under bash `-e`. That is a loud
     stop, never a nested layout.
4. **`RUNNER_TEMP` empty or unset.** `${RUNNER_TEMP:?}` aborts the step before `rm` runs, so
   it can never become `rm -rf /kayghd-ci`. The runner always sets it, so this is defence only.
   §5.1 M4 tests it.
5. **Stale `.kayghd-ci` in a persistent self-hosted workspace** (empirical question 2): a
   directory from an older @v2 python-test/rust/coverage run, or #31's symlink from an older
   python-lint run. The job's first step, the workspace checkout with default `clean: true`,
   runs `git clean -ffdx`. Spike S2 shows that removes a nested git repository at `.kayghd-ci/`
   and a `.kayghd-ci` symlink, without following the link. When the workspace cannot be cleaned
   or has no `.git`, checkout deletes its contents instead (§3.4). The new layout therefore
   needs no removal of its own. In any case, checkout re-creates `.kayghd-ci` fresh, and the
   move replaces any `$RUNNER_TEMP` copy.
6. **A caller repo that tracks a path named `.kayghd-ci`.** Unchanged from today: the shared
   checkout would collide with it either way. No current caller does (flash-maxsim ignores it;
   the brief §3 read every caller's workflows). Not handled.

### 4.3 Every downstream step, and why it keeps working (empirical question 1)

| Step / feature | What it reads | Why the move is safe |
|---|---|---|
| skip-if-tested find / decide / record (#22), all four jobs that carry them | `$RUNNER_TEMP/kayghd-tested/…` for preimage and record (`skip-if-tested.sh:238`, `:288`, `:312`, `:391`); the tested tree is `git rev-parse HEAD^{tree}` (`skip-if-tested.sh:107`) | Scripts are now invoked by an absolute path. Each reads the caller's tree through git, and the git cwd is still the workspace. An untracked entry never entered the tree hash anyway. Decide's `[[ -f "$s" ]]` guard keeps its meaning with the new `s=` (spike S4: the guard sees the file at the new path). |
| Re-publish the PR run's reports | `steps.tested.outputs.reports-dir`, under `$RUNNER_TEMP/kayghd-tested/in` | Not a script path. Unchanged. |
| testmon plan / decide (#23, #26, #28) | `testmon.sh` from `$PWD`; siblings via `$(dirname "$0")` (`:187`, `:245`); `--cov-config=$RUNNER_TEMP/kayghd-testmon/coverage.toml` (`:258`) | `$0` is now the absolute `$RUNNER_TEMP/kayghd-ci/.github/scripts/testmon.sh`, so `dirname` gives the script directory. Spike S4 ran `testmon.sh bogus` through the new path from a sandbox workspace and got its usage error, rc 1. The `--cov-config` path never named `.kayghd-ci`. The cache key prefix hashes `toJSON(inputs)` only, so existing testmon records stay valid. |
| pytest two-pass (`testmon-passes.sh`) | `.venv/bin/pytest` relative to `$PWD` | The array element is one quoted absolute word. Spike S4 printed `[bash][…/kayghd-ci/.github/scripts/testmon-passes.sh][0]`. |
| setup-rust, maturin-env, cargo-each, import-check | `$RUNNER_TEMP/rustup-init`, `$GITHUB_ENV`, `$PWD` | No location dependence (§3.2). |
| coverage-gates (#30) `Coverage gates` | `uv run --no-project python <script>` with `--pyproject pyproject.toml` and `--coverage-json $REPORTS/coverage.json` | `--no-project` skips project discovery. The cwd stays the workspace, so `pyproject.toml` and `git diff` resolve as today. The script imports only the stdlib (§3.2). |
| Coverage `source` / pytest collection | caller config | The scripts are not imported or run under the caller's coverage. pytest's default `norecursedirs` already skipped `.kayghd-ci` (brief §1). Moving the scripts out removes nothing either tool used. |

### 4.4 `tests/check-shared-steps.sh` (ruling Q3)

Add to the script and to its header (`:1-35`), in the header's style:

- `MOVE = "Move the shared scripts out of the workspace"`.
- `MOVE_STEP`, a fixed mapping in the `REPUBLISH_STEP` pattern (`:214-225`, `:250-257`):
  `{"name": MOVE, "run": 'rm -rf "${RUNNER_TEMP:?}/kayghd-ci"\nmv .kayghd-ci "$RUNNER_TEMP/kayghd-ci"\n'}`.
  Every job's copy, minus `if`, must equal it. This is the one place that pins the
  move's text.
- In each of python-test `test`, rust-pyo3 `rust` and `python`, python-lint `lint` and
  coverage-gates `gate`:
  - the job has exactly one MOVE step, at index `index(CHECKOUT) + 1`;
  - it equals `MOVE_STEP` key for key, except `if`;
  - its `if` equals that job's CHECKOUT `if`: both absent, or the same string.

  Failure lines read `<file> job '<id>' has no step 'Move the shared scripts out of the
  workspace'`, `… must come immediately after 'Check out the shared scripts'`,
  `… differs from the contract` and `… if must equal its 'Check out the shared scripts' if`.
- coverage-gates order chain (`:336`): `[SHARED[0], SHARED[1], MOVE, DOWNLOAD_REPORTS, GATES]`.
  The no-`if` loop (`:327-332`) covers MOVE too.
- **No workspace-relative script path.** No step `run` in any job of the four workflows contains
  the substring `.kayghd-ci/`. The move's own `mv .kayghd-ci "…"` has no slash after the name,
  and the `path: .kayghd-ci` values are `with:`, not `run`. Failure line:
  `<file> job '<id>' step '<name>' run names .kayghd-ci/: call the scripts at
  "$RUNNER_TEMP/kayghd-ci/.github/scripts/"`. This one predicate covers coverage-gates, which
  check-skip-additive does not read.

### 4.5 `tests/check-skip-additive.sh` (Q4: grow the allow-lists, keep `BASELINE=5bf399f`)

**Decision: grow, do not rebaseline. Delete the #22-era sentence.** Evidence:

- The "grows" sentence is the later one (#26, `73f430c`). It replaced the "rebaselines"
  sentence (#22, `841d844`) in practice.
- The two workflow changes since then, #26 and #31, both grew the allow-lists (`git log`,
  §3.3).
- Rebaselining to `6e17316` would make the skip-if-tested and testmon allow-lists vacuous: about
  250 lines of fixed mappings (`:64-238`). The check would then reduce to "#32 only moved paths
  and added a step", which check-shared-steps already enforces more directly (§4.4).

Accepted cost: the check keeps one more allow-list rule.

Changes:

1. **Header `:33-36`** becomes exactly: `# BASELINE stays 5bf399f, the commit before
   skip-if-tested and testmon: a later change to the three workflows grows the allow-lists
   below against it.` Item (2) (`:9-28`) is reworded to name the new insertion and the path
   rule (below), and the `Keep the shared scripts out of the lint run` wording goes.
2. **The move step.** `MOVE = "Move the shared scripts out of the workspace"`. It is inserted
   after `SHARED` by name only (`new_steps((MOVE,))`), because its contents are
   check-shared-steps.sh's to check. That is the same division as for the skip-if-tested steps
   (`:20-21`).
   - `expect_python_test` returns
     `head + new_steps((MOVE,) + NEW_DECISION) + body + …`.
   - `expect_rust_pyo3` returns `head + new_steps((MOVE,) + NEW_DECISION) + …`.
   - `expect_python_lint` replaces `head.append((LINT_KEEP_OUT["name"], LINT_KEEP_OUT))` with
     `head += new_steps((MOVE,))`.
   - `LINT_KEEP_OUT` (`:85-89`) is deleted. `LINT_SHARED_IF` stays, used by `lint_shared`
     (`:386`).
3. **The path rule.** Add `relocated(step)`: when `run` is a string, it applies
   `re.sub(r'\.kayghd-ci/(\.github/scripts/[\w.-]+)', r'"$RUNNER_TEMP/kayghd-ci/\1"', run)`.
   It applies to every guarded baseline step in `rest` (in `guard_all` over baseline steps, or
   just after it; the plan picks which). This follows the existing plain-replacement allow-list
   (`PYTEST_RUN_EDITS`, `:225-233`).
4. **The fixed testmon mappings** (`:170`, `:191`, `:220`) are edited to the new text:
   `run: bash "$RUNNER_TEMP/kayghd-ci/.github/scripts/testmon.sh" plan`,
   `… testmon.sh" decide`, and
   `'  pytest_cmd=(bash "$RUNNER_TEMP/kayghd-ci/.github/scripts/testmon-passes.sh" "${#cov_args[@]}" "${cov_args[@]}")\n'`.
   They describe the working copy, so they carry its exact text.

### 4.6 Spikes (run this session; throwaway, under `/tmp/spike32/`)

- **S2: git clean and the symlink listing.** A repo with a nested git repository at
  `.kayghd-ci/` and an untracked symlink. `git status --porcelain --ignored` showed
  `?? .kayghd-ci/` and `?? link-like`. `git clean -ffdx` then printed `Removing .kayghd-ci/` and
  `Removing link-like`, rc 0, and left only `a.txt` and `.git`. Next, a `.kayghd-ci` symlink
  under a `.kayghd-ci/` exclude rule: `git status --porcelain` printed `?? .kayghd-ci`, and
  `git clean -ffdx` printed `Removing .kayghd-ci`. The link target directory still existed.
- **S3: move onto an existing target** (GNU coreutils `mv` 9.11):
  - **S3a:** plain `mv .kayghd-ci <temp>/kayghd-ci` with the target directory present. rc 0,
    but the result was `<temp>/kayghd-ci/.kayghd-ci/.github/scripts/x.sh` next to the old
    `x.sh`: silently nested.
  - **S3b:** `bash -e -c 'rm -rf <temp>/kayghd-ci; mv .kayghd-ci <temp>/kayghd-ci'` with the
    target present. rc 0. Only `<temp>/kayghd-ci/.github/scripts/x.sh`, with content `new`
    (not `old`), and the workspace listing was empty.
  - **S3c:** target is a file. Plain `mv` failed, rc 1 (`cannot overwrite non-directory`).
    `rm -rf` then `mv` gave rc 0 and the right layout.

  (These spikes used literal `/tmp/spike32/…` paths for `$RUNNER_TEMP`. A variable-path
  `rm -rf` was refused by this session's command guard, so the `${RUNNER_TEMP:?}` form itself is
  tested in §5.1, not here.)
- **S4: calls through the new path.** Scripts linked at `<temp>/kayghd-ci/.github/scripts`,
  cwd a sandbox workspace, `RUNNER_TEMP=<temp>`:
  - `bash "$RUNNER_TEMP/kayghd-ci/.github/scripts/testmon.sh" bogus` printed
    `::error::usage: testmon.sh <plan|decide>`, rc 1;
  - the decide guard `[[ -f "$s" ]]` was true;
  - the `pytest_cmd` array held three words;
  - the workspace stayed empty.
- **S5: the rewrite plus actionlint**, as in §4.1.

## 5. Validation

### 5.1 New: `tests/test_shared_scripts_move.sh`

It extracts "Move the shared scripts out of the workspace" from `python-test.yml` job `test`
(`extract_run`, `tests/lib.sh:79`). check-shared-steps makes every other job's copy equal to it.
Each case runs `bash --noprofile --norc -eo pipefail <body>` from `$SANDBOX/ws` after
`setup_sandbox`. `$SANDBOX/ws/.kayghd-ci/.github/scripts/x.sh` contains `new`.

| # | Setup | Expected |
|---|---|---|
| M1 | `$RUNNER_TEMP` empty | rc 0. `$RUNNER_TEMP/kayghd-ci/.github/scripts/x.sh` reads `new`. `ls -A "$SANDBOX/ws"` is empty. |
| M2 | `$RUNNER_TEMP/kayghd-ci/.github/scripts/x.sh` reads `old` | rc 0. The file reads `new`. `$RUNNER_TEMP/kayghd-ci/.kayghd-ci` does not exist. The workspace is empty. |
| M3 | `$RUNNER_TEMP/kayghd-ci` is a regular file | rc 0, as M1. |
| M4 | `RUNNER_TEMP=` (empty) passed to the run | rc ≠ 0. Output contains `RUNNER_TEMP`. `$SANDBOX/ws/.kayghd-ci/.github/scripts/x.sh` still exists. |

`tests/run.sh` then reports 13 files.

### 5.2 Updated sandbox tests

Each builds `"$RUNNER_TEMP/kayghd-ci/.github"` after `setup_sandbox` and links
`"$RUNNER_TEMP/kayghd-ci/.github/scripts"` → `$REPO_DIR/.github/scripts`. It creates nothing at
`ws/.kayghd-ci`. Each existing case keeps its expected result:

- `tests/test_gpu_lock_inputs.sh:38-39`. Every existing case passes unchanged.
- `tests/test_testmon.sh:777-778` (`run_pytest_step`). The S-cases pass unchanged. On the
  two-pass case, the stub pytest log is still the two lines today's expectation names. This
  proves `pytest_cmd` reaches `testmon-passes.sh` through the new path.
- `tests/test_coverage_gates_workflow.sh`:
  - `SCRIPT` is set per case after `setup_sandbox`, as
    `SCRIPT="$RUNNER_TEMP/kayghd-ci/.github/scripts/coverage_gate.py"`, because `RUNNER_TEMP` is
    per sandbox.
  - The expected argv (`:88`) then reads
    `run --no-project python <that path> --coverage-json …`.
  - `mk_e2e_uv` (`:44`, `:59`) links under `$RUNNER_TEMP`.
  - The end-to-end cases still produce `**Floor check:** skipped`.

### 5.3 Static checks

- `uvx --from actionlint-py==1.7.12.25 actionlint` exits 0 with no `shellcheck` on `PATH`. With `shellcheck` on `PATH` it reports exactly the 9 SC2016 info findings `6e17316` already reports, and none in a new or rewritten `run`. Optional, to run the
  shellcheck pass on a host without it: put `uvx --from shellcheck-py shellcheck` on `PATH` first.
- `bash tests/check-shared-steps.sh` prints `check-shared-steps.sh: ok`. Negative probes, each
  on a scratch copy of the workflows and not committed, must fail with the named line:
  - **P1:** drop the `rm -rf` line from rust-pyo3 `python`'s MOVE → `differs from the contract`.
  - **P2:** put MOVE after "Find a PR run that tested this state" in python-lint
    → `must come immediately after`.
  - **P3:** delete python-test's MOVE `if` → `if must equal its 'Check out the shared scripts' if`.
  - **P4:** add `if: ${{ always() }}` to coverage-gates' MOVE → the same line, plus
    `must have no if`.
  - **P5:** revert one call in coverage-gates to `.kayghd-ci/.github/scripts/coverage_gate.py`
    → `run names .kayghd-ci/`.
  - **P6:** change python-test's MOVE `run` in every job alike, e.g. drop `:?`
    → `differs from the contract` (the `MOVE_STEP` pin).
- `bash tests/check-skip-additive.sh` prints `check-skip-additive.sh: ok`. Negative probes:
  - **P7:** remove MOVE from rust-pyo3 `rust` → `steps are […], expected […]`.
  - **P8:** leave rust-pyo3 "Set up Rust" at `.kayghd-ci/…` → the shared-steps P5 line; this
    script reports `key 'run' differs`.
- `grep -rn '\.kayghd-ci/' .github/workflows` prints nothing.
  `grep -c 'RUNNER_TEMP/kayghd-ci/.github/scripts/' .github/workflows/*.yml` sums to 28.
- `git diff 6e17316 -- .github/workflows | grep '^[-+] *[a-z-]*:' | grep -v 'run:\|name:\|if:'`
  shows no `on:`/`inputs`/`outputs`/`runs-on` line. Together with check-skip-additive's (1) and
  (3) rules, this is the "no contract change" guarantee.
- `bash tests/run.sh` prints `tests/run.sh: all 13 file(s) passed`.

### 5.4 Dogfood (before merge; `kayghd:verify-change`; settled verification plus ruling Q5)

Push the branch. `<fix>` is its head SHA. Make every caller change on a scratch branch, open
it as a draft PR, and close it unmerged. Delete the scratch branch afterwards.

- **flash-maxsim, branch `scratch/kayghd-32-verify`** (python-test, coverage-gates and
  python-lint, self-hosted `remote-gpu`, `test.yml:25-47`):
  - pin `python-test.yml`, `coverage-gates.yml` (`test.yml`) and `python-lint.yml` (`lint.yml`)
    to `@<fix>`;
  - delete the `.kayghd-ci/` line and its comment from `.gitignore`;
  - add a temporary `tests/test_zz_kayghd_workspace.py` (below).
- **tslp-tools, branch `scratch/kayghd-32-verify`:**
  - pin `rust-pyo3.yml@v2` (`.github/workflows/ci.yml:30`) to `@<fix>`;
  - add the same temporary test as `bindings/python/tests/test_zz_kayghd_workspace.py`. Its
    `pytest-args: bindings/python/tests -q` collects it, and the cwd is the workspace root.

**How the untracked listing is captured.** The temporary test runs inside the reusable job, in
the caller's workspace, after the move step:
1. it runs `git status --porcelain --ignored --untracked-files=all` from
   `git rev-parse --show-toplevel`;
2. it asserts that no line's path starts with `.kayghd-ci`, and that
   `os.path.lexists(<toplevel>/.kayghd-ci)` is False;
3. its assertion message carries the full listing.

It passes only when no entry exists. flash-maxsim's own published-files tests, run with the
`.gitignore` line removed, are a second, independent check of the same property.

| # | Run | Expected, read with `gh run view <id> --json jobs` and `gh run view <id> --log` |
|---|---|---|
| V1 | flash-maxsim draft PR, `pull_request` run | `test / test`, `coverage-gates / gate` and `lint / lint (3.12)` conclude `success`. pytest reports `test_zz_kayghd_workspace.py` passed, and `test_published_files_equals_git_selection`, `test_published_files_is_the_mirror_selection` and `test_published_text_carries_no_provenance` passed |
| V2 | tslp-tools draft PR, `pull_request` run | `rust-pyo3 / rust` and `rust-pyo3 / python` conclude `success`. pytest reports `test_zz_kayghd_workspace.py` passed |
| V3 | Every job log of V1 and V2 | "Move the shared scripts out of the workspace" concluded `success`. The logs contain no `No such file or directory` and no `kayghd-ci/.kayghd-ci`. The steps run under `continue-on-error` (find, record) would hide a bad path, so V4 checks them separately |
| V4 | Each V1/V2 run's artifacts (`gh api repos/KayGHD/<repo>/actions/runs/<id>/artifacts`) | A `kayghd-tested-*` record artifact exists for each of the four jobs that record (python-test `test`, python-lint `lint` (one leg, `python-versions: '["3.12"]'`), rust-pyo3 `rust` and `python`), proving that `skip-if-tested.sh record` ran from the new path. The flash-maxsim `test` job also uploaded `reports` |
| V5 | flash-maxsim `test / test` summary | The python-test summary lines it shows on `v2` today (coverage, pyright) appear unchanged. No `Ran in full: … shared scripts were not checked out` line |

The coverage-gates and rust jobs run no caller code, so their workspace listing is not observed
directly. They rest on V3 (the move step succeeded, and the gate script and cargo-each ran from
the new path), on §5.1, and on the `run`-text predicate in §5.3. Accepted.

## 6. Out of scope

- **Moving the `v2` tag.** The tracker moves it after merge, with the user's go.
- **Any caller-repo change.** flash-maxsim's `.kayghd-ci/` `.gitignore` line stays. §5.4 removes
  it only on a scratch branch. Removing it for real, after `v2` moves, is a caller follow-up.
- **Grepping the other callers for tree scans** (brief §1, unverified). The fix removes the
  entry for every caller, so the survey would change nothing here.
- **Editing the superseded text** in `docs/specs/2026-12-16-skip-post-merge-if-tested.md` §4.5
  and the plans that cite `.kayghd-ci/` paths. They remain records.
- **README.** It does not describe the layout (§3.3).

## 7. Design questions

| # | Question | Resolution |
|---|---|---|
| 1 | Symlink at `.kayghd-ci` or `$RUNNER_TEMP`-only? | `$RUNNER_TEMP`-only (ruling Q1, §2, §4.1). |
| 2 | Literal paths or one exported variable? | Literal quoted `"$RUNNER_TEMP/kayghd-ci/.github/scripts/<file>"` (§4.1). Trade-off: 28 edits, no new step-to-step contract. |
| 3 | Does python-lint join the layout? | Yes, and it drops its symlink (ruling Q2, §4.2). Lint invocations are unchanged; only its three script paths and the move step change. |
| 4 | How is the move step pinned? | check-shared-steps pins its text (`MOVE_STEP`), its position immediately after the checkout, and its `if` = the checkout's `if` in every job. check-skip-additive checks its name and position only (ruling Q3, §4.4, §4.5). |
| 5 | check-skip-additive header: rebaseline or grow? | Grow against `5bf399f`, and delete the #22-era sentence (§4.5, with `git log -L` evidence). |
| 6 | Does actionlint's shellcheck pass accept the new run bodies? | Yes. With `uvx --from shellcheck-py shellcheck` (0.12.0) on `PATH`, actionlint 1.7.12.25 reports on the rewritten workflows the same 9 SC2016 info findings it reports on `6e17316` (pre-existing single-quoted summary `echo`s), and none in a new or rewritten `run`. No workflow in this repo runs actionlint in CI, so this local run is the check. |
| 7 | Live check for rust-pyo3? | tslp-tools draft PR (ruling Q5, §5.4 V2). |
| 8 | Empirical question 1 (anything relying on the workspace location)? | No (§3.2, §4.3, spike S4). |
| 9 | Empirical question 2 (stale `.kayghd-ci` in a persistent workspace)? | Removed by the workspace checkout's `git clean -ffdx` or content delete. No removal step is needed (§3.4, §4.2 mode 5, spike S2). |
| 10 | Empirical question 3 (re-run with `$RUNNER_TEMP/kayghd-ci` present)? | Plain `mv` nests silently. `rm -rf` first fixes it (spike S3, §4.2 mode 3, §5.1 M2/M3). |

## 8. Build sequence

| Phase | Work | Size |
|---|---|---|
| 1 | `tests/test_shared_scripts_move.sh` (§5.1) against the move step added to python-test.yml first (TDD: the test fails while the step is absent) | 0.25 day |
| 2 | The move step in the other four jobs and the 28-path rewrite (§4.1, §4.2); python-lint's #31 step and comment replaced; actionlint green | 0.25 day |
| 3 | `check-shared-steps.sh` (§4.4) and `check-skip-additive.sh` (§4.5), with probes P1-P8 run by hand | 0.25 day |
| 4 | The three sandbox tests (§5.2); `bash tests/run.sh` green (13 files) | 0.25 day |
| 5 | Dogfood V1-V5 (§5.4); close the scratch PRs | 0.25 day |

## Review triage

Spec review round 1 (`~/.local/state/kayghd-orchestration/KayGHD/32/spec-review/triage.jsonl`; orchestrator ruled all six FIX-NOW):

- sr1-I1 (§7 row 6 cited a nonexistent `lint.yml`): applied — §7 row 6 now cites the review's actionlint + shellcheck 0.12.0 run (9 pre-existing SC2016 infos, none new); §4.1 S5 note updated
- sr1-A1 (actionlint gate is host-dependent): applied — §5.3 states the no-shellcheck condition, the 9-info baseline and the optional `uvx --from shellcheck-py` run; §3.3 baseline line qualified
- sr1-A2 (coverage-gates' first checkout has `fetch-depth: 2`): applied — §3.4 "no `clean` input"
- sr1-A3 (rust-pyo3 baseline count 10 → 9): applied — §3.3
- sr1-A4 (`__file__` in import-check.sh:19): applied — §3.2 claim narrowed
- sr1-A5 (matrix-suffixed check name): applied — §5.4 V1 `lint / lint (3.12)`
- cr1-M1 (code review): applied — §4.4 and §5.3 now name MOVE_STEP and "differs from the contract", matching check_move

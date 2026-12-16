---
Date: 2026-12-16
Last revised: 2026-12-16
Status: Draft for review
Branch: feat/20-skip-post-merge-if-tested
Roadmap: KayGHD/KayGHD#20 (companion: #21, pytest-testmon)
Effort: about 4 days (see §8)
Depends on: nothing in code; caller verification needs a private probe repo and a PenStock scratch branch (§5.4)
Origin: issue #20, research brief and orchestrator rulings R1–R9 (scratch dir `~/.local/state/kayghd-orchestration/KayGHD/20/`)
closes: ["#20"]
---

# Skip the post-merge run when its tree already passed on the pull request

## 1. Overview

On a push to a caller's default branch, each job of `python-test.yml`, `python-lint.yml` and
`rust-pyo3.yml` looks for a record, left by a green `pull_request` run of the same caller
workflow, of having tested exactly the state the push would test: the same tree (the test merge
commit's tree, never the PR head's), the same shared-workflow revision, the same job, the same
inputs and the same matrix leg, with the full suite. When it finds one it skips every remaining
step, re-publishes that PR run's `reports` artifact (python-test only), concludes `success`, and
writes a job summary that links the PR run and names the tree. In every other case, including any
lookup error, it runs in full and the summary says why.

The behaviour sits behind a new boolean input `skip-if-tested`, default `true`, identical in all
three workflows. Every `pull_request` job records its tested state whatever the input says. One
new shared script, `.github/scripts/skip-if-tested.sh`, holds all the logic; the workflows only
wire it in and guard their steps.

## 2. Why this exists

A squash or merge of a PR whose base did not move produces a commit whose tree is the tree the
PR's last `pull_request` run checked out (GitHub's test merge commit). The push run on the default
branch then re-tests a tree that already passed.

- Real data, PenStock, 12 most recent merged PRs (`/tmp/orch-20-probe/result2.txt`, produced by
  `/tmp/orch-20-probe/probe2.sh`, which reads the tested merge commit from each last green PR
  run's checkout log): the squash commit's tree equals the tested tree in 11 of 12. The one miss,
  #903, is the one whose base moved (`base_same=N`). Verified this session by reading the file.
- The reachable saving is in `python-test.yml`: about 1,580 of 2,018 push job-minutes over
  2026-12-11..15 across KayGHD callers; `python-lint.yml` is about 20 (research brief §1 premise 1,
  tallied from `host-load/d4.jsonl`; not re-measured here).
- Scope covers all three workflows by ruling R7 (uniformity; one shared script makes the third
  cheap).

Corpus step: the profile's `research_corpora` is `[]`
(`memory/.reference/orchestration-profile.md`), so no corpus search was run.

## 3. Current state

All verified this session by Read/Bash against the worktree at `5bf399f` unless marked.

### 3.1 python-test.yml

- Inputs `python-test.yml:11-107`; no skip or event input. Secrets `:108-112`. One job `test`
  (`:115`), no matrix.
- Step order (`:127-468`): `Check GPU lock inputs` (`:127`, gated `inputs.gpu-lock ||
  inputs.gpu-lock-vram-mb != ''`), `actions/checkout@v7` (`:157`), `Locate this workflow's commit`
  (`:162`) and `Check out the shared scripts` (`:174`), both gated `inputs.native-package != '' ||
  inputs.native-module != ''` (`:163`, `:175`), `Install uv` (`:184`), `Persistent uv cache
  (self-hosted)` (`:198`), `Set up Python …` (`:202`), `Set up Rust` (`:205`), `Native build env`
  (`:211`), `App token for private git dependencies` (`:215`, `id: app-token`), `uv sync (locked)`
  (`:227`), `Check the native package is installed` (`:257`), `Host-matched installs` (`:268`),
  `Import the native module` (`:288`), `pyright ratchet` (`:296`), `pytest` (`:325`), `Coverage
  summary` (`:441`, `if: ${{ always() && inputs.coverage }}`), `Upload coverage and pyright
  reports` (`:459`, `if: ${{ always() }}`, `actions/upload-artifact@v7`, name `reports`, files
  `coverage.json`, `pyright.json`, `retention-days: 14`, `if-no-files-found: ignore`; no `id`).
- Summary convention: `>> "$GITHUB_STEP_SUMMARY"` (`:316`, `:323`, `:457`).
- `jq` is already used (`:304`, `:312`, `:452`).

### 3.2 python-lint.yml

- Inputs `python-lint.yml:7-45`. Job `lint` (`:48`) with a matrix over `python-versions`
  (`:50-53`, `fail-fast: false`).
- Steps (`:55-108`): `actions/checkout@v7`, `Install uv`, `Persistent uv cache (self-hosted)`
  (gated `contains(inputs.runs-on, 'self-hosted')`, `:69`), `Set up Python …`, `Create CI venv`,
  `Install lint tools`, `ruff (lint)` (`:90`), `black --check` (`:94`), `Install repo for pyright`
  (`:103`), `pyright` (`:107`). It never checks out the shared scripts and never uses
  `job.workflow_*`.

### 3.3 rust-pyo3.yml

- Inputs `rust-pyo3.yml:11-91`; workflow `env` (`:93-95`) and `defaults.run.shell: bash`
  (`:97-99`). Jobs `rust` (`:102`) and `python` (`:188`, `if: ${{ inputs.python-project != '' }}`).
- Both jobs: `actions/checkout@v7` first, then `Locate this workflow's commit` and `Check out the
  shared scripts` unconditionally (`:106-129`, `:193-216`).
- `rust-cache (GitHub-hosted)` saves only on the default branch (`save-if`, `:170`, `:254`) — the
  default-branch test this spec reuses: `github.ref == format('refs/heads/{0}',
  github.event.repository.default_branch)`.

### 3.4 Shared scripts, checks and lint

- `.github/scripts/` holds `cargo-each.sh`, `import-check.sh`, `maturin-env.sh`, `setup-rust.sh`,
  each run as `bash .kayghd-ci/.github/scripts/<name>.sh` (e.g. `python-test.yml:207`, `:213`).
- `.github/actionlint.yaml:4-10` ignores `property "workflow_(sha|repository)" is not defined` for
  `rust-pyo3.yml` and `python-test.yml` only.
- `tests/run.sh:7-13` runs every `tests/test_*.sh` and `tests/check-*.sh`; `tests/lib.sh` gives
  `setup_sandbox` (fresh dir, `GITHUB_ENV`/`GITHUB_PATH`/`GITHUB_OUTPUT`/`RUNNER_TEMP`,
  fakebin-first `PATH`, `:16-32`), `assert_eq`/`assert_contains`/`assert_call_line`, `run_capture`.
- `tests/fakebin/curl:1-23` logs argv to `$CALLS_LOG` and writes `$FAKE_DOWNLOAD` (or a rustup
  stub) to its `-o` path; it has no notion of URL routes or HTTP status.
- `tests/check-python-test-additive.sh:1-13,18`: pins `python-test.yml` to `BASELINE=d6f7814`:
  inputs identical, step count/order/names identical, only `Native build env`'s `run` may differ.
  Its header (`:12-13`) says the next change to python-test.yml rebaselines or retires it.
- `tests/check-shared-steps.sh`: the two shared-script steps equal key-for-key except `if` across
  python-test `test` and every rust-pyo3 job (`:19-80`); `Native build env` parity and order
  (`:82-115`); rust-pyo3 cache steps equal across jobs and `if` exactly `${{ runner.environment
  != 'self-hosted' }}` in job `rust` (`:117-149`, constant `HOSTED_ONLY` at `:119`, asserted at
  `:128-132`).
- Local gates at `5bf399f`: `uvx --from actionlint-py==1.7.12.25 actionlint` → exit 0;
  `bash tests/run.sh` → `all 7 file(s) passed` (both run this session).

### 3.5 Callers and the downstream `reports` contract

- PenStock `.github/workflows/test.yml` (read via `gh api` this session): `push`/`pull_request`
  on `master` (`:5-9`), `permissions: contents: read` (`:15-16`), job `test` calls
  `python-test.yml@v2` with static inputs (`:19-45`); `coverage-gates` (`:47-95`) has `needs:
  test`, `if: ${{ !cancelled() && needs.test.result != 'skipped' }}`, downloads artifact `reports`
  with `actions/download-artifact@v4` and runs the floor ratchet on every event.
- parsim `test.yml` calls `python-test.yml@v2` twice (`test` `:25-26`, `examples` `:53-54`). The
  `examples` call has `coverage: true` but renames the JSON report (`--cov-report=json:
  coverage-examples.json`) so that it uploads no `reports` and does not collide with `test`'s
  (comment in that file). So "coverage on" does not imply "this call uploaded `reports`".
- PenStock's repo default workflow permissions are `read` (`gh api
  repos/KayGHD/PenStock/actions/permissions/workflow`); PenStock allows squash, merge and rebase
  merges. No KayGHD repo calls `rust-pyo3.yml` on a default branch today (grep of the workflow
  dirs of tcs-patterns, flash-maxsim, parsim; `gh search code` hits only `KayGHD/.github` docs).

### 3.6 API and action facts relied on (external)

- `GET /repos/{o}/{r}/actions/artifacts?name=&per_page=` returns `total_count` and `artifacts[]`
  with `id`, `name`, `expired`, `created_at`, `workflow_run{id, repository_id,
  head_repository_id, head_branch, head_sha}`; order not documented (docs.github.com REST
  "Artifacts", fetched this session). Real PenStock response (`?name=reports`, this session) came
  back newest-first, `head_repository_id == repository_id` for same-repo branches.
- `GET /repos/{o}/{r}/actions/runs/{id}` gives `event`, `path`, `html_url`, `run_attempt`,
  `head_repository.full_name`, `repository.full_name` (real PenStock run 49747915600, this
  session: `event: pull_request`, `path: .github/workflows/test.yml`).
- `actions/upload-artifact` (default branch `action.yml`, fetched): inputs `name`, `path`,
  `if-no-files-found`, `retention-days`, `overwrite`, `archive`; output `artifact-id` ("Empty if
  the artifact upload failed"). The repo pins `@v7` (`python-test.yml:461`).
- `actions/download-artifact` (default branch `action.yml`, latest release `v8.0.2`): inputs
  `name`, `artifact-ids` ("Either inputs `artifact-ids` or `name` can be used, but not both"),
  `path`, `github-token` ("required when downloading … from a different workflow run"),
  `repository`, `run-id`.
- `job` context (docs.github.com "Contexts"): `job.workflow_sha`, `job.workflow_repository` refer
  to the reusable workflow's file; `github.workflow_ref` is "the ref path to the workflow", of the
  form `owner/repo/.github/workflows/<file>@<ref>` (the caller's file: `job.workflow_ref` is
  documented as the one that differs for reusable workflows). The docs do not say whether the
  `inputs` context carries defaults, nor what `matrix` is in a non-matrix job.
- actionlint 1.7.12 (spike, this session): `${{ toJSON(matrix) }}` in a non-matrix job and
  `${{ always() && steps.s.outputs.skip != 'true' }}` lint clean; `job.workflow_file_path` is
  flagged as undefined (so the design does not use it).
- Self-hosted runners on remote-gpu run as user `gha` with `PATH=/usr/local/bin:/usr/bin:/bin`
  (`/opt/gha-runners/*/.path`); `curl`, `jq` and `gh` are all in `/usr/bin` there (`ls`, this
  session). GitHub-hosted Ubuntu images carry all three (not re-checked).

## 4. Desired state

### 4.1 Input (all three workflows, identical spec)

```yaml
      skip-if-tested:
        description: >
          On a push to the default branch, skip this job when a green pull_request run of the
          same caller workflow already tested the same tree, shared-workflow revision, job,
          inputs and matrix leg; the summary links that run. Needs `actions: read` in the
          caller's permissions; without it the job runs in full. Recording on pull_request runs
          happens either way.
        required: false
        type: boolean
        default: true
```

Name: `skip-if-tested` (the issue's suggestion). Placed last in each `inputs:` block.

### 4.2 The key (R4)

The **preimage** is the compact, key-sorted JSON (`jq -S -c`):

```json
{"v":1,"suite":"full","tree":"<git rev-parse HEAD^{tree}>",
 "workflow_repository":"<job.workflow_repository>","workflow_sha":"<job.workflow_sha>",
 "job":"<TESTED_JOB literal>","inputs":<toJSON(inputs), keys sorted>,"matrix":<toJSON(matrix)>}
```

The **key** is `sha256` of the preimage bytes (no trailing newline); the **record name** is
`kayghd-tested-<64 hex>`.

- `tree` is read from the workspace checkout (`git rev-parse HEAD^{tree}` after
  `actions/checkout`). On `pull_request` that is the test merge commit's tree (research premise 2,
  docs); on `push` it is the pushed commit's tree. No API call needed.
- `job` is a literal per job, set in the step's `env` as `TESTED_JOB`: `python-test.yml:test`,
  `python-lint.yml:lint`, `rust-pyo3.yml:rust`, `rust-pyo3.yml:python`. A literal, not
  `$GITHUB_JOB`, because rust-pyo3's two jobs share every input and a key collision between them
  would let one job's record skip the other; whether `GITHUB_JOB` in a called workflow is the
  callee job id is unverified (research brief §3 marks it reasoning).
- `inputs` distinguishes parsim's two calls and any caller-side input difference; `matrix`
  distinguishes python-lint's legs. Whatever `toJSON(matrix)` is in a non-matrix job, it is the
  same on the PR and push runs (same workflow revision is in the key).
- `suite: "full"` is the #21 contract (R8, §4.9).
- `v: 1` lets a future format change miss old records instead of misreading them.

Spike (this session, jq 1.8.2): the same inputs with keys in two orders give the same hash
`8cf4378a…c799d`; `-S` sorts nested keys.

### 4.3 The script: `.github/scripts/skip-if-tested.sh <find|decide|record>`

One file, three subcommands, house pattern of `.github/scripts/*.sh` (run as `bash
.kayghd-ci/.github/scripts/skip-if-tested.sh <sub>`). It never fails the job by itself on a lookup
path: `find` and `decide` exit 0 on every handled outcome, and their steps carry
`continue-on-error: true` so an unhandled error is also a full run (§4.6). The token is passed as
`GH_TOKEN` and only ever goes into a curl `Authorization` header; the script never runs with
`set -x` and never prints the environment.

API client: **curl + jq**, not `gh`. `curl` is already a documented self-hosted requirement
(README "Self-hosted runners", `README.md:70`) and `jq` is already used by python-test
(`:304`); `gh` is present on remote-gpu (§3.6) but nowhere documented as a runner requirement,
and the existing test fakebin already fakes `curl`. Missing `curl`, `jq`, `git` or `sha256sum` is a
full run with the tool named (§4.6). README's self-hosted requirements gain `jq` (and keep
`sha256sum`, which this script also uses).

Environment contract (set by the step, §4.5): `SKIP_IF_TESTED`, `TESTED_JOB`, `TESTED_INPUTS`
(`${{ toJSON(inputs) }}`), `TESTED_MATRIX` (`${{ toJSON(matrix) }}`), `WF_REPO`, `WF_SHA`,
`GH_TOKEN` (`${{ github.token }}`), `DEFAULT_BRANCH` (`${{ github.event.repository.default_branch
}}`), plus the runner's own `GITHUB_EVENT_NAME`, `GITHUB_REF`, `GITHUB_SHA`, `GITHUB_REPOSITORY`,
`GITHUB_API_URL`, `GITHUB_WORKFLOW_REF`, `GITHUB_RUN_ID`, `GITHUB_RUN_ATTEMPT`, `RUNNER_TEMP`,
`GITHUB_OUTPUT`, `GITHUB_STEP_SUMMARY`. All scratch files live under `$RUNNER_TEMP/kayghd-tested/`.

**`find`** (every event):
1. Compute the preimage and record name (§4.2); write the preimage to
   `$RUNNER_TEMP/kayghd-tested/preimage.json`; output `record-name`. If it cannot (tool missing,
   `git` fails, `TESTED_INPUTS` not JSON), output `record-name=` empty, `match=false`,
   `reason=<R-tool|R-key>`.
2. Unless `GITHUB_EVENT_NAME == push` and `GITHUB_REF == refs/heads/$DEFAULT_BRANCH` (R9): output
   `match=false`, `scope=off-default` and stop (log one line, no summary).
3. If `SKIP_IF_TESTED != true`: `match=false`, `reason=R-off`, stop.
4. `GET $GITHUB_API_URL/repos/$GITHUB_REPOSITORY/actions/artifacts?name=<record-name>&per_page=100`.
   HTTP 403/404 → `R-perm`; any other non-2xx, a curl failure or unparsable JSON → `R-api`.
5. Candidates: `expired == false`, `workflow_run != null`, `workflow_run.head_repository_id ==
   workflow_run.repository_id` (no fork-PR records: a fork PR could otherwise upload an artifact
   under a predictable name), sorted by `created_at` descending; at most the first 5 are checked.
   None → `R-none`.
6. For each candidate, `GET …/actions/runs/<workflow_run.id>`; accept the first whose `event ==
   pull_request`, `repository.full_name == $GITHUB_REPOSITORY` and `path` equals the caller
   workflow path parsed from `GITHUB_WORKFLOW_REF` (strip `$GITHUB_REPOSITORY/` and `@<ref>`).
   None accepted → `R-reject` (with the count).
7. `GET …/actions/runs/<run id>/artifacts?name=reports`: its non-expired artifact's id, if any,
   is the run's `reports` id (artifact names are unique within a run).
8. Output `match=true`, `run-id`, `run-url` (`html_url`), `run-number`, `record-id`,
   `reports-id` (may be empty), `artifact-ids` (`<record-id>` or `<record-id>,<reports-id>`).

**`decide`** (every event; reads `find`'s outputs and the download step's outcome via env
`FIND_OUTCOME`, `MATCH`, `REASON`, `DOWNLOAD_OUTCOME`, `RUN_URL`, `RUN_NUMBER`, `REPORTS_ID`,
`RECORD_NAME`):
1. Off the default-branch push path (`scope=off-default`, or `FIND_OUTCOME != success` off that
   path): `skip=false`, no summary.
2. `FIND_OUTCOME != success` → `skip=false`, reason `R-api` ("the lookup step failed").
3. `MATCH != true` → `skip=false`, summary with `REASON`.
4. `DOWNLOAD_OUTCOME != success` → `R-dl`.
5. Locate the record file `kayghd-tested.json` under `$RUNNER_TEMP/kayghd-tested/in/` (either at
   the root or in `<record-name>/`: the layout of a one-id download is not documented —
   `[unspiked — §7 row 2]`). Its `preimage` must equal the local preimage (byte equality of the
   `jq -S -c` form) → else `R-mismatch`.
6. Record field `reports_artifact_id`: empty → no re-publish. Non-empty → must equal `REPORTS_ID`
   and `$RUNNER_TEMP/kayghd-tested/in/reports/` must hold at least one file → else `R-reports`.
7. Output `skip=true` and `reports-dir` (the `reports/` dir, or empty); write the skip summary.

**`record`** (`pull_request` only, after every other step succeeded; env adds `REPORTS_ID` from
the `reports` upload step's `artifact-id`, empty in the two workflows without one): write
`$RUNNER_TEMP/kayghd-tested/out/kayghd-tested.json`:

```json
{"preimage": <the preimage object>, "commit": "<GITHUB_SHA: the test merge commit>",
 "run_id": <GITHUB_RUN_ID>, "run_attempt": <GITHUB_RUN_ATTEMPT>,
 "reports_artifact_id": "<id or empty>"}
```

### 4.4 Record format and lookup (R5)

- One artifact per successful `pull_request` job, named `kayghd-tested-<key>`, holding
  `kayghd-tested.json` (§4.3 `record`), uploaded zipped by `actions/upload-artifact@v7` with
  `retention-days: 14` (the `reports` retention, `python-test.yml:467`: a record never outlives
  the reports it points to), `overwrite: true` (a re-run attempt, or two identical calls in one
  run, replaces it), `if-no-files-found: error`.
- Lookup is the documented repo-wide `?name=` filter (§4.3 `find` 4), then a run check (`find`
  6). The job summary of the PR run is not read: no read API was found (research premise 4).
- Records exist only from `pull_request` jobs whose every non-`continue-on-error` step succeeded
  (the record steps' `if: success() && github.event_name == 'pull_request'`). The run's overall
  conclusion is not checked: another caller job (e.g. PenStock's `coverage-gates`) failing does
  not make this job's tested state untested, and that job reruns on push anyway.
- Expired or deleted records, and PRs merged more than 14 days after their last green run, give a
  full run (`R-none`).

### 4.5 Skip mechanics and guarded steps (R6)

Five new steps, identical in every job except `env.TESTED_JOB` (checked, §5.2):

```yaml
      - name: Find a PR run that tested this state
        id: tested-find
        continue-on-error: true
        env:
          SKIP_IF_TESTED: ${{ inputs.skip-if-tested }}
          TESTED_JOB: python-test.yml:test          # per job, §4.2
          TESTED_INPUTS: ${{ toJSON(inputs) }}
          TESTED_MATRIX: ${{ toJSON(matrix) }}
          WF_REPO: ${{ job.workflow_repository }}
          WF_SHA: ${{ job.workflow_sha }}
          DEFAULT_BRANCH: ${{ github.event.repository.default_branch }}
          GH_TOKEN: ${{ github.token }}
        run: bash .kayghd-ci/.github/scripts/skip-if-tested.sh find

      - name: Download the PR run's record and reports
        id: tested-download
        if: ${{ steps.tested-find.outputs.match == 'true' }}
        continue-on-error: true
        uses: actions/download-artifact@v8
        with:
          artifact-ids: ${{ steps.tested-find.outputs.artifact-ids }}
          run-id: ${{ steps.tested-find.outputs.run-id }}
          github-token: ${{ github.token }}
          path: ${{ runner.temp }}/kayghd-tested/in

      - name: Skip if tested
        id: tested
        continue-on-error: true
        env: {FIND_OUTCOME: …, MATCH: …, REASON: …, SCOPE: …, DOWNLOAD_OUTCOME: ${{ steps.tested-download.outcome }}, RUN_URL: …, RUN_NUMBER: …, REPORTS_ID: …, RECORD_NAME: …}
        run: bash .kayghd-ci/.github/scripts/skip-if-tested.sh decide
      # … the job's own steps, each guarded …
      - name: Record the tested state
        if: ${{ success() && github.event_name == 'pull_request' }}
        continue-on-error: true
        env: {same as Find, plus REPORTS_ID: ${{ steps.reports.outputs.artifact-id }} in python-test, '' elsewhere}
        run: bash .kayghd-ci/.github/scripts/skip-if-tested.sh record
      - name: Upload the tested record
        if: ${{ success() && github.event_name == 'pull_request' && steps.tested-find.outputs.record-name != '' }}
        continue-on-error: true
        uses: actions/upload-artifact@v7
        with:
          name: ${{ steps.tested-find.outputs.record-name }}
          path: ${{ runner.temp }}/kayghd-tested/out/kayghd-tested.json
          retention-days: 14
          overwrite: true
          if-no-files-found: error
```

(The `env: {…}` lines above are shorthand for the listed keys mapped from `steps.tested-find.outputs.*`; the plan writes them out.) A failed record or upload never fails a PR job: the cost is a later full run.

`REPORTS_ID` for the record step must be identical across jobs for the parity check: python-test
uses `${{ steps.reports.outputs.artifact-id }}` and the others have no step `reports`, where the
expression evaluates empty. So the record step is literally identical everywhere (verify the
empty evaluation with actionlint; if it flags an undefined step id, fall back to excluding
`env.REPORTS_ID` from parity the same way as `TESTED_JOB`).

**Guard.** Every step after `Skip if tested` and before `Record the tested state`, except python-test's
re-publish step, gets its `if` rewritten mechanically from its baseline `if` X:

- no `if` → `if: ${{ steps.tested.outputs.skip != 'true' }}`
- `if: ${{ X }}` or bare `X` → `if: ${{ steps.tested.outputs.skip != 'true' && (X) }}`

A status function inside the conjunction keeps its meaning (`always()` anywhere in the expression
disables the implied `success()`; actionlint spike clean, §3.6). Because `decide` outputs
`skip=true` only on the default-branch push path, every other event evaluates each guard to its
baseline `if`.

**Per workflow:**

- **python-test.yml `test`**: order becomes `Check GPU lock inputs` (unchanged, unguarded: input
  validation stays fail-fast), `actions/checkout@v7` (unchanged), `Locate this workflow's commit`
  and `Check out the shared scripts` with their `if` **removed** (they now run on every call, as
  in rust-pyo3 `:111-129`; the find step needs the script and `job.workflow_sha`), `Find …`,
  `Download …`, `Skip if tested`, then the 14 baseline steps from `Install uv` to `Upload coverage
  and pyright reports`, all guarded; the upload step also gains `id: reports`. Then **`Re-publish
  the PR run's reports`** (`if: ${{ steps.tested.outputs.skip == 'true' &&
  steps.tested.outputs.reports-dir != '' }}`, `actions/upload-artifact@v7`, `name: reports`,
  `path: ${{ steps.tested.outputs.reports-dir }}`, `retention-days: 14`, `if-no-files-found:
  error`), then `Record the tested state`, `Upload the tested record`. The re-published artifact
  has `coverage.json`/`pyright.json` at its root, the layout the baseline upload gives (two files
  from the workspace root), so PenStock's and parsim's `coverage-gates` read it unchanged (R3).
- **python-lint.yml `lint`**: after `actions/checkout@v7`, add `Locate this workflow's commit` and
  `Check out the shared scripts` (copies of python-test's, no `if`), the three decision steps,
  then the 9 baseline steps guarded, then the two record steps. `.github/actionlint.yaml` gains a
  `'**/python-lint.yml'` entry with the same ignore line.
- **rust-pyo3.yml `rust` and `python`**: after `Check out the shared scripts`, the three decision
  steps; every later baseline step guarded (the `rust-cache` steps' `if` becomes the guarded form
  of `${{ runner.environment != 'self-hosted' }}`); then the two record steps.

Accepted trade-offs: a skipped push run saves no cache on GitHub-hosted runners (setup-uv cache,
rust-cache `save-if` on the default branch), so later PRs restore an older cache; a skipped job
still pays the workspace checkout and the shared-scripts checkout (seconds), because the tree is
read from the checkout. python-test and python-lint callers without native inputs now run
`Locate this workflow's commit`, which fails loud when the runner gives no `job.workflow_sha`;
the docs mark `job.workflow_*` unavailable only on GitHub Enterprise Server (§3.6), and
rust-pyo3 has required it unconditionally since it shipped (`rust-pyo3.yml:111-120`), so no
github.com caller is affected.

### 4.6 Fail-open paths (R2) and summary text

Every path below is a full run with the job outcome decided by the job's own steps. Summaries are
written only on a push to the default branch (`decide`); other events only log.

**Skip** (one block, `>> "$GITHUB_STEP_SUMMARY"`):

```
### Skipped: this state passed on a pull request

Tree `<tree12>` (commit `<sha12>`) was tested by [<caller workflow name> #<run_number>](<run_url>)
on `pull_request`, at test merge commit `<record.commit 12>`, with the same shared-workflow
revision (`<wf_sha12>`), job `<TESTED_JOB>`, inputs and matrix leg. No later step ran.
<"Its `reports` artifact was re-published." | "That run published no `reports` for this job.">
Set `skip-if-tested: false` to always run in full.
```

**Ran in full** — `### Ran in full: <reason>` with one reason line:

| Code | When | Reason text |
|---|---|---|
| R-off | input false | `` `skip-if-tested` is false. `` |
| R-tool | `curl`/`jq`/`git`/`sha256sum` missing | `` `<tool>` is not on the runner's PATH. `` |
| R-key | preimage not computable | `the tested-state key could not be computed (<detail>).` |
| R-perm | 403/404 on the artifacts list | `` the job token cannot read Actions (HTTP <code>): add `actions: read` to the calling workflow's `permissions`. `` |
| R-api | other HTTP error, curl error, bad JSON, or the find step failed | `the record lookup failed (<HTTP code \| curl exit n \| step failed>).` |
| R-none | no candidate | `no pull_request run recorded this tree with this workflow revision, job and inputs (a direct push, a base that moved before the merge, a shared-workflow move, or an expired record).` |
| R-reject | candidates, none valid | `` <n> record(s) found, none from a same-repository pull_request run of `<caller path>`. `` |
| R-dl | download step not success | `the PR run's record or reports could not be downloaded.` |
| R-mismatch | preimage differs | `the PR run's record does not match this job's key.` |
| R-reports | record names reports that are gone | `` the PR run's `reports` artifact is missing. `` |

### 4.7 Permissions

- Callers that want skips add `actions: read` to the calling workflow's (or job's) `permissions`
  (a called workflow can keep or reduce, never raise, the caller's token permissions — research
  premise 5, docs). Without it: R-perm, full run, job unchanged (additive, R2).
- Recording needs no extra permission: `upload-artifact` uses the runtime token, as the existing
  `reports` upload does with `contents: read` callers.
- Cross-run download (`download-artifact` with `github-token`, `run-id`) needs `actions: read`;
  only reached after `find` succeeded, which already needed it.

### 4.8 Re-publish of `reports` (R3)

Covered in §4.5 python-test: the skipped job re-uploads exactly the files of the PR run's own
`reports` artifact (identified by the id the record carries, so parsim's `examples` call, which
uploads none, re-publishes none and cannot pick up `test`'s), under the same name, with the same
retention. Same tree → same `coverage.json`, so the push-run floor ratchet is unchanged.

### 4.9 Contract with #21 (R8, provisional, tracker to confirm)

- #20 owns: the preimage field `suite`, constant `"full"` here; a skip only ever matches a record
  with `suite: "full"` (it is in the key).
- #21 owns: setting `suite` to a different value (e.g. `"selected"`) on any run whose pytest
  selection was narrowed by testmon, so its records never match; and its `.testmondata` baseline
  policy given that skipped push runs save nothing.
- Whichever PR merges second reconciles `python-test.yml` and the additive check (§5.2).

### 4.10 README

Add a section "Skipping the post-merge run" (all three workflows): the input row, the
`actions: read` requirement, what is compared, the summary, the fail-open behaviour, the 14-day
window, and that `jq` joins `curl` and `sha256sum` in the self-hosted PATH requirements
(`README.md:70`).

### 4.11 Rollout (post-merge, not part of the code change)

`v2` moves only after one caller has shown correct skips (user). After the merge:
1. A PenStock PR adds `actions: read` and pins `test.yml`/`lint.yml` to the merge commit SHA.
2. Observe on PenStock `master` at least two pushes that skip with a summary naming the right PR
   run (URL opens the PR's last green run; tree equals `git rev-parse <push sha>^{tree}`), and
   `coverage-gates` green on those pushes; and one push that runs full with a correct reason
   (e.g. a merge whose base moved).
3. Move `v2` to the merge commit; PenStock repins to `@v2` (keeping `actions: read`).

## 5. Validation

### 5.1 Unit tests: `tests/test_skip_if_tested.sh`

Style of `tests/test_*.sh` (`source lib.sh`, `setup_sandbox`, `run_capture`, asserts, `finish`).
Each case makes a real git repo in `$SANDBOX/ws` (one commit) so `HEAD^{tree}` is real, sets the
§4.3 env, and `GITHUB_STEP_SUMMARY=$SANDBOX/summary`.

`tests/fakebin/curl` is extended, backward compatibly: when `FAKE_API_DIR` is set, it matches the
request URL's path+query against `$FAKE_API_DIR/routes` (lines `<status> <path?query> <file>`),
writes `<file>` to its `-o` path and prints `<status>` for `-w '%{http_code}'`; with
`FAKE_CURL_EXIT` set it exits with that code. Unset, it behaves exactly as today (the setup-rust
tests keep passing). Fixtures under `tests/fixtures/skip-if-tested/` are real responses captured
with `gh api` from PenStock (`actions/artifacts?name=reports`, `actions/runs/49747915600`),
trimmed to the fields the script reads, with `name` rewritten to the case's record name and ids
kept (real-data rule: shape and values come from the real API; only the name the case keys on is
substituted).

| Case | Setup | Assertion |
|---|---|---|
| K1 | event `pull_request` | exit 0; `$GITHUB_OUTPUT` has `match=false` and `record-name=kayghd-tested-` + 64 hex; `$CALLS_LOG` has no `curl`; summary empty |
| K2 | push to `refs/heads/feature`, default `master` | `match=false`; no `curl` call |
| K3 | inputs JSON with keys reordered | same `record-name` as K1's inputs |
| K4 | change one of: tree (second commit), `WF_SHA`, `TESTED_JOB`, an input value, `TESTED_MATRIX` | five names, all different from K1's |
| F1 | push to default, `SKIP_IF_TESTED=false` | no `curl`; `decide` → `skip=false`; summary contains `` `skip-if-tested` is false `` |
| F2 | list returns 403 | `find` exit 0, `match=false`; summary after `decide` contains `add \`actions: read\`` |
| F3 | `FAKE_CURL_EXIT=6` | `reason` R-api; summary contains `curl exit 6` |
| F4 | list `{"total_count":0,"artifacts":[]}` | summary contains `no pull_request run recorded` |
| F5 | one candidate with `head_repository_id != repository_id` | no runs/ call in `$CALLS_LOG`; R-none |
| F6 | two candidates, older-first in the fixture; newer's run has `event: push`, older's is valid | runs/ called for newer then older; `run-id` = older's |
| F7 | candidate run `path` `.github/workflows/other.yml` | R-reject, summary contains `1 record(s) found` |
| F8 | match, run has a `reports` artifact | `artifact-ids=<rec>,<rep>`, `reports-id=<rep>` |
| F9 | match, run has no `reports` | `artifact-ids=<rec>`, `reports-id=` |
| D1 | `DOWNLOAD_OUTCOME=failure` | `skip=false`; summary R-dl |
| D2 | record preimage with a different tree | `skip=false`; R-mismatch |
| D3 | record `reports_artifact_id` = id, no `in/reports/` | `skip=false`; R-reports |
| D4 | valid record and `in/reports/coverage.json` | `skip=true`, `reports-dir` ends `/in/reports`; summary contains run URL, tree prefix, commit prefix, `re-published` |
| D5 | valid record, `reports_artifact_id` empty | `skip=true`, `reports-dir=`; summary contains `published no \`reports\`` |
| D6 | record at `in/<record-name>/kayghd-tested.json` vs `in/kayghd-tested.json` | both found (D4 passes in both layouts) |
| D7 | `FIND_OUTCOME=failure` on the default-branch push | `skip=false`; R-api `step failed` |
| R1 | `record`, event `pull_request`, `REPORTS_ID=123` | file parses with `jq`; `.preimage` equals `find`'s preimage; `.commit == $GITHUB_SHA`; `.reports_artifact_id == "123"` |
| T1 | `PATH` without `jq` (a dir of symlinks to every other needed tool) | `find` exit 0, `record-name=`, R-tool naming `jq` |
| S1 | any case | `$CALLS_LOG` and `$OUT` never contain the `GH_TOKEN` value |

### 5.2 Static checks

- **Retire** `tests/check-python-test-additive.sh`: a rebaseline to `5bf399f` with its rules
  unchanged would fail by construction (steps are added; every `if` changes). **Replace** it with
  `tests/check-skip-additive.sh`, `BASELINE=5bf399f`, over all three workflows: (1) inputs =
  baseline inputs plus exactly `skip-if-tested` with the §4.1 spec, nothing else added, removed or
  changed; (2) per job, the step list equals the baseline list with the new steps inserted at the
  §4.5 positions; every baseline step equals its baseline copy except: `if` equals the guarded
  form (§4.5, string-exact) for steps after `Skip if tested`; the two shared-script steps in
  python-test have no `if`; python-test's upload step gains only `id: reports`; (3) job keys and
  workflow-level keys unchanged. Same header rule as the retired check: the next change to any of
  the three rebaselines it or retires it.
- **Extend** `tests/check-shared-steps.sh`: the two shared-script steps also in python-lint
  `lint`; the five new steps equal key-for-key across python-test `test`, python-lint `lint`,
  rust-pyo3 `rust` and `python`, except `env.TESTED_JOB`, which must equal
  `<workflow file>:<job id>`; the `HOSTED_ONLY` assertion (`:128-132`) compares against the
  guarded form.
- `uvx --from actionlint-py==1.7.12.25 actionlint` → exit 0.
- `bash tests/run.sh` → `all N file(s) passed`, N = 8 (7 today − 1 retired + 2 new).

### 5.3 Script against the real API (terminal, before any caller run)

Per `verify-surfaces.md` "shared scripts": in a `mktemp -d` git repo with runner-shaped env
(`GITHUB_EVENT_NAME=push`, `GITHUB_REF=refs/heads/master`, `DEFAULT_BRANCH=master`,
`GITHUB_REPOSITORY=KayGHD/PenStock`, `GITHUB_API_URL=https://api.github.com`, `RUNNER_TEMP`,
`GITHUB_OUTPUT`, `GITHUB_STEP_SUMMARY` as files there) and `GH_TOKEN` exported from the operator's
`gh auth token` inside the command (never echoed), run `find`, then `decide` with
`FIND_OUTCOME=success` and the outputs fed back. Expected: exit 0 both; one real `200` on the
artifacts list; `match=false`; summary `Ran in full: no pull_request run recorded…` (the sandbox
tree has no record). This proves the URL, auth header and response parsing against the real API;
the positive path needs a real PR run's record and is proven in §5.4 Stage A.

### 5.4 Caller verification

Push-to-default cannot be produced on a scratch branch of a real caller: the skip path is gated on
`github.ref == refs/heads/<default_branch>`, and pointing PenStock's `master` at a feature branch
is not acceptable. So verification has two stages.

**Stage A — private probe repo, real default-branch pushes.** Create `KayGHD/skip-if-tested-probe`
(private, per the org rule). Content: the tree of `KayGHD/kayghd-toolkit` at its `main` HEAD (a
real python-test caller with a `coverage-gates` job that downloads `reports`, no private deps), its
`test.yml` and `lint.yml` with `runs-on` set to `["ubuntu-latest"]` (the self-hosted runners are
repo-scoped, so the probe has none), pins changed to `@feat/20-skip-post-merge-if-tested`,
`permissions: {contents: read, actions: read}`, `lint.yml` with `python-versions:
'["3.12","3.13"]'`, a second `python-test.yml` call shaped like parsim's `examples` (coverage on,
report renamed, `pyright-ratchet: false`), and a `rust.yml` calling `rust-pyo3.yml` over the real
PyO3 crate copied from `KayGHD/tcs-patterns` `rust/` (`check-manifests: rust/Cargo.toml`) with a
root `rust-toolchain.toml` (the caller contract) — no KayGHD repo calls `rust-pyo3.yml` today
(§3.5), so a copied real crate is the closest real surface. GitHub-hosted minutes are spent (small).

| Step | Action | Expected |
|---|---|---|
| A1 | initial push to `main` | every job runs full; summary `Ran in full: no pull_request run recorded…` |
| A2 | PR from a same-repo branch, one-line change; let it go green | every job green; run artifacts include one `kayghd-tested-*` per job (test, examples, lint ×2, rust) plus `reports`; no summary block from `decide` |
| A3 | squash-merge A2 with the base unmoved | every job concludes `success` with the skip summary citing A2's run URL; tree in the summary = `git rev-parse <merge sha>^{tree}`; `test`'s push run has artifact `reports` with A2's files; `examples` has none; `coverage-gates` green; no `uv sync`/`pytest`/`cargo` lines in the logs |
| A4 | two PRs from the same base; merge one, then the other without updating it | the second push runs full with `R-none` |
| A5 | drop `actions: read` from `test.yml` (direct push), then repeat A2/A3 | the A3-equivalent push runs full, job green, summary R-perm with the HTTP code |
| A6 | `skip-if-tested: false` on the `test` call, repeat A2/A3 | `test` runs full with R-off; lint and rust still skip |
| A7 | merge-commit (not squash) merge of a green PR, base unmoved | skips like A3 |

Read logs with `gh run view <id> --repo KayGHD/skip-if-tested-probe --log` (verify-surfaces
gotcha: the jobs `…/logs` endpoint can be empty). After the run, archive or delete the probe with
the user's go-ahead.

**Stage B — PenStock, the first real caller, PR path.** Per `verify-surfaces.md`: a scratch branch
built with git plumbing from `origin/master`, `test.yml` and `lint.yml` pinned to
`@feat/20-skip-post-merge-if-tested`, `actions: read` added, opened as a draft PR naming no issue.
Load `penstock:gpu-run-serialization` first (the suite takes the host GPU lock). Expected: `test`
and `lint` green with the same pytest outcome as master's latest run; the run's artifacts include
`kayghd-tested-*` for `test` and for the lint leg, and `reports`; `coverage-gates` green; the find
step logs the off-default line and writes no summary. Close the PR and delete the branch after.

The push-to-default skip on PenStock itself is shown in the rollout (§4.11 step 2), before `v2`
moves.

## 6. Out of scope

- pytest-testmon (#21), beyond the §4.9 contract.
- Caller changes other than the verification scratch branch and the rollout pin (§4.11): adding
  `actions: read` to drawesome, parsim and the rest is their own follow-up.
- `merge_group`, `schedule`, `workflow_dispatch` skips (R9: full runs).
- Skipping on non-default branches, or matching on the PR head.
- Saving caches on skipped runs.

## 7. Open design questions

| # | Question | Resolution |
|---|---|---|
| 1 | Is `GITHUB_JOB` in a called workflow the callee job id? | Sidestepped: `TESTED_JOB` literal per job (§4.2). |
| 2 | Layout of a `download-artifact` with `artifact-ids` naming one or two artifacts | `[unspiked]`: `decide` accepts the record at the root or under `<record-name>/`; reports expected under `reports/` (two ids → per-name subdirs, the documented default without `merge-multiple`). Stage A3 confirms; a different layout is a script fix found before merge. |
| 3 | Does a `contents: read` token get 403 or 404 on the artifacts list? | `[unspiked]`: both map to R-perm. Stage A5 records which. |
| 4 | What `toJSON(matrix)` is in a non-matrix job | Irrelevant to correctness (same on PR and push). |
| 5 | `steps.reports.outputs.artifact-id` in jobs with no step `reports` | Expected empty; if actionlint rejects it, `env.REPORTS_ID` joins `TESTED_JOB` as the parity exception (§4.5). |
| 6 | Probe repo uses copied real code on GitHub-hosted runners | Chosen (§5.4): the only way to get a real default-branch push without touching a real caller's default branch. Flag for the orchestrator: if the user reads the copied toolkit/tcs-patterns trees as a stand-in under the real-data rule, ask before Stage A. |
| 7 | #21 ownership split (R8) | Provisional, §4.9; tracker confirms. |

## 8. Build sequence

| Phase | Work | Size |
|---|---|---|
| 1 | `tests/fakebin/curl` routes; fixtures from real `gh api` captures; `tests/test_skip_if_tested.sh` cases (red) | 0.75 d |
| 2 | `.github/scripts/skip-if-tested.sh` (`find`, `decide`, `record`) to green | 1 d |
| 3 | Workflow edits (§4.5) in python-test, python-lint, rust-pyo3; actionlint.yaml entry | 0.5 d |
| 4 | Retire `check-python-test-additive.sh`; add `check-skip-additive.sh`; extend `check-shared-steps.sh`; README | 0.75 d |
| 5 | Stage A probe and Stage B PenStock verification (§5.4) | 1 d |

## Review triage

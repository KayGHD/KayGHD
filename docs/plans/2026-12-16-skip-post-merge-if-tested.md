---
Spec: docs/specs/2026-12-16-skip-post-merge-if-tested.md
Status: Plan-ready
Effort: 3.2 days (spec §8 phases 1-4 = 3 d; phase 5 is handed to the orchestrator)
Dependencies: none in code; sibling branch `feat/21-testmon-selection` edits two of the same files (Task 0)
Last revised: 2026-12-16
Skeleton:
  - "Task 0: drift check against origin/main and the #21 sibling branch"
  - "Task 1: fake curl routes, header capture and exit codes; real gh api fixtures"
  - "Task 2: skip-if-tested.sh key, record name and find's scope gates"
  - "Task 3: find's API lookup (list, candidates, run check, reports id)"
  - "Task 4: record subcommand"
  - "Task 5: decide subcommand, summaries and the token check across all cases"
  - "Task 6: script against the real API (spec §5.3)"
  - "Task 7: retire check-python-test-additive.sh; add check-skip-additive.sh"
  - "Task 8: extend check-shared-steps.sh to python-lint and the five new steps"
  - "Task 9: python-test.yml wiring"
  - "Task 10: python-lint.yml wiring and actionlint.yaml entry"
  - "Task 11: rust-pyo3.yml wiring and README section"
  - "Task 12: PR, review and merge (orchestrator pipeline)"
---

# Skip the post-merge run when its tree passed on the PR — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** On a push to a caller's default branch, each job of `python-test.yml`, `python-lint.yml` and `rust-pyo3.yml` skips its remaining steps when a green same-repo `pull_request` run recorded the identical tested state, and runs in full with a named reason otherwise.

**Architecture:** One shared script `.github/scripts/skip-if-tested.sh` with subcommands `find`, `decide`, `record` holds all logic (curl + jq, never `gh`); each workflow job gains the five steps of spec §4.5 and guards every later baseline step on `steps.tested.outputs.skip`. Records are tiny artifacts named `kayghd-tested-<sha256 of the preimage>`.

**Tech Stack:** bash, jq, curl, sha256sum, git; GitHub Actions YAML; tests in `tests/*.sh` (`tests/lib.sh`), static checks via `uvx --from pyyaml==6.0.2 python`; actionlint 1.7.12.

**Spec:** `docs/specs/2026-12-16-skip-post-merge-if-tested.md` (read it with this plan; § numbers below are the spec's).

## Global Constraints

- Input `skip-if-tested`: exactly the §4.1 block (description, `required: false`, `type: boolean`, `default: true`), last in each `inputs:` block, identical in all three workflows.
- Preimage: `jq -S -c` of `{"v":1,"selection":"full","tree","workflow_repository","workflow_sha","job","inputs","matrix"}` (§4.2); key = `sha256` of the preimage bytes with no trailing newline; record name `kayghd-tested-<64 hex>`.
- `TESTED_JOB` literals: `python-test.yml:test`, `python-lint.yml:lint`, `rust-pyo3.yml:rust`, `rust-pyo3.yml:python`.
- Token: only in a curl `Authorization` header, passed on stdin (`-H @-`); never an argv word, never `set -x`, never printed (§4.3).
- `find` and `decide` exit 0 on every handled outcome; their steps carry `continue-on-error: true`.
- Scratch files only under `$RUNNER_TEMP/kayghd-tested/` (`preimage.json`, `in/`, `out/kayghd-tested.json`).
- Summary copy: the §4.6 skip block and reason table, verbatim; summaries only on a push to the default branch.
- Record artifact: `actions/upload-artifact@v7`, `retention-days: 14`, `overwrite: true`, `if-no-files-found: error`; download `actions/download-artifact@v8` with `artifact-ids`, `run-id`, `github-token`.
- Tests use real API shapes: fixtures are `gh api` captures from KayGHD/PenStock (`~/.claude/reference/real-data-only.md`).
- House style and comment rules by pointer: `~/.claude/reference/house-style.md`, `~/.claude/reference/docstring-hygiene.md` (applies to script and workflow comments: no issue numbers, no spec § labels, no dates).
- Implementers run only `bash tests/<file>.sh` for files they touch, plus `uvx --from actionlint-py==1.7.12.25 actionlint`, as blocking calls. `bash tests/run.sh` is the orchestrator's, at the marked group boundaries.
- Base: rebased onto current `origin/main` (checked at Task 0).

## Review Focus

1. A non-matrix job: `toJSON(matrix)` is likely `null`; the key must still compute (Task 2, case K7).
2. Inputs with spaces, quotes and newlines (e.g. `pytest-args`) must hash identically in any key order (Task 2, case K6).
3. An expired candidate record must never be checked or matched (Task 3, case F11).
4. More than five candidates: only the five newest are checked (Task 3, case F10).
5. A record naming a different `reports` id than the run's newest one must not skip, even with files in `in/reports/` (Task 5, case D11).

## Script interface (used by Tasks 2-6, 9-11)

`bash .github/scripts/skip-if-tested.sh <find|decide|record>`; environment contract exactly §4.3. Shell functions: `find_record`, `decide`, `write_record`, dispatched by `case "$1"`; one shared preimage function used by both `find_record` and `write_record` (one predicate).

- `find` outputs: `record-name`, `match`, `scope` (`off-default` only), `reason` (§4.6 code), `reason-detail`, `run-id`, `run-url`, `run-number`, `run-attempt`, `record-id`, `reports-id`, `artifact-ids`.
- `decide` outputs (one grouped append, its last action): `skip`, `reports-dir`. Reads `$RUNNER_TEMP/kayghd-tested/preimage.json` for tree, `workflow_sha` and `job` in the skip summary; the caller workflow name in the skip summary is `$GITHUB_WORKFLOW` (runner default; the `github` context is the caller's, §3.6).
- API URLs, exactly: `$GITHUB_API_URL/repos/$GITHUB_REPOSITORY/actions/artifacts?name=<record-name>&per_page=100`, `…/actions/runs/<id>`, `…/actions/runs/<id>/artifacts?name=reports`. Each call: `curl -sS --connect-timeout 10 --max-time 30 -o <file> -w '%{http_code}' -H @- <url>` (a timeout or other curl failure gives R-api) with `Authorization: Bearer $GH_TOKEN` on stdin.
- Caller path: `CALLER_WORKFLOW_REF` minus the `$GITHUB_REPOSITORY/` prefix and the `@<ref>` suffix.

---

### Task 0: Drift check (haiku, 0.1 d)

**Goal:** Prove the branch base has not drifted and record the #21 overlap before any code.
**Files:** none changed.

- [ ] **Step 1: Run the drift check** (`~/.claude/reference/plans-and-specs.md` "Master drift")

```bash
git fetch origin main
git log --oneline HEAD..origin/main
comm -12 <(git diff --name-only $(git merge-base HEAD origin/main) origin/main | sort) \
         <(git diff --name-only $(git merge-base HEAD origin/main) HEAD | sort)
git log --oneline main..feat/21-testmon-selection -- .github/workflows/python-test.yml tests/check-python-test-additive.sh
```
Expected: first two commands print nothing. Any overlap stops the run: report it to the orchestrator, rebase onto `origin/main` and re-verify the §3 anchors before Task 1.

- [ ] **Step 2: Record the #21 overlap.** The last command lists the sibling's commits on `python-test.yml` and `tests/check-python-test-additive.sh`; whichever PR merges second reconciles both (§4.9). Report the list to the orchestrator; no edit here.

---

## Group 1 — the script (Tasks 1-6)

### Task 1: Fake curl routes and real fixtures (sonnet, 0.35 d)

**Goal:** `tests/fakebin/curl` serves routed fixture responses and captures headers, backward compatibly (§5.1).
**Files:** Modify `tests/fakebin/curl`; Create `tests/test_skip_if_tested.sh`, `tests/fixtures/skip-if-tested/*.json`.
**Interfaces — Produces:** fake env `FAKE_API_DIR` (holds `routes`: lines `<status> <path?query> <file>`, file relative to `FAKE_API_DIR`), `FAKE_CURL_EXIT`, `FAKE_CURL_HEADERS`. Route key = the URL with `^https?://[^/]+` stripped. No matching route: stderr `fake curl: no route <path?query>`, exit 3. `-H @-` reads stdin and `--config <f>` reads `<f>`; both append to `$FAKE_CURL_HEADERS`, never `$CALLS_LOG`. With `FAKE_CURL_EXIT` set: log argv, then exit with it. Unset `FAKE_API_DIR`: today's behaviour.

- [ ] **Step 1: Capture fixtures** (operator's `gh` auth; per `~/.claude/reference/secrets-hygiene.md` never print the token). Trim each with `--jq` to the fields of §3.6 (`artifacts[]`: `id,name,expired,created_at,workflow_run{id,repository_id,head_repository_id,head_branch,head_sha}`; runs: `id,event,path,html_url,run_number,run_attempt,head_repository{full_name},repository{full_name}`):
  - `artifacts.json` ← `repos/KayGHD/PenStock/actions/artifacts?name=reports&per_page=6`
  - `run-pr.json` ← `actions/runs/49747915600` (pull_request, `test.yml`); `run-pr-reports.json` ← its `/artifacts?name=reports` (if expired, use the newest green `pull_request` run of `test.yml` from `gh run list --repo KayGHD/PenStock --workflow test.yml --event pull_request --status success -L 1` for both)
  - `run-push.json` ← newest `push` run of `test.yml`; `run-lint-pr.json` ← newest `pull_request` run of `lint.yml`; `run-lint-reports.json` ← that run's `/artifacts?name=reports` (real empty list)
- [ ] **Step 2: Write the failing fake-contract cases** in `tests/test_skip_if_tested.sh` (lib.sh style, `finish` last): `C1` a routed `200` writes the fixture to `-o` and prints `200`; `C2` `printf 'Authorization: Bearer tok\n' | curl -H @- …` puts the line in `$FAKE_CURL_HEADERS` and not in `$CALLS_LOG`; `C3` `FAKE_CURL_EXIT=6` → exit 6; `C4` unrouted path → exit 3.

Run: `bash tests/test_skip_if_tested.sh` — Expected: FAIL on C1-C4 (the fake ignores routes).

- [ ] **Step 3: Implement the routes in `tests/fakebin/curl`;** update its header comment to the new contract.
- [ ] **Step 4: Verify** — `bash tests/test_skip_if_tested.sh` → `test_skip_if_tested.sh: ok`; `bash tests/test_setup_rust.sh` → `ok`.
- [ ] **Step 5: Commit** `test(skip-if-tested): routed fake curl and PenStock API fixtures`

### Task 2: Key, record name and scope gates (sonnet, 0.4 d)

**Goal:** `find` computes the §4.2 preimage and record name and stops before any API call off the default-branch push path or when the input is off (§4.3 `find` 1-3).
**Files:** Create `.github/scripts/skip-if-tested.sh`; Modify `tests/test_skip_if_tested.sh`.
**Interfaces — Produces:** the Script interface above (`find_record`, the preimage function), `preimage.json`. Test helper `baseline()`: `setup_sandbox`, a one-commit git repo in `$SANDBOX/ws`, `GITHUB_STEP_SUMMARY=$SANDBOX/summary`, the §4.3 env with `GITHUB_REPOSITORY=KayGHD/PenStock`, `CALLER_WORKFLOW_REF=KayGHD/PenStock/.github/workflows/test.yml@refs/heads/master`, `DEFAULT_BRANCH=master`, `GITHUB_API_URL=https://api.github.com`, `GH_TOKEN=ghs_fake_token_for_tests_0123`, `TESTED_MATRIX=null`, `GITHUB_WORKFLOW=test`, `GITHUB_SHA=$(git rev-parse HEAD)`, `GITHUB_RUN_ID=777`, `GITHUB_RUN_ATTEMPT=1`.

- [ ] **Step 1: Write failing cases K1, K2, K3, K4, K5, T1 and F1 (find part)** exactly as the §5.1 table, plus:
  - `K6`: `TESTED_INPUTS` with a value `"-k 'a and b'\nline2"` (quotes, spaces, an escaped newline) in two key orders → equal non-empty `record-name`, exit 0.
  - `K7`: `TESTED_MATRIX=null` and `TESTED_MATRIX='{"python-version":"3.12"}'` → both non-empty, different names.
  - `T1` PATH: a fresh dir of symlinks to every executable in `tests/fakebin` and each `$ORIG_PATH` dir except `jq` (first name wins).
  - F1 (find part): push to `refs/heads/master`, `SKIP_IF_TESTED=false` → `reason=R-off`, `$CALLS_LOG` has no `curl`.

Run: `bash tests/test_skip_if_tested.sh` — Expected: FAIL (script missing).

- [ ] **Step 2: Implement** `find_record` steps 1-3 and the preimage function in `.github/scripts/skip-if-tested.sh` (`set -uo pipefail`, header comment states the contract only). Tool check order `curl jq git sha256sum`; R-key detail names the empty variable as `job.workflow_sha` / `job.workflow_repository`.
- [ ] **Step 3: Verify** — `bash tests/test_skip_if_tested.sh` → `ok`.
- [ ] **Step 4: Commit** `feat(skip-if-tested): tested-state key and find scope gates`

### Task 3: find's API lookup (opus, 0.45 d)

**Goal:** `find` steps 4-8 (§4.3): list, filter and sort candidates, accept the first valid run, find its `reports` id.
**Files:** Modify `.github/scripts/skip-if-tested.sh`, `tests/test_skip_if_tested.sh`.
**Interfaces — Consumes:** Task 1 fake and fixtures; Task 2 `baseline()`. **Produces:** helper `route <status> <path?query> <fixture> [jq-filter]` that writes the fixture (through the filter) into `$FAKE_API_DIR` and appends the route; every list fixture is filtered to set `.artifacts[].name` to the case's record name, which the case first reads from a `find` run with `GITHUB_EVENT_NAME=pull_request` in the same env (the event is not in the preimage).

- [ ] **Step 1: Write failing cases F2-F9 (find parts)** per §5.1, on a push to `refs/heads/master`. Case-specific field changes go through the `route` jq filter on the real fixture, one field per case, as the spec does for `name`: F5 sets `head_repository_id` to `repository_id + 1`; F6 orders two candidates older-first with the newer's run → `run-push.json`; F7 routes the run to `run-lint-pr.json`; F9 routes reports to `run-lint-reports.json`. Assert `reason`/`reason-detail` in `$GITHUB_OUTPUT` (summaries come in Task 5), `run-attempt` equal to the fixture's `run_attempt`, and the `runs/` call order in `$CALLS_LOG`. Add:
  - `F10`: six candidates, every run `run-push.json` → exactly five `actions/runs/` calls; `reason=R-reject`.
  - `F11`: one candidate with `expired: true` → no `actions/runs/` call; `reason=R-none`.
- [ ] **Step 2: Run** `bash tests/test_skip_if_tested.sh` — Expected: FAIL on F2-F11 (no lookup yet).
- [ ] **Step 3: Implement** steps 4-8 of `find_record` (HTTP 403/404 → R-perm with the code as detail; other non-2xx, curl exit or bad JSON → R-api with `HTTP <code>` / `curl exit <n>`).
- [ ] **Step 4: Verify** — `bash tests/test_skip_if_tested.sh` → `ok`.
- [ ] **Step 5: Commit** `feat(skip-if-tested): find a same-repo pull_request run that recorded the key`

### Task 4: record (sonnet, 0.15 d)

**Goal:** `record` writes `$RUNNER_TEMP/kayghd-tested/out/kayghd-tested.json` in the §4.3 shape.
**Files:** Modify `.github/scripts/skip-if-tested.sh`, `tests/test_skip_if_tested.sh`.
**Interfaces — Produces:** `write_record`; helper `make_record` (runs `record` with `GITHUB_EVENT_NAME=pull_request` in the case's workspace and returns the file path), used by Task 5.

- [ ] **Step 1: Write failing case R1** per §5.1 (`GITHUB_SHA`, `GITHUB_RUN_ID=777`, `GITHUB_RUN_ATTEMPT=1`, `REPORTS_ID=123`): `.preimage` equals `jq -S -c . preimage.json` from a prior `find`; `.run_id == 777` and `.run_attempt == 1` as numbers; `.reports_artifact_id == "123"`.
- [ ] **Step 2: Run** `bash tests/test_skip_if_tested.sh` — Expected: FAIL on R1.
- [ ] **Step 3: Implement** `write_record` (recomputes the preimage with the shared function).
- [ ] **Step 4: Verify** — `bash tests/test_skip_if_tested.sh` → `ok`.
- [ ] **Step 5: Commit** `feat(skip-if-tested): record the tested state`

### Task 5: decide and the summaries (opus, 0.45 d)

**Goal:** `decide` steps 1-7 (§4.3) and every §4.6 summary; the token check across all cases.
**Files:** Modify `.github/scripts/skip-if-tested.sh`, `tests/test_skip_if_tested.sh`.
**Interfaces — Consumes:** Task 3 `find` outputs (fed into decide's env by helper `run_decide`, which maps each `find` output to its §4.5 env name), Task 4 `make_record`.

- [ ] **Step 1: Write failing cases** D1-D10, D7b and the summary parts of F1-F4 and F7, exactly per §5.1 (D6 runs D4 in both layouts; D10 extracts the body between `^decide() {` and `^}` and counts `GITHUB_OUTPUT` == 1). Add:
  - `D11`: record `reports_artifact_id` `"111"`, `REPORTS_ID=222`, `in/<record-name>/` and `in/reports/coverage.json` present → `skip=false`; summary contains `` `reports` artifact is missing ``.
  - `S1`: `teardown_case` (replaces bare `teardown_sandbox` in every case) asserts `$CALLS_LOG` and `$OUT` do not contain `$GH_TOKEN`; F8 additionally asserts `$FAKE_CURL_HEADERS` contains `Authorization: Bearer ghs_fake_token_for_tests_0123`.
- [ ] **Step 2: Run** `bash tests/test_skip_if_tested.sh` — Expected: FAIL on the D cases (no `decide`).
- [ ] **Step 3: Implement** `decide`: all values computed first, outputs in one `{ …; } >>"$GITHUB_OUTPUT"` at the end; summary text verbatim from §4.6 with `<detail>` from `REASON_DETAIL`.
- [ ] **Step 4: Verify** — `bash tests/test_skip_if_tested.sh` → `ok`.
- [ ] **Step 5: Commit** `feat(skip-if-tested): decide, skip summary and full-run reasons`

### Task 6: Script against the real API (sonnet, 0.1 d; verification-only)

**Goal:** Prove URL, auth header and parsing against api.github.com (§5.3).
**Files:** none changed.

- [ ] **Step 1: Run** in a `mktemp -d` git repo (one commit), env as §5.3 plus §4.3 values (`WF_REPO=KayGHD/KayGHD`, `WF_SHA=$(git -C <worktree> rev-parse HEAD)`, `TESTED_JOB=python-test.yml:test`, `TESTED_INPUTS='{}'`, `TESTED_MATRIX=null`, `SKIP_IF_TESTED=true`, `CALLER_WORKFLOW_REF=KayGHD/PenStock/.github/workflows/test.yml@refs/heads/master`), with `GH_TOKEN=$(gh auth token)` set inside the same command, never echoed; `bash <worktree>/.github/scripts/skip-if-tested.sh find`, then `decide` with `FIND_OUTCOME=success` and `find`'s outputs mapped as in Task 5.
Expected: both exit 0; `$GITHUB_OUTPUT` has `match=false`, `reason=R-none`; summary starts `### Ran in full: no pull_request run recorded`. A `reason=R-perm`/`R-api` here is a failure to report, not a pass.

**Group boundary A — orchestrator:** `bash tests/run.sh` → `all 8 file(s) passed` (7 today + `test_skip_if_tested.sh`).

---

## Group 2 — static checks and workflow wiring (Tasks 7-11)

`check-skip-additive.sh` and the extended `check-shared-steps.sh` are written first and stay red until Task 11. Every failure line they print starts with the workflow file name (`python-test.yml`, `python-lint.yml`, `rust-pyo3.yml`), so each wiring task's GREEN is "no line for my workflow".

### Task 7: Retire the python-test additive check; add check-skip-additive.sh (opus, 0.35 d)

**Goal:** One additive check over all three workflows against `BASELINE=5bf399f` (§5.2 first bullet).
**Files:** Delete `tests/check-python-test-additive.sh`; Create `tests/check-skip-additive.sh` (pattern of the retired file: baseline from `git show`, `uvx --from pyyaml==6.0.2 python - …`).
**Interfaces — Produces:** constants `GUARD = "steps.tested.outputs.skip != 'true'"`, `guarded(x)` → `${{ GUARD }}` when `x` is absent, else `${{ GUARD && (X) }}` with `X` the inner expression of `${{ X }}` or bare `X`; `NEW_DECISION = ("Find a PR run that tested this state", "Download the PR run's record and reports", "Skip if tested")`, `NEW_RECORD = ("Record the tested state", "Upload the tested record")`, `REPUBLISH = "Re-publish the PR run's reports"`. Steps keyed by `name`, else `uses`.

- [ ] **Step 1: Write the check**, header comment stating rules (1)-(3) of §5.2 and the rebaseline-or-retire rule. Expected step lists per job (baseline steps in baseline order):
  - python-test `test`: GPU lock, checkout, Locate (unchanged), shared scripts (`if` exactly `${{ inputs.native-package != '' || inputs.native-module != '' || (job.workflow_sha != '' && job.workflow_repository != '') }}`), NEW_DECISION, 14 guarded steps (upload gains only `id: reports`), REPUBLISH, NEW_RECORD.
  - python-lint `lint`: checkout, new `Check out the shared scripts` (`if` exactly `${{ job.workflow_sha != '' && job.workflow_repository != '' }}`), NEW_DECISION, 9 guarded steps, NEW_RECORD.
  - rust-pyo3 `rust` and `python`: checkout, Locate, shared scripts (all unchanged), NEW_DECISION, every later baseline step guarded, NEW_RECORD.
  - inputs: baseline plus exactly the §4.1 `skip-if-tested`, last; job keys other than `steps` and workflow keys other than inputs unchanged.
- [ ] **Step 2: Run** `bash tests/check-skip-additive.sh` — Expected: exit 1, with failure lines for all three workflows (input missing, step lists differ). A Python traceback is not the expected failure.
- [ ] **Step 3: Commit** (red check, retired file) `test(workflows): additive check for the skip-if-tested wiring`

### Task 8: Extend check-shared-steps.sh (sonnet, 0.2 d)

**Goal:** Parity of the shared-scripts checkout and the five new steps across every job (§5.2 second bullet).
**Files:** Modify `tests/check-shared-steps.sh` (header comment and the embedded Python; add `python-lint.yml` as a third argument).
**Interfaces — Consumes:** step names from Task 7.

- [ ] **Step 1: Extend the check:**
  - `Check out the shared scripts` in python-lint `lint` equals python-test's except `if`; `Locate this workflow's commit` stays required only in python-test and rust-pyo3.
  - The five new steps in python-test `test`, python-lint `lint`, rust-pyo3 `rust`, `python` equal python-test's key for key except `env.TESTED_JOB`, which must equal `<workflow file>:<job id>`, and the record step's `env.REPORTS_ID`, which must be `${{ steps.reports.outputs.artifact-id }}` in python-test and `''` in every other job (actionlint 1.7.12.25 rejects `steps.reports` where no step has that id).
  - In python-test (the reference), `Download …` `if` is `${{ steps.tested-find.outputs.match == 'true' }}`, `Record the tested state` `if` is `${{ success() && github.event_name == 'pull_request' }}`, `Upload the tested record` `if` is `${{ success() && github.event_name == 'pull_request' && steps.tested-find.outputs.record-name != '' }}` (a failed PR job never records).
  - `HOSTED_ONLY` becomes `${{ steps.tested.outputs.skip != 'true' && (runner.environment != 'self-hosted') }}`.
- [ ] **Step 2: Run** `bash tests/check-shared-steps.sh` — Expected: exit 1 with lines naming the missing new steps (no traceback).
- [ ] **Step 3: Commit** `test(workflows): parity of the skip-if-tested steps across jobs`

### Task 9: python-test.yml wiring (sonnet, 0.25 d)

**Goal:** python-test `test` per §4.5 "python-test.yml `test`".
**Files:** Modify `.github/workflows/python-test.yml`, `.github/actionlint.yaml` only if actionlint needs it (it already ignores `workflow_(sha|repository)` here).
**Interfaces — Consumes:** Script interface; the §4.5 YAML with every `…` written out: the `Skip if tested` env block is `SKIP_IF_TESTED`, `DEFAULT_BRANCH`, `FIND_OUTCOME: ${{ steps.tested-find.outcome }}`, `MATCH`, `REASON`, `REASON_DETAIL`, `SCOPE`, `DOWNLOAD_OUTCOME: ${{ steps.tested-download.outcome }}`, `RUN_URL`, `RUN_NUMBER`, `RUN_ATTEMPT`, `REPORTS_ID`, `RECORD_NAME` (each from the same-named `steps.tested-find.outputs.*`, kebab-case); the record step's env is Find's env plus `REPORTS_ID: ${{ steps.reports.outputs.artifact-id }}`.

- [ ] **Step 1: RED is Tasks 7-8.** Run `bash tests/check-skip-additive.sh; bash tests/check-shared-steps.sh` — Expected: lines starting `python-test.yml` present.
- [ ] **Step 2: Edit:** add the input (§4.1); widen the shared-scripts `if`; insert the three decision steps after it; guard the 14 steps from `Install uv` to `Upload coverage and pyright reports` (`guarded`, Task 7); add `id: reports` to the upload; append `Re-publish the PR run's reports` (§4.5 values) and the two record steps (`TESTED_JOB: python-test.yml:test`).
- [ ] **Step 3: Verify** — `bash tests/check-skip-additive.sh; bash tests/check-shared-steps.sh` print no line starting `python-test.yml`; `uvx --from actionlint-py==1.7.12.25 actionlint` → exit 0.
- [ ] **Step 4: Commit** `feat(python-test): skip the default-branch push when the PR run tested this state`

### Task 10: python-lint.yml wiring (sonnet, 0.15 d)

**Goal:** python-lint `lint` per §4.5; actionlint config entry.
**Files:** Modify `.github/workflows/python-lint.yml`, `.github/actionlint.yaml` (add `'**/python-lint.yml'` with the same ignore line).
**Interfaces — Consumes:** Task 9's steps, copied verbatim except `TESTED_JOB: python-lint.yml:lint` and the record step's `REPORTS_ID: ''`.

- [ ] **Step 1: RED** — `bash tests/check-skip-additive.sh; bash tests/check-shared-steps.sh` → lines starting `python-lint.yml`.
- [ ] **Step 2: Edit:** input; `Check out the shared scripts` after `actions/checkout@v7` (copy of python-test's, Task 7 `if`, no `Locate`); decision steps; 9 guarded steps; two record steps.
- [ ] **Step 3: Verify** — no `python-lint.yml` lines from both checks; actionlint exit 0. actionlint 1.7.12.25 flags `steps.reports` as undefined in a job without that step id, which is why this job's record step sets `REPORTS_ID: ''` (spec §4.5; Task 8's parity already allows it).
- [ ] **Step 4: Commit** `feat(python-lint): skip the default-branch push when the PR run tested this state`

### Task 11: rust-pyo3.yml wiring and README (sonnet, 0.25 d)

**Goal:** Both rust-pyo3 jobs per §4.5; README section per §4.10.
**Files:** Modify `.github/workflows/rust-pyo3.yml`, `README.md` (new `## Skipping the post-merge run` section, before `## Rust + PyO3 + maturin: rust-pyo3.yml`).
**Interfaces — Consumes:** Task 10's (python-lint's) steps, including its record step's `REPORTS_ID: ''`, with `TESTED_JOB: rust-pyo3.yml:rust` / `rust-pyo3.yml:python`.

- [ ] **Step 1: RED** — `bash tests/check-skip-additive.sh; bash tests/check-shared-steps.sh` → lines starting `rust-pyo3.yml`; `grep -c '^## Skipping the post-merge run$' README.md` → `0`.
- [ ] **Step 2: Edit rust-pyo3.yml:** input; decision steps after `Check out the shared scripts` in each job; guard every later baseline step (the two cache steps' `if` becomes the guarded `runner.environment != 'self-hosted'`; `save-if` unchanged); two record steps.
- [ ] **Step 3: Write the README section**: the input row, the `actions: read` requirement, what is compared (tree, shared-workflow revision, job, inputs, matrix leg), the summary, fail-open, the 14-day window, and the self-hosted note for all three workflows: `curl`, `jq` and `sha256sum` on the runner `PATH` for skips; without them the job runs in full.
- [ ] **Step 4: Verify** — `bash tests/check-skip-additive.sh` → `check-skip-additive.sh: ok`; `bash tests/check-shared-steps.sh` → `check-shared-steps.sh: ok`; actionlint exit 0; `grep -A40 '^## Skipping the post-merge run$' README.md | grep -c 'actions: read\|sha256sum\|skip-if-tested'` ≥ 3.
- [ ] **Step 5: Commit** `feat(rust-pyo3): skip the default-branch push when the PR run tested this state`

**Group boundary B — orchestrator:** `bash tests/run.sh` → `all 8 file(s) passed`; `uvx --from actionlint-py==1.7.12.25 actionlint` → exit 0.

---

### Task 12: PR, review and merge (orchestrator's pipeline; no estimate)

No implementer action. The orchestrator's pipeline steps 10-12 (simplify, code review, verify-change, its own merge) own the PR, its review and the merge; re-run the Task 0 drift check before the PR. The repo has no CI of its own (profile `required_checks: []`), so there are no checks to watch.

---

## Verification handed to the orchestrator

Not implementer tasks; run after code review, in this order. Spec §7 row 6 is settled by orchestrator ruling R10 (ACCEPT-AS-IS: the copied toolkit/tcs-patterns trees are real code, not a synthetic stand-in).

**Stage A — private probe repo (§5.4):**
1. `gh repo create KayGHD/skip-if-tested-probe --private`; content = `KayGHD/kayghd-toolkit` `main` HEAD tree.
2. In its `test.yml` and `lint.yml`: every self-hosted `runs-on` (shared-workflow `runs-on` inputs and the direct jobs `coverage-gates`, `shell`) → `ubuntu-latest`; drop and name any direct job that cannot run there; pins → `@feat/20-skip-post-merge-if-tested`; `permissions: {contents: read, actions: read}`; `lint.yml` `python-versions: '["3.12","3.13"]'`; a second python-test call shaped like parsim's `examples` (coverage on, JSON report renamed, `pyright-ratchet: false`).
3. Add `rust.yml` calling `rust-pyo3.yml` over `KayGHD/tcs-patterns` `rust/` copied in (`check-manifests: rust/Cargo.toml`, `python-project: rust`) and a root `rust-toolchain.toml`.
4. Run A1-A7 exactly as the §5.4 table; read logs with `gh run view <id> --repo KayGHD/skip-if-tested-probe --log`. For A3 check: summary tree = `git rev-parse <merge sha>^{tree}`; summary test merge commit = the merge commit in A2's `test` checkout log; `gh api repos/KayGHD/skip-if-tested-probe/git/commits/<that sha> --jq .tree.sha` = the same tree; `reports` re-published on `test`, none on `examples`; `coverage-gates` green; no `uv sync`/`pytest`/`cargo` lines. Record A5's HTTP code (403 or 404, spec §7 row 3).
5. Archive or delete the probe only with the user's go-ahead.

**Stage B — PenStock PR path (§5.4):** load `penstock:gpu-run-serialization` first; build a scratch branch with git plumbing from `origin/master`, `test.yml`/`lint.yml` pinned to `@feat/20-skip-post-merge-if-tested`, `actions: read` added; open as a draft PR naming no issue. Expected: `test` and `lint` green with master's latest pytest outcome; artifacts include `kayghd-tested-*` for `test` and the lint leg, plus `reports`; `coverage-gates` green; find step logs the off-default line, no summary; record whether remote-gpu provides `job.workflow_*` (shared-scripts step ran, record uploaded). Close the PR and delete the branch.

**Rollout (§4.11, after merge):** (1) PenStock PR adds `actions: read` and pins `test.yml`/`lint.yml` to the merge SHA; (2) observe on PenStock `master` two pushes that skip with the A3 checks and `coverage-gates` green, and one push that runs full with a correct reason; (3) the user moves `v2` to the merge commit; PenStock repins to `@v2`, keeping `actions: read`.

## Review triage

- p1: applied — spec §4.6 skip block now reads "None of the job's own steps ran." (plan Global Constraints copies §4.6 verbatim); spec triage line added.
- p2: applied — Task 11 Interfaces: copies Task 10's (python-lint's) steps with `REPORTS_ID: ''`.
- p3: applied — fallback unconditional: Task 8 parity bullet excludes `env.REPORTS_ID` (python-test `steps.reports…`, others `''`); Task 10 Interfaces and Step 3; spec §4.5, §5.2, §7 row 5 amended.
- p4: applied — "Verification handed to the orchestrator" points to ruling R10 instead of asking the user.
- p5: applied — Task 12 is the orchestrator's pipeline steps 10-12, no implementer action, no checks to watch.
- p6: applied — Task 3 Interfaces: record name read from a prior `pull_request` `find` in the same env.
- p7: applied — Task 2 `baseline()` sets `GITHUB_WORKFLOW`, `GITHUB_SHA`, `GITHUB_RUN_ID`, `GITHUB_RUN_ATTEMPT`.

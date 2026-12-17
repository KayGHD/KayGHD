#!/usr/bin/env bash
# skip-if-tested.sh: the routed fake curl contract and the script's cases.
# shellcheck disable=SC2016  # route's jq filters read $rec, bound by jq
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

FIXTURES="$TESTS_DIR/fixtures/skip-if-tested"
API=https://api.github.com/repos/KayGHD/PenStock/actions

# teardown_case: the token check every case ends with (the GH_TOKEN value is in neither the
# curl argv log nor the captured output), then the sandbox teardown.
teardown_case() {
  if [[ -n "${GH_TOKEN:-}" ]]; then
    assert_not_contains "$(<"$CALLS_LOG")" "$GH_TOKEN" "S1 token in CALLS_LOG"
    assert_not_contains "${OUT:-}" "$GH_TOKEN" "S1 token in output"
  fi
  teardown_sandbox
}

# routed_api: points the fake curl at an empty route table under $SANDBOX/api, with an empty
# header log.
routed_api() {
  export FAKE_API_DIR="$SANDBOX/api" FAKE_CURL_HEADERS="$SANDBOX/headers.log"
  mkdir -p "$FAKE_API_DIR"
  : >"$FAKE_API_DIR/routes"
  : >"$FAKE_CURL_HEADERS"
}

# routed_sandbox: a sandbox whose fake curl serves the fixtures, with one route to run-pr.json.
routed_sandbox() {
  setup_sandbox
  routed_api
  cp "$FIXTURES"/*.json "$FAKE_API_DIR/"
  printf '%s\n' "200 /repos/KayGHD/PenStock/actions/runs/49747915600 run-pr.json" \
    >"$FAKE_API_DIR/routes"
}

# C1 a routed 200 writes the fixture to -o and prints the status
routed_sandbox
code=$(curl -s -o "$SANDBOX/body.json" -w '%{http_code}' "$API/runs/49747915600")
assert_eq 200 "$code" "C1 status"
assert_eq "$(<"$FIXTURES/run-pr.json")" "$(<"$SANDBOX/body.json")" "C1 body"
teardown_case

# C2 a header read from stdin goes to FAKE_CURL_HEADERS and never to CALLS_LOG
routed_sandbox
printf 'Authorization: Bearer tok\n' |
  curl -s -H @- -o "$SANDBOX/body.json" -w '%{http_code}' "$API/runs/49747915600" >/dev/null
assert_contains "$(<"$FAKE_CURL_HEADERS")" "Authorization: Bearer tok" "C2 header captured"
assert_not_contains "$(<"$CALLS_LOG")" "tok" "C2 header absent from CALLS_LOG"
printf 'header = "X-Cfg: cfgval"\n' >"$SANDBOX/curl.cfg"
curl -s --config "$SANDBOX/curl.cfg" -o "$SANDBOX/body.json" "$API/runs/49747915600"
assert_contains "$(<"$FAKE_CURL_HEADERS")" "cfgval" "C2 config captured"
assert_contains "$(<"$CALLS_LOG")" "curl " "C2 argv still logged"
teardown_case

# C3 FAKE_CURL_EXIT makes the fake exit with that code, after logging argv
routed_sandbox
export FAKE_CURL_EXIT=6
curl -s -o "$SANDBOX/body.json" "$API/runs/49747915600"
assert_eq 6 "$?" "C3 exit"
assert_contains "$(<"$CALLS_LOG")" "runs/49747915600" "C3 argv logged"
teardown_case

# C4 an unrouted path fails with exit 3 and names the path
routed_sandbox
run_capture curl -s -o "$SANDBOX/body.json" "$API/runs/1"
assert_eq 3 "$RC" "C4 exit"
assert_contains "$OUT" "fake curl: no route /repos/KayGHD/PenStock/actions/runs/1" "C4 message"
teardown_case

SCRIPT="$REPO_DIR/.github/scripts/skip-if-tested.sh"
INPUTS_A='{"python-version":"3.12","pytest-args":"-q"}'

# baseline: a sandbox with a one-commit git repo in $SANDBOX/ws and the script's environment
# for a pull_request event of the default-branch workflow.
baseline() {
  setup_sandbox
  git init -q .
  echo one >f.txt
  git add f.txt
  git -c user.name=t -c user.email=t@t.invalid commit -q -m one
  export GITHUB_STEP_SUMMARY="$SANDBOX/summary"
  : >"$GITHUB_STEP_SUMMARY"
  export GITHUB_REPOSITORY=KayGHD/PenStock
  export CALLER_WORKFLOW_REF=KayGHD/PenStock/.github/workflows/test.yml@refs/heads/master
  export DEFAULT_BRANCH=master
  export GITHUB_API_URL=https://api.github.com
  export GH_TOKEN=ghs_fake_token_for_tests_0123
  export TESTED_MATRIX=null
  export GITHUB_WORKFLOW=test
  GITHUB_SHA=$(git rev-parse HEAD)
  export GITHUB_SHA
  export GITHUB_RUN_ID=777
  export GITHUB_RUN_ATTEMPT=1
  export GITHUB_EVENT_NAME=pull_request
  export GITHUB_REF=refs/pull/1/merge
  export SKIP_IF_TESTED=true
  export TESTED_JOB=python-test.yml:test
  export TESTED_INPUTS="$INPUTS_A"
  export WF_REPO=KayGHD/KayGHD
  export WF_SHA=0123456789abcdef0123456789abcdef01234567
}

# run_find: runs `find` with a fresh $GITHUB_OUTPUT; sets $OUT and $RC.
run_find() {
  : >"$GITHUB_OUTPUT"
  run_capture bash "$SCRIPT" find
}

# run_decide [NAME=VALUE...]: runs `decide` with the outputs of the last `find` (in
# $GITHUB_OUTPUT) under the env names the workflow step gives them, FIND_OUTCOME and
# DOWNLOAD_OUTCOME `success`, each overridden by a NAME=VALUE argument; then a fresh
# $GITHUB_OUTPUT holds decide's outputs alone. Sets $OUT and $RC.
run_decide() {
  local -a env=(
    FIND_OUTCOME=success DOWNLOAD_OUTCOME=success
    "MATCH=$(out_value match)" "SCOPE=$(out_value scope)" "REASON=$(out_value reason)"
    "REASON_DETAIL=$(out_value reason-detail)" "RUN_URL=$(out_value run-url)"
    "RUN_NUMBER=$(out_value run-number)" "RUN_ATTEMPT=$(out_value run-attempt)"
    "REPORTS_ID=$(out_value reports-id)" "RECORD_NAME=$(out_value record-name)" "$@"
  )
  : >"$GITHUB_OUTPUT"
  run_capture env "${env[@]}" bash "$SCRIPT" decide
}

# summary: the job summary written so far.
summary() {
  cat "$GITHUB_STEP_SUMMARY"
}

# record_name: the record-name output of one `find` run.
record_name() {
  run_find
  out_value record-name
}

# make_record: runs `record` for a pull_request event in the case's workspace with a fresh
# $GITHUB_OUTPUT; prints the path of the record file (call it in a command substitution, so $RC and
# $OUT stay out of the caller).
make_record() {
  : >"$GITHUB_OUTPUT"
  GITHUB_EVENT_NAME=pull_request run_capture bash "$SCRIPT" record
  printf '%s' "$RUNNER_TEMP/kayghd-tested/out/kayghd-tested.json"
}

# K1 off the default branch: the record name is computed, no API call, no summary
baseline
run_find
assert_eq 0 "$RC" "K1 exit"
assert_eq false "$(out_value match)" "K1 match"
k1=$(out_value record-name)
[[ "$k1" =~ ^kayghd-tested-[0-9a-f]{64}$ ]] || fail "K1 record-name [$k1]"
assert_not_contains "$(<"$CALLS_LOG")" "curl" "K1 no curl"
assert_eq "" "$(<"$GITHUB_STEP_SUMMARY")" "K1 summary"
assert_eq "off-default" "$(out_value scope)" "K1 scope"
assert_contains "$(<"$RUNNER_TEMP/kayghd-tested/preimage.json")" '"selection":"full"' "K1 preimage"
teardown_case

# K2 a push to a non-default branch
baseline
export GITHUB_EVENT_NAME=push GITHUB_REF=refs/heads/feature
run_find
assert_eq 0 "$RC" "K2 exit"
assert_eq false "$(out_value match)" "K2 match"
assert_eq "off-default" "$(out_value scope)" "K2 scope"
assert_not_contains "$(<"$CALLS_LOG")" "curl" "K2 no curl"
teardown_case

# K3 the inputs in another key order give the same name
baseline
k1=$(record_name)
export TESTED_INPUTS='{"pytest-args":"-q","python-version":"3.12"}'
assert_eq "$k1" "$(record_name)" "K3 key order"
teardown_case

# K4 each key component changes the name
baseline
k1=$(record_name)
names=("$k1")
names+=("$(
  git -c user.name=t -c user.email=t@t.invalid commit -q --allow-empty -m two
  echo two >>f.txt
  git add f.txt
  git -c user.name=t -c user.email=t@t.invalid commit -q -m three
  record_name
)")
names+=("$(
  export WF_SHA=fedcba9876543210fedcba9876543210fedcba98
  record_name
)")
names+=("$(
  export TESTED_JOB=python-lint.yml:lint
  record_name
)")
names+=("$(
  export TESTED_INPUTS='{"python-version":"3.13","pytest-args":"-q"}'
  record_name
)")
names+=("$(
  export TESTED_MATRIX='{"python-version":"3.12"}'
  record_name
)")
assert_eq 6 "$(printf '%s\n' "${names[@]}" | sort -u | wc -l)" "K4 six distinct names"
for n in "${names[@]}"; do
  [[ "$n" =~ ^kayghd-tested-[0-9a-f]{64}$ ]] || fail "K4 name [$n]"
done
teardown_case

# K5 an empty workflow sha cannot be keyed
baseline
export WF_SHA=
run_find
assert_eq 0 "$RC" "K5 exit"
assert_eq "" "$(out_value record-name)" "K5 record-name"
assert_eq false "$(out_value match)" "K5 match"
assert_eq R-key "$(out_value reason)" "K5 reason"
assert_contains "$(out_value reason-detail)" "job.workflow_sha" "K5 detail"
teardown_case
baseline
export WF_REPO=
run_find
assert_eq R-key "$(out_value reason)" "K5 repo reason"
assert_contains "$(out_value reason-detail)" "job.workflow_repository" "K5 repo detail"
teardown_case

# K6 an input with quotes, spaces and an escaped newline hashes identically in any key order
baseline
export TESTED_INPUTS='{"pytest-args":"-k '\''a and b'\''\nline2","x":"1"}'
n1=$(record_name)
export TESTED_INPUTS='{"x":"1","pytest-args":"-k '\''a and b'\''\nline2"}'
n2=$(record_name)
[[ -n "$n1" ]] || fail "K6 empty name"
assert_eq "$n1" "$n2" "K6 order"
teardown_case

# K7 a non-matrix job (null) and a matrix leg both key, to different names
baseline
export TESTED_MATRIX=null
n1=$(record_name)
export TESTED_MATRIX='{"python-version":"3.12"}'
n2=$(record_name)
[[ -n "$n1" && -n "$n2" ]] || fail "K7 empty name [$n1] [$n2]"
[[ "$n1" != "$n2" ]] || fail "K7 names equal"
teardown_case

# K8 find keys on a full selection whatever SELECTION holds
baseline
k=$(record_name)
SELECTION=partial run_find
assert_eq "$k" "$(out_value record-name)" "K8 record-name"
assert_contains "$(<"$RUNNER_TEMP/kayghd-tested/preimage.json")" '"selection":"full"' "K8 preimage"
teardown_case

# T1 a PATH without jq: no key, R-tool naming jq
baseline
nojq="$SANDBOX/nojq"
mkdir -p "$nojq"
IFS=: read -r -a path_dirs <<<"$TESTS_DIR/fakebin:$ORIG_PATH"
for d in "${path_dirs[@]}"; do
  [[ -d "$d" ]] || continue
  for f in "$d"/*; do
    b=${f##*/}
    [[ "$b" == jq || -e "$nojq/$b" || ! -f "$f" || ! -x "$f" ]] && continue
    ln -s "$f" "$nojq/$b"
  done
done
PATH="$nojq" run_find
assert_eq 0 "$RC" "T1 exit"
assert_eq "" "$(out_value record-name)" "T1 record-name"
assert_eq R-tool "$(out_value reason)" "T1 reason"
assert_contains "$(out_value reason-detail)" "jq" "T1 detail"
teardown_case

# F1 (find part) push to the default branch with the input off: R-off, no API call
baseline
export GITHUB_EVENT_NAME=push GITHUB_REF=refs/heads/master SKIP_IF_TESTED=false
run_find
assert_eq 0 "$RC" "F1 exit"
assert_eq false "$(out_value match)" "F1 match"
assert_eq R-off "$(out_value reason)" "F1 reason"
assert_eq "" "$(out_value scope)" "F1 scope"
assert_not_contains "$(<"$CALLS_LOG")" "curl" "F1 no curl"
run_decide
assert_eq 0 "$RC" "F1 decide exit"
assert_eq false "$(out_value skip)" "F1 skip"
assert_eq "### Ran in full: \`skip-if-tested\` is false." "$(summary)" "F1 summary"
teardown_case

# route STATUS PATH_QUERY FIXTURE [JQ_FILTER]: serves FIXTURE (through JQ_FILTER, with $rec bound
# to $REC) at PATH_QUERY with STATUS from the fake curl of push_case.
route() {
  local file
  file="route-$(wc -l <"$FAKE_API_DIR/routes").json"
  jq -c --arg rec "${REC:-}" "${4:-.}" "$FIXTURES/$3" >"$FAKE_API_DIR/$file"
  printf '%s %s %s\n' "$1" "$2" "$file" >>"$FAKE_API_DIR/routes"
}

RUNS=/repos/KayGHD/PenStock/actions/runs

# push_case: baseline, $REC from a pull_request `find`, then a push to the default branch whose
# API calls go to the routed fake curl.
push_case() {
  baseline
  REC=$(record_name)
  LIST="/repos/KayGHD/PenStock/actions/artifacts?name=$REC&per_page=100"
  export GITHUB_EVENT_NAME=push GITHUB_REF=refs/heads/master
  routed_api
  : >"$CALLS_LOG"
}

# runs_calls: the actions/runs/ requests of $CALLS_LOG, in order.
runs_calls() {
  grep -oE 'actions/runs/[^ ]+' "$CALLS_LOG"
}

# F2 a 403 on the artifacts list: R-perm with the code
push_case
route 403 "$LIST" artifacts.json '.artifacts[].name = $rec'
run_find
assert_eq 0 "$RC" "F2 exit"
assert_eq false "$(out_value match)" "F2 match"
assert_eq R-perm "$(out_value reason)" "F2 reason"
assert_eq 403 "$(out_value reason-detail)" "F2 detail"
run_decide
assert_eq false "$(out_value skip)" "F2 skip"
assert_contains "$(summary)" "the job token cannot read Actions (HTTP 403): add \`actions: read\`" "F2 summary"
teardown_case

# F3 a curl failure: R-api with the curl exit status
push_case
export FAKE_CURL_EXIT=6
run_find
assert_eq 0 "$RC" "F3 exit"
assert_eq false "$(out_value match)" "F3 match"
assert_eq R-api "$(out_value reason)" "F3 reason"
assert_eq "curl exit 6" "$(out_value reason-detail)" "F3 detail"
run_decide
assert_eq false "$(out_value skip)" "F3 skip"
assert_eq "### Ran in full: the record lookup failed (curl exit 6)." "$(summary)" "F3 summary"
teardown_case

# F3b another non-2xx on the artifacts list: R-api with the HTTP code
push_case
route 500 "$LIST" artifacts.json '.artifacts[].name = $rec'
run_find
assert_eq R-api "$(out_value reason)" "F3b reason"
assert_eq "HTTP 500" "$(out_value reason-detail)" "F3b detail"
teardown_case

# F4 no record of this name: R-none
push_case
route 200 "$LIST" run-lint-reports.json
run_find
assert_eq 0 "$RC" "F4 exit"
assert_eq false "$(out_value match)" "F4 match"
assert_eq R-none "$(out_value reason)" "F4 reason"
assert_eq "" "$(runs_calls)" "F4 no runs/ call"
run_decide
assert_eq false "$(out_value skip)" "F4 skip"
assert_contains "$(summary)" "### Ran in full: no pull_request run recorded this tree" "F4 summary"
teardown_case

# F5 a fork record (head repository differs) is never a candidate
push_case
route 200 "$LIST" artifacts.json \
  '.artifacts |= .[:1] | .artifacts[].name = $rec
   | .artifacts[0].workflow_run.head_repository_id = .artifacts[0].workflow_run.repository_id + 1'
run_find
assert_eq 0 "$RC" "F5 exit"
assert_eq R-none "$(out_value reason)" "F5 reason"
assert_eq "" "$(runs_calls)" "F5 no runs/ call"
teardown_case

# F6 candidates are checked newest first; a push run is passed over for an older valid one
push_case
route 200 "$LIST" artifacts.json '.artifacts |= [.[2], .[0]] | .artifacts[].name = $rec'
route 200 "$RUNS/49751464340" run-push.json
route 200 "$RUNS/49747915600" run-pr.json
route 200 "$RUNS/49747915600/artifacts?name=reports" run-pr-reports.json
run_find
assert_eq 0 "$RC" "F6 exit"
assert_eq true "$(out_value match)" "F6 match"
assert_eq "actions/runs/49751464340
actions/runs/49747915600
actions/runs/49747915600/artifacts?name=reports" "$(runs_calls)" "F6 call order"
assert_eq 49747915600 "$(out_value run-id)" "F6 run-id"
assert_eq 16977350605 "$(out_value record-id)" "F6 record-id"
assert_eq 1 "$(out_value run-attempt)" "F6 run-attempt"
teardown_case

# F7 a pull_request run of another workflow file: R-reject with the count and caller path
push_case
route 200 "$LIST" artifacts.json '.artifacts |= .[:1] | .artifacts[].name = $rec'
route 200 "$RUNS/49751464340" run-lint-pr.json
run_find
assert_eq 0 "$RC" "F7 exit"
assert_eq false "$(out_value match)" "F7 match"
assert_eq R-reject "$(out_value reason)" "F7 reason"
assert_eq "1 .github/workflows/test.yml" "$(out_value reason-detail)" "F7 detail"
assert_eq "actions/runs/49751464340" "$(runs_calls)" "F7 call order"
run_decide
assert_eq false "$(out_value skip)" "F7 skip"
assert_eq "### Ran in full: 1 record(s) found, none from a same-repository pull_request run of \`.github/workflows/test.yml\`." \
  "$(summary)" "F7 summary"
teardown_case

# F8 a match whose run has a reports artifact: both ids
push_case
route 200 "$LIST" artifacts.json '.artifacts |= .[:1] | .artifacts[].name = $rec'
route 200 "$RUNS/49751464340" run-pr.json
route 200 "$RUNS/49751464340/artifacts?name=reports" run-pr-reports.json
run_find
assert_eq 0 "$RC" "F8 exit"
assert_eq true "$(out_value match)" "F8 match"
assert_eq "" "$(out_value reason)" "F8 reason"
assert_eq 49751464340 "$(out_value run-id)" "F8 run-id"
assert_eq "https://github.com/KayGHD/PenStock/actions/runs/49747915600" "$(out_value run-url)" \
  "F8 run-url"
assert_eq 421 "$(out_value run-number)" "F8 run-number"
assert_eq 1 "$(out_value run-attempt)" "F8 run-attempt"
assert_eq 16979550746 "$(out_value record-id)" "F8 record-id"
assert_eq 16977350605 "$(out_value reports-id)" "F8 reports-id"
assert_eq 16979550746,16977350605 "$(out_value artifact-ids)" "F8 artifact-ids"
assert_eq "actions/runs/49751464340
actions/runs/49751464340/artifacts?name=reports" "$(runs_calls)" "F8 call order"
assert_contains "$(<"$FAKE_CURL_HEADERS")" "Authorization: Bearer ghs_fake_token_for_tests_0123" \
  "F8 token in header"
assert_not_contains "$(<"$CALLS_LOG")" "$GH_TOKEN" "F8 token not in argv"
assert_not_contains "$OUT" "$GH_TOKEN" "F8 token not printed"
assert_eq 3 "$(grep -c -- '--connect-timeout 10 --max-time 30 ' "$CALLS_LOG")" "F8 curl timeouts"
teardown_case

# F9 a match whose run has no reports artifact: the record id only
push_case
route 200 "$LIST" artifacts.json '.artifacts |= .[:1] | .artifacts[].name = $rec'
route 200 "$RUNS/49751464340" run-lint-pr.json
route 200 "$RUNS/49751464340/artifacts?name=reports" run-lint-reports.json
export CALLER_WORKFLOW_REF=KayGHD/PenStock/.github/workflows/lint.yml@refs/heads/master
run_find
assert_eq 0 "$RC" "F9 exit"
assert_eq true "$(out_value match)" "F9 match"
assert_eq 1306 "$(out_value run-number)" "F9 run-number"
assert_eq 1 "$(out_value run-attempt)" "F9 run-attempt"
assert_eq 16979550746 "$(out_value record-id)" "F9 record-id"
assert_eq "" "$(out_value reports-id)" "F9 reports-id"
assert_eq 16979550746 "$(out_value artifact-ids)" "F9 artifact-ids"
teardown_case

# F10 more than five candidates: only the five newest runs are checked
push_case
route 200 "$LIST" artifacts.json '.artifacts[].name = $rec'
for id in 49751464340 49751797648 49747915600 49745064432 49743665030 49738562896; do
  route 200 "$RUNS/$id" run-push.json
done
run_find
assert_eq 0 "$RC" "F10 exit"
assert_eq R-reject "$(out_value reason)" "F10 reason"
assert_eq "actions/runs/49751797648
actions/runs/49751464340
actions/runs/49747915600
actions/runs/49745064432
actions/runs/49743665030" "$(runs_calls)" "F10 five newest"
assert_eq "6 .github/workflows/test.yml" "$(out_value reason-detail)" "F10 detail counts all records"
teardown_case

# F11 an expired record is never a candidate
push_case
route 200 "$LIST" artifacts.json \
  '.artifacts |= .[:1] | .artifacts[].name = $rec | .artifacts[0].expired = true'
run_find
assert_eq 0 "$RC" "F11 exit"
assert_eq R-none "$(out_value reason)" "F11 reason"
assert_eq "" "$(runs_calls)" "F11 no runs/ call"
teardown_case

# F12 a candidate whose run is gone (404) is passed over for an older valid one
push_case
route 200 "$LIST" artifacts.json '.artifacts |= [.[2], .[0]] | .artifacts[].name = $rec'
route 404 "$RUNS/49751464340" run-push.json
route 200 "$RUNS/49747915600" run-pr.json
route 200 "$RUNS/49747915600/artifacts?name=reports" run-pr-reports.json
run_find
assert_eq 0 "$RC" "F12 exit"
assert_eq true "$(out_value match)" "F12 match"
assert_eq 49747915600 "$(out_value run-id)" "F12 run-id"
assert_eq "actions/runs/49751464340
actions/runs/49747915600
actions/runs/49747915600/artifacts?name=reports" "$(runs_calls)" "F12 call order"
teardown_case

# F13 a record without a run id is never a candidate
push_case
route 200 "$LIST" artifacts.json \
  '.artifacts |= .[:1] | .artifacts[].name = $rec | .artifacts[0].workflow_run.id = null'
run_find
assert_eq 0 "$RC" "F13 exit"
assert_eq R-none "$(out_value reason)" "F13 reason"
assert_eq "" "$(runs_calls)" "F13 no runs/ call"
teardown_case

# R1 record writes the preimage find computed, the run identity as numbers and the reports id
baseline
run_find
export REPORTS_ID=123
rec_file=$(make_record)
[[ -s "$rec_file" ]] || fail "R1 no record file"
assert_eq "$(jq -S -c . "$RUNNER_TEMP/kayghd-tested/preimage.json")" \
  "$(jq -c .preimage "$rec_file")" "R1 preimage"
assert_eq "$GITHUB_SHA" "$(jq -r .commit "$rec_file")" "R1 commit"
assert_eq "number number" "$(jq -r '"\(.run_id|type) \(.run_attempt|type)"' "$rec_file")" "R1 types"
assert_eq "777 1" "$(jq -r '"\(.run_id) \(.run_attempt)"' "$rec_file")" "R1 run"
assert_eq '"123"' "$(jq -c .reports_artifact_id "$rec_file")" "R1 reports id"
unset REPORTS_ID
rec_file=$(make_record)
assert_eq '""' "$(jq -c .reports_artifact_id "$rec_file")" "R1 empty reports id"
teardown_case

# R2 SELECTION=partial records a partial preimage under a name of its own
baseline
run_find
make_record >/dev/null
full_name=$(out_value record-name)
rec_file=$(SELECTION=partial make_record)
assert_eq partial "$(jq -r .preimage.selection "$rec_file")" "R2 selection"
r2=$(out_value record-name)
[[ "$r2" =~ ^kayghd-tested-[0-9a-f]{64}$ ]] || fail "R2 record-name [$r2]"
[[ "$r2" != "$full_name" ]] || fail "R2 record-name equals the full one [$r2]"
teardown_case

# R3 any other SELECTION value records a full preimage
baseline
run_find
rec_file=$(SELECTION=bogus make_record)
assert_eq full "$(jq -r .preimage.selection "$rec_file")" "R3 selection"
teardown_case

# R4 SELECTION unset or empty: the record is full and named as `find` names it
baseline
k=$(record_name)
rec_file=$(make_record)
assert_eq "$k" "$(out_value record-name)" "R4 unset record-name"
assert_eq full "$(jq -r .preimage.selection "$rec_file")" "R4 unset selection"
rec_file=$(SELECTION='' make_record)
assert_eq "$k" "$(out_value record-name)" "R4 empty record-name"
assert_eq full "$(jq -r .preimage.selection "$rec_file")" "R4 empty selection"
teardown_case

# R5 a failed record outputs no record-name
baseline
: >"$GITHUB_OUTPUT"
WF_SHA='' run_capture bash "$SCRIPT" record
[[ "$RC" != 0 ]] || fail "R5 exit [$RC]"
assert_eq 0 "$(grep -c '^record-name=' "$GITHUB_OUTPUT")" "R5 no record-name"
assert_contains "$OUT" "skip-if-tested: cannot record: job.workflow_sha is empty" "R5 cause"
teardown_case

# matched_case: push_case whose `find` matches a pull_request run with a `reports` artifact
# (16977350605), and $RECORD, this job's record from `record` naming that reports id, built under
# $RECORD_SHA (a commit other than the push's, as the PR run's test merge commit is); $IN is the
# download directory, still empty.
RECORD_SHA=0123456789abcdef0123456789abcdef01234567
matched_case() {
  push_case
  route 200 "$LIST" artifacts.json '.artifacts |= .[:1] | .artifacts[].name = $rec'
  route 200 "$RUNS/49751464340" run-pr.json
  route 200 "$RUNS/49751464340/artifacts?name=reports" run-pr-reports.json
  RECORD=$(GITHUB_SHA=$RECORD_SHA REPORTS_ID=16977350605 make_record)
  IN="$RUNNER_TEMP/kayghd-tested/in"
  run_find
}

# put_record DIR [JQ_FILTER]: the record, through JQ_FILTER, downloaded as DIR/kayghd-tested.json.
put_record() {
  mkdir -p "$1"
  jq -c "${2:-.}" "$RECORD" >"$1/kayghd-tested.json"
}

# put_reports: a downloaded `reports` artifact of one file.
put_reports() {
  mkdir -p "$IN/reports"
  echo '{}' >"$IN/reports/coverage.json"
}

# D1 the download step failed: R-dl
matched_case
put_record "$IN/$REC"
put_reports
run_decide DOWNLOAD_OUTCOME=failure
assert_eq 0 "$RC" "D1 exit"
assert_eq false "$(out_value skip)" "D1 skip"
assert_eq "" "$(out_value reports-dir)" "D1 reports-dir"
assert_contains "$(summary)" "### Ran in full: the PR run's record or reports could not be downloaded (" \
  "D1 summary"
teardown_case

# D2 the record's preimage names another tree: R-mismatch
matched_case
put_record "$IN/$REC" '.preimage.tree = "0000000000000000000000000000000000000000"'
put_reports
run_decide
assert_eq false "$(out_value skip)" "D2 skip"
assert_contains "$(summary)" "### Ran in full: the PR run's record does not match this job's key (" \
  "D2 summary"
teardown_case

# D3 the record names a reports artifact that was not downloaded: R-reports
matched_case
put_record "$IN/$REC"
run_decide
assert_eq false "$(out_value skip)" "D3 skip"
assert_eq "### Ran in full: the PR run's \`reports\` artifact is missing." "$(summary)" "D3 summary"
teardown_case

# D4 a valid record with its reports, in both download layouts (D6): skip and re-publish
for layout in two one; do
  matched_case
  if [[ $layout == two ]]; then put_record "$IN/$REC"; else put_record "$IN"; fi
  put_reports
  run_decide
  assert_eq 0 "$RC" "D4 $layout exit"
  assert_eq true "$(out_value skip)" "D4 $layout skip"
  assert_eq "$IN/reports" "$(out_value reports-dir)" "D4 $layout reports-dir"
  [[ "$(out_value reports-dir)" == */in/reports ]] || fail "D4 $layout reports-dir suffix"
  sum=$(summary)
  tree=$(git rev-parse 'HEAD^{tree}')
  assert_contains "$sum" "### Skipped: this state passed on a pull request" "D4 $layout heading"
  assert_contains "$sum" "Tree \`${tree:0:12}\` (commit \`${GITHUB_SHA:0:12}\`)" "D4 $layout tree"
  assert_contains "$sum" \
    "[test #421](https://github.com/KayGHD/PenStock/actions/runs/49747915600)" "D4 $layout run"
  assert_eq "$RECORD_SHA" "$(jq -r .commit "$RECORD")" "D4 $layout record commit"
  [[ $RECORD_SHA != "$GITHUB_SHA" ]] || fail "D4 $layout record sha equals the push sha"
  assert_contains "$sum" "at test merge commit \`${RECORD_SHA:0:12}\`" "D4 $layout merge commit"
  assert_contains "$sum" "revision (\`${WF_SHA:0:12}\`), job \`python-test.yml:test\`" \
    "D4 $layout revision"
  assert_contains "$sum" "Its \`reports\` artifact was re-published." "D4 $layout re-published"
  assert_contains "$sum" "Set \`skip-if-tested: false\` to always run in full." "D4 $layout off"
  teardown_case
done

# D5 a valid record of a run that published no reports: skip, nothing to re-publish
matched_case
put_record "$IN" '.reports_artifact_id = ""'
run_decide
assert_eq true "$(out_value skip)" "D5 skip"
assert_eq "" "$(out_value reports-dir)" "D5 reports-dir"
assert_contains "$(summary)" "That run published no \`reports\` for this job." "D5 summary"
teardown_case

# D7 the find step failed on a default-branch push: R-api, step failed
push_case
: >"$GITHUB_OUTPUT"
run_decide FIND_OUTCOME=failure
assert_eq 0 "$RC" "D7 exit"
assert_eq false "$(out_value skip)" "D7 skip"
assert_eq "### Ran in full: the record lookup failed (step failed)." "$(summary)" "D7 summary"
teardown_case

# D7b the find step failed on a pull_request (no scope written): no skip, no summary
baseline
: >"$GITHUB_OUTPUT"
run_decide FIND_OUTCOME=failure
assert_eq 0 "$RC" "D7b exit"
assert_eq false "$(out_value skip)" "D7b skip"
assert_eq "" "$(summary)" "D7b summary"
teardown_case

# D8 two ids requested, only the reports found (extracted at the root): no record file, R-dl
matched_case
mkdir -p "$IN"
echo '{}' >"$IN/coverage.json"
run_decide
assert_eq false "$(out_value skip)" "D8 skip"
assert_contains "$(summary)" "could not be downloaded (record file absent)." "D8 summary"
teardown_case

# D9 a later attempt of the PR run exists: R-mismatch
matched_case
put_record "$IN/$REC"
put_reports
run_decide RUN_ATTEMPT=2
assert_eq false "$(out_value skip)" "D9 skip"
assert_contains "$(summary)" "does not match this job's key (a later attempt of the PR run)." \
  "D9 summary"
teardown_case

# D10 decide writes its outputs in one append
body=$(sed -n '/^decide() {/,/^}/p' "$SCRIPT")
[[ -n "$body" ]] || fail "D10 no decide function"
assert_eq 1 "$(grep -c 'GITHUB_OUTPUT' <<<"$body")" "D10 one GITHUB_OUTPUT write"

# D11 the record names another reports id than the run's newest one: R-reports, files or not
matched_case
put_record "$IN/$REC" '.reports_artifact_id = "111"'
put_reports
run_decide REPORTS_ID=222
assert_eq false "$(out_value skip)" "D11 skip"
assert_contains "$(summary)" "the PR run's \`reports\` artifact is missing." "D11 summary"
teardown_case

# D13 a record of a partial selection never skips, even when the preimage bytes agree
matched_case
put_record "$IN/$REC" '.preimage.selection = "partial"'
put_reports
pre="$RUNNER_TEMP/kayghd-tested/preimage.json"
jq -c '.selection = "partial"' "$pre" >"$pre.new" && mv "$pre.new" "$pre"
run_decide
assert_eq false "$(out_value skip)" "D13 skip"
assert_contains "$(summary)" "does not match this job's key (the PR run tested a partial selection)." \
  "D13 summary"
teardown_case

# D14 a record preimage without a selection reads as full
matched_case
put_record "$IN/$REC" 'del(.preimage.selection)'
put_reports
pre="$RUNNER_TEMP/kayghd-tested/preimage.json"
jq -c 'del(.selection)' "$pre" >"$pre.new" && mv "$pre.new" "$pre"
run_decide
assert_eq true "$(out_value skip)" "D14 skip"
teardown_case

finish

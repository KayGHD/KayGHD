#!/usr/bin/env bash
# skip-if-tested.sh: the routed fake curl contract and the script's cases.
# shellcheck disable=SC2016  # route's jq filters read $rec, bound by jq
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

FIXTURES="$TESTS_DIR/fixtures/skip-if-tested"
API=https://api.github.com/repos/KayGHD/PenStock/actions

# routed_sandbox: a sandbox whose fake curl serves one fixture route per entry of ROUTES.
routed_sandbox() {
  setup_sandbox
  export FAKE_API_DIR="$SANDBOX/api"
  export FAKE_CURL_HEADERS="$SANDBOX/headers.log"
  mkdir -p "$FAKE_API_DIR"
  cp "$FIXTURES"/*.json "$FAKE_API_DIR/"
  : >"$FAKE_CURL_HEADERS"
  printf '%s\n' "200 /repos/KayGHD/PenStock/actions/runs/49747915600 run-pr.json" \
    >"$FAKE_API_DIR/routes"
}

# C1 a routed 200 writes the fixture to -o and prints the status
routed_sandbox
code=$(curl -s -o "$SANDBOX/body.json" -w '%{http_code}' "$API/runs/49747915600")
assert_eq 200 "$code" "C1 status"
assert_eq "$(<"$FIXTURES/run-pr.json")" "$(<"$SANDBOX/body.json")" "C1 body"
teardown_sandbox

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
teardown_sandbox

# C3 FAKE_CURL_EXIT makes the fake exit with that code, after logging argv
routed_sandbox
export FAKE_CURL_EXIT=6
curl -s -o "$SANDBOX/body.json" "$API/runs/49747915600"
assert_eq 6 "$?" "C3 exit"
assert_contains "$(<"$CALLS_LOG")" "runs/49747915600" "C3 argv logged"
teardown_sandbox

# C4 an unrouted path fails with exit 3 and names the path
routed_sandbox
run_capture curl -s -o "$SANDBOX/body.json" "$API/runs/1"
assert_eq 3 "$RC" "C4 exit"
assert_contains "$OUT" "fake curl: no route /repos/KayGHD/PenStock/actions/runs/1" "C4 message"
teardown_sandbox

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

# out_value NAME: the value of the last NAME=... line of $GITHUB_OUTPUT.
out_value() {
  sed -n "s/^$1=//p" "$GITHUB_OUTPUT" | tail -n 1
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
teardown_sandbox

# K2 a push to a non-default branch
baseline
export GITHUB_EVENT_NAME=push GITHUB_REF=refs/heads/feature
run_find
assert_eq 0 "$RC" "K2 exit"
assert_eq false "$(out_value match)" "K2 match"
assert_eq "off-default" "$(out_value scope)" "K2 scope"
assert_not_contains "$(<"$CALLS_LOG")" "curl" "K2 no curl"
teardown_sandbox

# K3 the inputs in another key order give the same name
baseline
k1=$(record_name)
export TESTED_INPUTS='{"pytest-args":"-q","python-version":"3.12"}'
assert_eq "$k1" "$(record_name)" "K3 key order"
teardown_sandbox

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
teardown_sandbox

# K5 an empty workflow sha cannot be keyed
baseline
export WF_SHA=
run_find
assert_eq 0 "$RC" "K5 exit"
assert_eq "" "$(out_value record-name)" "K5 record-name"
assert_eq false "$(out_value match)" "K5 match"
assert_eq R-key "$(out_value reason)" "K5 reason"
assert_contains "$(out_value reason-detail)" "job.workflow_sha" "K5 detail"
teardown_sandbox
baseline
export WF_REPO=
run_find
assert_eq R-key "$(out_value reason)" "K5 repo reason"
assert_contains "$(out_value reason-detail)" "job.workflow_repository" "K5 repo detail"
teardown_sandbox

# K6 an input with quotes, spaces and an escaped newline hashes identically in any key order
baseline
export TESTED_INPUTS='{"pytest-args":"-k '\''a and b'\''\nline2","x":"1"}'
n1=$(record_name)
export TESTED_INPUTS='{"x":"1","pytest-args":"-k '\''a and b'\''\nline2"}'
n2=$(record_name)
[[ -n "$n1" ]] || fail "K6 empty name"
assert_eq "$n1" "$n2" "K6 order"
teardown_sandbox

# K7 a non-matrix job (null) and a matrix leg both key, to different names
baseline
export TESTED_MATRIX=null
n1=$(record_name)
export TESTED_MATRIX='{"python-version":"3.12"}'
n2=$(record_name)
[[ -n "$n1" && -n "$n2" ]] || fail "K7 empty name [$n1] [$n2]"
[[ "$n1" != "$n2" ]] || fail "K7 names equal"
teardown_sandbox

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
teardown_sandbox

# F1 (find part) push to the default branch with the input off: R-off, no API call
baseline
export GITHUB_EVENT_NAME=push GITHUB_REF=refs/heads/master SKIP_IF_TESTED=false
run_find
assert_eq 0 "$RC" "F1 exit"
assert_eq false "$(out_value match)" "F1 match"
assert_eq R-off "$(out_value reason)" "F1 reason"
assert_eq "" "$(out_value scope)" "F1 scope"
assert_not_contains "$(<"$CALLS_LOG")" "curl" "F1 no curl"
teardown_sandbox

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
  export FAKE_API_DIR="$SANDBOX/api" FAKE_CURL_HEADERS="$SANDBOX/headers.log"
  mkdir -p "$FAKE_API_DIR"
  : >"$FAKE_API_DIR/routes"
  : >"$FAKE_CURL_HEADERS"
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
teardown_sandbox

# F3 a curl failure: R-api with the curl exit status
push_case
export FAKE_CURL_EXIT=6
run_find
assert_eq 0 "$RC" "F3 exit"
assert_eq false "$(out_value match)" "F3 match"
assert_eq R-api "$(out_value reason)" "F3 reason"
assert_eq "curl exit 6" "$(out_value reason-detail)" "F3 detail"
teardown_sandbox

# F3b another non-2xx on the artifacts list: R-api with the HTTP code
push_case
route 500 "$LIST" artifacts.json '.artifacts[].name = $rec'
run_find
assert_eq R-api "$(out_value reason)" "F3b reason"
assert_eq "HTTP 500" "$(out_value reason-detail)" "F3b detail"
teardown_sandbox

# F4 no record of this name: R-none
push_case
route 200 "$LIST" run-lint-reports.json
run_find
assert_eq 0 "$RC" "F4 exit"
assert_eq false "$(out_value match)" "F4 match"
assert_eq R-none "$(out_value reason)" "F4 reason"
assert_eq "" "$(runs_calls)" "F4 no runs/ call"
teardown_sandbox

# F5 a fork record (head repository differs) is never a candidate
push_case
route 200 "$LIST" artifacts.json \
  '.artifacts |= .[:1] | .artifacts[].name = $rec
   | .artifacts[0].workflow_run.head_repository_id = .artifacts[0].workflow_run.repository_id + 1'
run_find
assert_eq 0 "$RC" "F5 exit"
assert_eq R-none "$(out_value reason)" "F5 reason"
assert_eq "" "$(runs_calls)" "F5 no runs/ call"
teardown_sandbox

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
teardown_sandbox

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
teardown_sandbox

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
assert_contains "$(<"$FAKE_CURL_HEADERS")" "Authorization: Bearer $GH_TOKEN" "F8 token in header"
assert_not_contains "$(<"$CALLS_LOG")" "$GH_TOKEN" "F8 token not in argv"
assert_not_contains "$OUT" "$GH_TOKEN" "F8 token not printed"
assert_eq 3 "$(grep -c -- '--connect-timeout 10 --max-time 30 ' "$CALLS_LOG")" "F8 curl timeouts"
teardown_sandbox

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
teardown_sandbox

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
teardown_sandbox

# F11 an expired record is never a candidate
push_case
route 200 "$LIST" artifacts.json \
  '.artifacts |= .[:1] | .artifacts[].name = $rec | .artifacts[0].expired = true'
run_find
assert_eq 0 "$RC" "F11 exit"
assert_eq R-none "$(out_value reason)" "F11 reason"
assert_eq "" "$(runs_calls)" "F11 no runs/ call"
teardown_sandbox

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
teardown_sandbox

# F13 a record without a run id is never a candidate
push_case
route 200 "$LIST" artifacts.json \
  '.artifacts |= .[:1] | .artifacts[].name = $rec | .artifacts[0].workflow_run.id = null'
run_find
assert_eq 0 "$RC" "F13 exit"
assert_eq R-none "$(out_value reason)" "F13 reason"
assert_eq "" "$(runs_calls)" "F13 no runs/ call"
teardown_sandbox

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
teardown_sandbox

finish

#!/usr/bin/env bash
# skip-if-tested.sh: the routed fake curl contract and the script's cases.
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
assert_contains "$(<"$RUNNER_TEMP/kayghd-tested/preimage.json")" '"suite":"full"' "K1 preimage"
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

finish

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

finish

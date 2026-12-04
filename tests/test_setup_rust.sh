#!/usr/bin/env bash
# setup-rust.sh: refusals, the channel warning and the GitHub-hosted path.
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SCRIPT="$REPO_DIR/.github/scripts/setup-rust.sh"

# baseline: a hosted Linux runner and an exact-channel toolchain file in the cwd.
baseline() {
  setup_sandbox
  export RUNNER_OS=Linux
  export RUNNER_ENVIRONMENT=github-hosted
  unset CARGO_DEBUG RUNNER_TOOL_CACHE
  printf '[toolchain]\nchannel = "1.100.1"\n' >rust-toolchain.toml
}

run_setup() {
  run_capture bash "$SCRIPT"
}

# S1 no toml
baseline
rm rust-toolchain.toml
run_setup
assert_eq 1 "$RC" "S1 exit"
assert_contains "$OUT" "::error::no rust-toolchain.toml at the repository root" "S1 message"
assert_eq "" "$(<"$GITHUB_ENV")" "S1 GITHUB_ENV empty"
assert_not_contains "$(<"$CALLS_LOG")" "rustup" "S1 rustup never called"
teardown_sandbox

# S2 legacy file only
baseline
rm rust-toolchain.toml
echo 1.100.1 >rust-toolchain
run_setup
assert_eq 1 "$RC" "S2 exit"
assert_contains "$OUT" "rename rust-toolchain to rust-toolchain.toml" "S2 message"
teardown_sandbox

# S2b legacy file beside a valid toml: the legacy file is checked first
baseline
echo 1.100.1 >rust-toolchain
run_setup
assert_eq 1 "$RC" "S2b exit"
assert_contains "$OUT" "rename rust-toolchain to rust-toolchain.toml" "S2b message"
teardown_sandbox

# S3 floating channel
baseline
printf '[toolchain]\nchannel = "stable"\n' >rust-toolchain.toml
run_setup
assert_eq 0 "$RC" "S3 exit"
assert_contains "$OUT" "::warning::rust-toolchain.toml channel 'stable' is not an exact version" "S3 warning"
teardown_sandbox

# S3b exact channel with a trailing comment
baseline
printf '[toolchain]\nchannel = "1.100.1" # pinned\n' >rust-toolchain.toml
run_setup
assert_eq 0 "$RC" "S3b exit"
assert_not_contains "$OUT" "::warning::" "S3b no warning"
teardown_sandbox

# S3c a suffixed channel is not exact (pins the regex anchors)
baseline
printf '[toolchain]\nchannel = "1.100.1-beta"\n' >rust-toolchain.toml
run_setup
assert_eq 0 "$RC" "S3c exit"
assert_contains "$OUT" "::warning::rust-toolchain.toml channel '1.100.1-beta' is not an exact version" "S3c warning"
teardown_sandbox

# S4 bad cargo-debug
baseline
CARGO_DEBUG=3 run_setup
assert_eq 1 "$RC" "S4 exit"
assert_contains "$OUT" "is not a cargo profile debug value" "S4 message"
assert_not_contains "$(<"$CALLS_LOG")" "rustup" "S4 rustup never called"
teardown_sandbox

# S4b cargo-debug set but empty means 0
baseline
CARGO_DEBUG='' run_setup
assert_eq 0 "$RC" "S4b exit"
assert_contains "$(<"$GITHUB_ENV")" "CARGO_PROFILE_DEV_DEBUG=0" "S4b dev debug"
assert_contains "$(<"$GITHUB_ENV")" "CARGO_PROFILE_TEST_DEBUG=0" "S4b test debug"
teardown_sandbox

# S4c a named debug value passes through
baseline
CARGO_DEBUG=line-tables-only run_setup
assert_eq 0 "$RC" "S4c exit"
assert_contains "$(<"$GITHUB_ENV")" "CARGO_PROFILE_TEST_DEBUG=line-tables-only" "S4c test debug"
teardown_sandbox

# S5 non-Linux, then non-x86_64
baseline
RUNNER_OS=macOS run_setup
assert_eq 1 "$RC" "S5 macOS exit"
assert_contains "$OUT" "Linux x86_64 runners only" "S5 macOS message"
teardown_sandbox
baseline
FAKE_UNAME_M=aarch64 run_setup
assert_eq 1 "$RC" "S5 aarch64 exit"
assert_contains "$OUT" "Linux x86_64 runners only" "S5 aarch64 message"
teardown_sandbox

# S7 self-hosted without an absolute tool cache
baseline
RUNNER_ENVIRONMENT=self-hosted run_setup
assert_eq 1 "$RC" "S7 unset exit"
assert_contains "$OUT" "RUNNER_TOOL_CACHE is unset" "S7 unset message"
assert_eq "" "$(<"$GITHUB_ENV")" "S7 unset GITHUB_ENV empty"
teardown_sandbox
baseline
RUNNER_ENVIRONMENT=self-hosted RUNNER_TOOL_CACHE=relative/tc run_setup
assert_eq 1 "$RC" "S7 relative exit"
assert_contains "$OUT" "RUNNER_TOOL_CACHE is unset" "S7 relative message"
assert_eq "" "$(<"$GITHUB_ENV")" "S7 relative GITHUB_ENV empty"
teardown_sandbox

# S8 hosted baseline
baseline
run_setup
assert_eq 0 "$RC" "S8 exit"
ENV_TEXT=$(<"$GITHUB_ENV")
assert_contains "$ENV_TEXT" "CARGO_INCREMENTAL=0" "S8 incremental"
assert_contains "$ENV_TEXT" "CARGO_TERM_COLOR=always" "S8 color"
assert_contains "$ENV_TEXT" "CARGO_PROFILE_DEV_DEBUG=0" "S8 dev debug"
assert_contains "$ENV_TEXT" "CARGO_PROFILE_TEST_DEBUG=0" "S8 test debug"
assert_not_contains "$ENV_TEXT" "RUSTUP_HOME=" "S8 no RUSTUP_HOME in env file"
assert_not_contains "$ENV_TEXT" "CARGO_HOME=" "S8 no CARGO_HOME in env file"
assert_eq "" "$(<"$GITHUB_PATH")" "S8 GITHUB_PATH empty"
CALLS=$(<"$CALLS_LOG")
if ! grep -qxF "rustup toolchain install" <<<"$CALLS"; then
  fail "S8 toolchain install not called exactly: [$CALLS]"
fi
assert_not_contains "$CALLS" "toolchain list" "S8 no toolchain list"
assert_not_contains "$CALLS" "toolchain uninstall" "S8 no prune"
assert_contains "$OUT" "RUSTUP_HOME=" "S8 RUSTUP_HOME logged"
assert_contains "$OUT" "release: 1.100.1" "S8 rustc -Vv logged"
teardown_sandbox

# S8b hosted image without rustup on PATH
baseline
mkdir "$SANDBOX/bin"
cp "$TESTS_DIR"/fakebin/* "$SANDBOX/bin/"
rm "$SANDBOX/bin/rustup"
export PATH="$SANDBOX/bin:/usr/bin:/bin"
if command -v rustup >/dev/null 2>&1; then
  fail "S8b precondition: rustup resolves on PATH"
else
  run_setup
  assert_eq 1 "$RC" "S8b exit"
  assert_contains "$OUT" "::error::rustup is not on PATH on this GitHub-hosted image" "S8b message"
  assert_eq "" "$(<"$GITHUB_ENV")" "S8b GITHUB_ENV empty"
fi
teardown_sandbox

# S9 unknown runner environment
baseline
RUNNER_ENVIRONMENT=x run_setup
assert_eq 1 "$RC" "S9 exit"
assert_contains "$OUT" "RUNNER_ENVIRONMENT 'x' is neither github-hosted nor self-hosted" "S9 message"
teardown_sandbox

finish

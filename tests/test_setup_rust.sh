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

# self-hosted baseline: its own tool cache under the sandbox; rustup_present drops the fake
# rustup where the pinned install would have put it.
selfhosted() {
  baseline
  export RUNNER_ENVIRONMENT=self-hosted
  export RUNNER_TOOL_CACHE="$SANDBOX/tc"
}

rustup_present() {
  mkdir -p "$SANDBOX/tc/rust/cargo/bin"
  cp "$TESTS_DIR/fakebin/rustup" "$SANDBOX/tc/rust/cargo/bin/rustup"
}

PINNED_URL=https://static.rust-lang.org/rustup/archive/1.29.3/x86_64-unknown-linux-gnu/rustup-init

# S6 self-hosted, rustup present
selfhosted
rustup_present
run_setup
assert_eq 0 "$RC" "S6 exit"
ENV_TEXT=$(<"$GITHUB_ENV")
assert_contains "$ENV_TEXT" "RUSTUP_HOME=$SANDBOX/tc/rust/rustup" "S6 RUSTUP_HOME in env file"
assert_contains "$ENV_TEXT" "CARGO_HOME=$SANDBOX/tc/rust/cargo" "S6 CARGO_HOME in env file"
assert_contains "$ENV_TEXT" "CARGO_PROFILE_DEV_DEBUG=0" "S6 dev debug"
assert_contains "$ENV_TEXT" "CARGO_PROFILE_TEST_DEBUG=0" "S6 test debug"
assert_contains "$ENV_TEXT" "CARGO_INCREMENTAL=0" "S6 incremental"
assert_eq "$SANDBOX/tc/rust/cargo/bin" "$(<"$GITHUB_PATH")" "S6 GITHUB_PATH"
assert_contains "$OUT" "rustup present: 1.29.3" "S6 present line"
assert_contains "$OUT" "RUSTUP_HOME=$SANDBOX/tc/rust/rustup" "S6 RUSTUP_HOME logged"
CALLS=$(<"$CALLS_LOG")
install_line=$(grep -nxF "rustup toolchain install" <<<"$CALLS" | head -n1 | cut -d: -f1)
list_line=$(grep -nxF "rustup toolchain list" <<<"$CALLS" | head -n1 | cut -d: -f1)
if [[ -z "$install_line" || -z "$list_line" || "$install_line" -ge "$list_line" ]]; then
  fail "S6 install before list: install=[$install_line] list=[$list_line] in [$CALLS]"
fi
assert_not_contains "$CALLS" "curl" "S6 no download"
assert_not_contains "$CALLS" "toolchain uninstall" "S6 nothing pruned"
teardown_sandbox

# S10 no rustup in the tool cache: the download is hash-checked and the stub never runs
selfhosted
run_setup
assert_eq 1 "$RC" "S10 exit"
assert_contains "$(<"$CALLS_LOG")" "curl" "S10 curl called"
assert_contains "$(<"$CALLS_LOG")" "$PINNED_URL" "S10 pinned URL"
assert_contains "$OUT" "FAILED" "S10 failure came from sha256sum"
if [[ -e "$SANDBOX/tc/rust/cargo/bin/rustup" ]]; then
  fail "S10 the downloaded stub ran despite the hash mismatch"
fi
assert_not_contains "$(<"$GITHUB_ENV")" "CARGO_PROFILE_" "S10 no CARGO_PROFILE_ line"
teardown_sandbox

# S11 pin bump: another rustup version clears the home and downloads the pinned one
selfhosted
rustup_present
mkdir -p "$SANDBOX/tc/rust/cargo/registry"
touch "$SANDBOX/tc/rust/cargo/registry/marker"
FAKE_RUSTUP_VERSION=1.28.0 run_setup
assert_eq 1 "$RC" "S11 exit"
if [[ -e "$SANDBOX/tc/rust/cargo/registry/marker" ]]; then
  fail "S11 the old home was not removed"
fi
assert_contains "$(<"$CALLS_LOG")" "$PINNED_URL" "S11 pinned URL"
assert_not_contains "$OUT" "rustup present" "S11 not reported present"
teardown_sandbox

# S11b a cached rustup that cannot report its version counts as absent
selfhosted
mkdir -p "$SANDBOX/tc/rust/cargo/bin" "$SANDBOX/tc/rust/cargo/registry"
printf '#!/bin/sh\nexit 1\n' >"$SANDBOX/tc/rust/cargo/bin/rustup"
chmod +x "$SANDBOX/tc/rust/cargo/bin/rustup"
touch "$SANDBOX/tc/rust/cargo/registry/marker"
run_setup
assert_eq 1 "$RC" "S11b exit"
if [[ -e "$SANDBOX/tc/rust/cargo/registry/marker" ]]; then
  fail "S11b the old home was not removed"
fi
assert_contains "$(<"$CALLS_LOG")" "$PINNED_URL" "S11b pinned URL"
assert_contains "$OUT" "FAILED" "S11b failure came from sha256sum"
teardown_sandbox

# S12 prune: every toolchain but the active one goes
selfhosted
rustup_present
FAKE_TOOLCHAINS=$'1.100.1-x86_64-unknown-linux-gnu\nstale-old' run_setup
assert_eq 0 "$RC" "S12 exit"
CALLS=$(<"$CALLS_LOG")
if ! grep -qxF "rustup toolchain uninstall stale-old" <<<"$CALLS"; then
  fail "S12 stale-old not uninstalled: [$CALLS]"
fi
assert_not_contains "$CALLS" "uninstall 1.100.1" "S12 active kept"
teardown_sandbox

# S12b the list marks the active line; only the name column is compared
selfhosted
rustup_present
FAKE_TOOLCHAINS=$'1.100.1-x86_64-unknown-linux-gnu (active, default)\nstale-old' run_setup
assert_eq 0 "$RC" "S12b exit"
CALLS=$(<"$CALLS_LOG")
if ! grep -qxF "rustup toolchain uninstall stale-old" <<<"$CALLS"; then
  fail "S12b stale-old not uninstalled: [$CALLS]"
fi
assert_not_contains "$CALLS" "uninstall 1.100.1" "S12b active kept"
teardown_sandbox

finish

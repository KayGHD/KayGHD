#!/usr/bin/env bash
# cargo-each.sh: one cargo subcommand per manifest, rust-cache workspaces, list refusals.
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SCRIPT="$REPO_DIR/.github/scripts/cargo-each.sh"

# mk_manifests PATH...: a fixture Cargo.toml at each path under the sandbox cwd.
mk_manifests() {
  local p
  for p in "$@"; do
    mkdir -p "$(dirname "$p")"
    : >"$p"
  done
}

# C1 per manifest
setup_sandbox
mk_manifests a/Cargo.toml b/Cargo.toml
MANIFESTS=$' a/Cargo.toml\n\nb/Cargo.toml ' run_capture bash "$SCRIPT" clippy --locked --all-targets -- -D warnings
assert_eq 0 "$RC" "C1 exit"
assert_eq "cargo clippy --manifest-path a/Cargo.toml --locked --all-targets -- -D warnings
cargo clippy --manifest-path b/Cargo.toml --locked --all-targets -- -D warnings" "$(<"$CALLS_LOG")" "C1 cargo log"
assert_contains "$OUT" "::group::cargo clippy a/Cargo.toml" "C1 group a"
assert_contains "$OUT" "::group::cargo clippy b/Cargo.toml" "C1 group b"
assert_eq 2 "$(grep -c '^::endgroup::$' <<<"$OUT")" "C1 endgroup count"
teardown_sandbox

# C2 stop at first failure
setup_sandbox
mk_manifests a/Cargo.toml b/Cargo.toml
export FAKE_CARGO_FAIL_MANIFEST=a/Cargo.toml FAKE_CARGO_FAIL_RC=7
MANIFESTS=$' a/Cargo.toml\n\nb/Cargo.toml ' run_capture bash "$SCRIPT" clippy --locked --all-targets -- -D warnings
assert_eq 7 "$RC" "C2 exit"
assert_not_contains "$(<"$CALLS_LOG")" "b/Cargo.toml" "C2 b never run"
teardown_sandbox

# C3a empty list
setup_sandbox
MANIFESTS=$'  \n ' run_capture bash "$SCRIPT" fmt --check
assert_eq 1 "$RC" "C3a exit"
assert_contains "$OUT" "::error::no Cargo manifests given" "C3a message"
teardown_sandbox

# C3b missing manifest
setup_sandbox
MANIFESTS=missing/Cargo.toml run_capture bash "$SCRIPT" fmt --check
assert_eq 1 "$RC" "C3b exit"
assert_contains "$OUT" "manifest 'missing/Cargo.toml' does not exist" "C3b message"
teardown_sandbox

# C3c not a Cargo.toml (the basename check runs before the existence check)
setup_sandbox
MANIFESTS=a/Cargo.lock run_capture bash "$SCRIPT" fmt --check
assert_eq 1 "$RC" "C3c exit"
assert_contains "$OUT" "manifest 'a/Cargo.lock' is not a Cargo.toml" "C3c message"
teardown_sandbox

# C3d the whole list is validated before any cargo run
setup_sandbox
mk_manifests a/Cargo.toml
MANIFESTS=$'a/Cargo.toml\nmissing/Cargo.toml' run_capture bash "$SCRIPT" fmt --check
assert_eq 1 "$RC" "C3d exit"
assert_eq "" "$(<"$CALLS_LOG")" "C3d cargo never called"
teardown_sandbox

# C3e no subcommand
setup_sandbox
mk_manifests a/Cargo.toml
MANIFESTS=a/Cargo.toml run_capture bash "$SCRIPT"
assert_eq 1 "$RC" "C3e exit"
assert_contains "$OUT" "usage: cargo-each.sh" "C3e usage"
assert_eq "" "$(<"$CALLS_LOG")" "C3e cargo never called"
teardown_sandbox

# C4 cache workspaces: two manifests share one workspace, one has its own
setup_sandbox
mk_manifests a/Cargo.toml b/Cargo.toml c/Cargo.toml
printf 'a' >b/.fake-ws-root
OUT=$(MANIFESTS=$'a/Cargo.toml\nb/Cargo.toml\nc/Cargo.toml' bash "$SCRIPT" --rust-cache-workspaces 2>/dev/null)
RC=$?
assert_eq 0 "$RC" "C4 exit"
assert_eq "workspaces<<EOF
a -> target
c -> target
EOF" "$OUT" "C4 stdout"
teardown_sandbox

# C4b the same manifest listed twice yields one workspace line
setup_sandbox
mk_manifests a/Cargo.toml
OUT=$(MANIFESTS=$'a/Cargo.toml\na/Cargo.toml' bash "$SCRIPT" --rust-cache-workspaces 2>/dev/null)
RC=$?
assert_eq 0 "$RC" "C4b exit"
assert_eq 1 "$(grep -c '^a -> target$' <<<"$OUT")" "C4b one workspace line"
teardown_sandbox

finish

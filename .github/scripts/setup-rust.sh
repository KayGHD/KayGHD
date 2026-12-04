#!/usr/bin/env bash
# setup-rust.sh: make the caller's pinned Rust toolchain the active one for the rest of the
# job. Run from the caller's repository root, no arguments. Reads RUNNER_OS,
# RUNNER_ENVIRONMENT, RUNNER_TOOL_CACHE, RUNNER_TEMP, GITHUB_ENV, GITHUB_PATH and
# CARGO_DEBUG (empty or unset means 0). Every refusal is an ::error:: line and exit 1,
# before any write.
set -euo pipefail

# A bump changes both lines in one reviewed commit; copy the value from the matching
# rustup-init .sha256 file.
# shellcheck disable=SC2034  # used by the self-hosted install
RUSTUP_VERSION=1.29.3
# shellcheck disable=SC2034  # used by the self-hosted install
RUSTUP_INIT_SHA256=b1c8cb14e30889e7e2999e6b69e62d9e9b9ffc0f4df8180564d306d9680e6c55
# shellcheck disable=SC2034  # used by the self-hosted install
TARGET=x86_64-unknown-linux-gnu

die() {
  echo "::error::$*"
  exit 1
}

# platform
arch=$(uname -m)
if [[ "${RUNNER_OS:-}" != "Linux" || "$arch" != "x86_64" ]]; then
  die "setup-rust supports Linux x86_64 runners only; got ${RUNNER_OS:-unset}/$arch"
fi

# cargo-debug
CARGO_DEBUG=${CARGO_DEBUG:-0}
case "$CARGO_DEBUG" in
  0 | 1 | 2 | true | false | none | line-directives-only | line-tables-only | limited | full) ;;
  *)
    die "cargo-debug '$CARGO_DEBUG' is not a cargo profile debug value: use one of 0 1 2 true false none line-directives-only line-tables-only limited full"
    ;;
esac

# toolchain file: a legacy file wins over the toml in rustup, so refuse it first
if [[ -e rust-toolchain ]]; then
  die "rename rust-toolchain to rust-toolchain.toml"
fi
if [[ ! -f rust-toolchain.toml ]]; then
  die "no rust-toolchain.toml at the repository root: commit one with an exact channel, e.g. [toolchain] channel = \"1.100.1\""
fi
channel=$(sed -n 's/^channel *= *"\([^"]*\)".*/\1/p' rust-toolchain.toml)
if [[ ! "$channel" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
  echo "::warning::rust-toolchain.toml channel '$channel' is not an exact version; the toolchain can change without a commit"
fi

# runner environment
case "${RUNNER_ENVIRONMENT:-}" in
  self-hosted)
    if [[ -z "${RUNNER_TOOL_CACHE:-}" || "$RUNNER_TOOL_CACHE" != /* ]]; then
      die "RUNNER_TOOL_CACHE is unset: setup-rust keeps the toolchain under the runner's own tool cache"
    fi
    ;;
  github-hosted)
    command -v rustup >/dev/null 2>&1 || die "rustup is not on PATH on this GitHub-hosted image"
    ;;
  *)
    die "RUNNER_ENVIRONMENT '${RUNNER_ENVIRONMENT:-}' is neither github-hosted nor self-hosted"
    ;;
esac

# install what the toolchain file names
rustup toolchain install

# log what is active
echo "RUSTUP_HOME=$(rustup show home)"
rustup --version
rustc -Vv
cargo -V

# build environment for the rest of the job
{
  echo "CARGO_INCREMENTAL=0"
  echo "CARGO_TERM_COLOR=always"
  echo "CARGO_PROFILE_DEV_DEBUG=$CARGO_DEBUG"
  echo "CARGO_PROFILE_TEST_DEBUG=$CARGO_DEBUG"
} >>"$GITHUB_ENV"

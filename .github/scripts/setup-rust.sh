#!/usr/bin/env bash
# setup-rust.sh: make the caller's pinned Rust toolchain the active one for the rest of the
# job. Run from the caller's repository root, no arguments. Reads RUNNER_OS,
# RUNNER_ENVIRONMENT, RUNNER_TOOL_CACHE, RUNNER_TEMP, GITHUB_ENV, GITHUB_PATH and
# CARGO_DEBUG (empty or unset means 0). Every refusal is an ::error:: line and exit 1,
# before any write.
set -euo pipefail

# A bump changes both lines in one reviewed commit; copy the value from the matching
# rustup-init .sha256 file.
RUSTUP_VERSION=1.29.3
RUSTUP_INIT_SHA256=b1c8cb14e30889e7e2999e6b69e62d9e9b9ffc0f4df8180564d306d9680e6c55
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
    # one home per runner: a runner runs one job at a time, so each home has one writer
    base="$RUNNER_TOOL_CACHE/rust"
    export RUSTUP_HOME="$base/rustup"
    export CARGO_HOME="$base/cargo"
    {
      echo "RUSTUP_HOME=$RUSTUP_HOME"
      echo "CARGO_HOME=$CARGO_HOME"
    } >>"$GITHUB_ENV"
    echo "$CARGO_HOME/bin" >>"$GITHUB_PATH"
    export PATH="$CARGO_HOME/bin:$PATH"
    present=""
    if [[ -x "$CARGO_HOME/bin/rustup" ]]; then
      present=$("$CARGO_HOME/bin/rustup" --version 2>/dev/null | cut -d' ' -f2) || present=""
    fi
    if [[ "$present" == "$RUSTUP_VERSION" ]]; then
      echo "rustup present: $present"
    else
      # absent, or another version after a pin bump: rustup-init refuses an existing
      # install, so start from an empty base
      rm -rf "$base"
      curl -fsSL --retry 3 -o "$RUNNER_TEMP/rustup-init" \
        "https://static.rust-lang.org/rustup/archive/$RUSTUP_VERSION/$TARGET/rustup-init"
      echo "$RUSTUP_INIT_SHA256  $RUNNER_TEMP/rustup-init" | sha256sum -c -
      chmod +x "$RUNNER_TEMP/rustup-init"
      # A Rust elsewhere on PATH is expected: $CARGO_HOME/bin comes first for this and every later step.
      RUSTUP_INIT_SKIP_PATH_CHECK=yes "$RUNNER_TEMP/rustup-init" -y --no-modify-path --default-toolchain none --profile minimal
      # the pinned rustup never replaces itself
      rustup set auto-self-update disable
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

# self-hosted: keep one toolchain per runner home. The grep may select nothing (only the
# active toolchain exists) and exit 1, which pipefail must not turn into a failure.
if [[ "$RUNNER_ENVIRONMENT" == self-hosted ]]; then
  active=$(rustup show active-toolchain | cut -d' ' -f1)
  rustup toolchain list | cut -d' ' -f1 | { grep -vxF "$active" || true; } |
    xargs -r -n1 rustup toolchain uninstall
fi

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

#!/usr/bin/env bash
# Appends the maturin PEP 517 build environment to $GITHUB_ENV for the later steps.
#
#   maturin-env.sh
#
# Reads GITHUB_ENV (required, non-empty); takes no arguments; prints nothing on success.
# Writes two lines, in this order:
#   MATURIN_PEP517_ARGS=--locked   reaches cargo through the PEP 517 build hook
#   MATURIN_NO_INSTALL_RUST=1      makes the hook fail instead of installing an unpinned
#                                  Rust when cargo is not on PATH
# Refuses, writing nothing, on any argument or an unset or empty GITHUB_ENV.
set -euo pipefail

die() {
  echo "::error::$1"
  exit 1
}

(($# == 0)) || die "usage: maturin-env.sh"
[[ -n "${GITHUB_ENV:-}" ]] || die "GITHUB_ENV is not set"

{
  echo "MATURIN_PEP517_ARGS=--locked"
  echo "MATURIN_NO_INSTALL_RUST=1"
} >>"$GITHUB_ENV"

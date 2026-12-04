#!/usr/bin/env bash
# Runs one cargo subcommand once per manifest, or prints rust-cache's `workspaces` input.
#
# Input: MANIFESTS, newline-separated Cargo.toml paths relative to the working directory
# (whitespace trimmed, blank lines skipped).
#   cargo-each.sh <subcommand> [args...]
#       per manifest: cargo <subcommand> --manifest-path <m> [args...], inside a log group;
#       stops at the first failure with its exit code.
#   cargo-each.sh --rust-cache-workspaces
#       prints `workspaces<<EOF`, one `<workspace root> -> <target dir>` line per distinct
#       workspace (both relative, in order of first appearance), then `EOF`.
# The whole list is validated before any cargo run. No --workspace is ever added.
set -euo pipefail

die() {
  echo "::error::$1"
  exit 1
}

manifests=()
while IFS= read -r line; do
  line=${line#"${line%%[![:space:]]*}"}
  line=${line%"${line##*[![:space:]]}"}
  if [[ -n "$line" ]]; then manifests+=("$line"); fi
done <<<"${MANIFESTS:-}"

((${#manifests[@]} > 0)) || die "no Cargo manifests given"
for m in "${manifests[@]}"; do
  [[ "$(basename "$m")" == "Cargo.toml" ]] || die "manifest '$m' is not a Cargo.toml"
  [[ -f "$m" ]] || die "manifest '$m' does not exist"
done
(($# > 0)) || die "usage: cargo-each.sh <subcommand> [args...] | --rust-cache-workspaces"

if [[ "$1" == "--rust-cache-workspaces" ]]; then
  declare -A seen=()
  lines=()
  for m in "${manifests[@]}"; do
    line=$(cargo metadata --format-version 1 --no-deps --manifest-path "$m" |
      jq -r --arg pwd "$PWD" '
        .workspace_root as $ws
        | ($ws | if . == $pwd then "." else ltrimstr($pwd + "/") end) as $root
        | (.target_directory | ltrimstr($ws + "/")) as $target
        | "\($root) -> \($target)"')
    if [[ -z "${seen[$line]:-}" ]]; then
      seen[$line]=1
      lines+=("$line")
    fi
  done
  echo "workspaces<<EOF"
  printf '%s\n' "${lines[@]}"
  echo "EOF"
  exit 0
fi

sub=$1
shift
for m in "${manifests[@]}"; do
  echo "::group::cargo $sub $m"
  rc=0
  cargo "$sub" --manifest-path "$m" "$@" || rc=$?
  echo "::endgroup::"
  ((rc == 0)) || exit "$rc"
done

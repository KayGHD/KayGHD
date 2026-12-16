#!/usr/bin/env bash
# Looks up, decides and records the tested state of a job, so a post-merge run can skip a job
# whose exact tree already passed on a pull request.
#
#   skip-if-tested.sh find
#
# find: computes the tested-state key (the sha256 of a compact, key-sorted JSON preimage of the
# tree, the shared workflow's repository and sha, the job, its inputs and its matrix leg) and
# the record name kayghd-tested-<64 hex>, writes the preimage to
# $RUNNER_TEMP/kayghd-tested/preimage.json, and appends step outputs (name=value) to
# $GITHUB_OUTPUT. A run that is not a push to the default branch, or whose input is off, never
# calls the API. Every handled outcome exits 0; a non-match sets match=false and a reason code.
#
# Environment: SKIP_IF_TESTED, TESTED_JOB, TESTED_INPUTS, TESTED_MATRIX, WF_REPO, WF_SHA,
# DEFAULT_BRANCH, plus the runner's GITHUB_EVENT_NAME, GITHUB_REF, RUNNER_TEMP, GITHUB_OUTPUT.
# The token never appears here outside an API request header and is never printed.
set -uo pipefail

SCRATCH_NAME=kayghd-tested

# out NAME VALUE: appends one step output.
out() {
  printf '%s=%s\n' "$1" "$2" >>"$GITHUB_OUTPUT"
}

# no_match REASON DETAIL: the outputs of a lookup that cannot match.
no_match() {
  out match false
  out reason "$1"
  out reason-detail "$2"
}

# missing_tool: prints the first of the required tools that is not on PATH.
missing_tool() {
  local tool
  for tool in curl jq git sha256sum; do
    command -v "$tool" >/dev/null 2>&1 || {
      printf '%s' "$tool"
      return 0
    }
  done
  return 1
}

# preimage: sets $PREIMAGE to the compact, key-sorted preimage JSON of this job's tested state
# (no trailing newline). On failure returns 1 with the cause in $PREIMAGE_ERROR. It is called
# without a subshell so both variables reach the caller.
preimage() {
  PREIMAGE=""
  PREIMAGE_ERROR=""
  local tree
  if [[ -z "${WF_SHA:-}" ]]; then
    PREIMAGE_ERROR="job.workflow_sha is empty"
    return 1
  fi
  if [[ -z "${WF_REPO:-}" ]]; then
    PREIMAGE_ERROR="job.workflow_repository is empty"
    return 1
  fi
  tree=$(git rev-parse 'HEAD^{tree}' 2>/dev/null) || {
    PREIMAGE_ERROR="git rev-parse HEAD^{tree} failed"
    return 1
  }
  PREIMAGE=$(jq -S -c -n \
    --arg tree "$tree" --arg repo "$WF_REPO" --arg sha "$WF_SHA" --arg job "${TESTED_JOB:-}" \
    --argjson inputs "${TESTED_INPUTS:-}" --argjson matrix "${TESTED_MATRIX:-}" \
    '{v: 1, suite: "full", tree: $tree, workflow_repository: $repo, workflow_sha: $sha,
      job: $job, inputs: $inputs, matrix: $matrix}' 2>/dev/null) || {
    PREIMAGE_ERROR="TESTED_INPUTS or TESTED_MATRIX is not JSON"
    return 1
  }
}

# record_name_of PREIMAGE: the record name for a preimage.
record_name_of() {
  local digest
  digest=$(printf '%s' "$1" | sha256sum) || return 1
  printf 'kayghd-tested-%s' "${digest%% *}"
}

find_record() {
  local tool name dir
  if tool=$(missing_tool); then
    out record-name ""
    no_match R-tool "$tool"
    return 0
  fi
  if ! preimage; then
    out record-name ""
    no_match R-key "$PREIMAGE_ERROR"
    return 0
  fi
  name=$(record_name_of "$PREIMAGE") || {
    out record-name ""
    no_match R-tool sha256sum
    return 0
  }
  dir="$RUNNER_TEMP/$SCRATCH_NAME"
  mkdir -p "$dir"
  printf '%s' "$PREIMAGE" >"$dir/preimage.json"
  out record-name "$name"

  if [[ "${GITHUB_EVENT_NAME:-}" != push || "${GITHUB_REF:-}" != "refs/heads/${DEFAULT_BRANCH:-}" ]]; then
    echo "skip-if-tested: not a push to the default branch, no lookup."
    out match false
    out scope off-default
    return 0
  fi
  if [[ "${SKIP_IF_TESTED:-}" != true ]]; then
    no_match R-off ""
    return 0
  fi
}

case "${1:-}" in
  find) find_record ;;
  *)
    echo "usage: skip-if-tested.sh find" >&2
    exit 2
    ;;
esac

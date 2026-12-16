#!/usr/bin/env bash
# Looks up, decides and records the tested state of a job, so a post-merge run can skip a job
# whose exact tree already passed on a pull request.
#
#   skip-if-tested.sh find
#   skip-if-tested.sh record
#
# find: computes the tested-state key (the sha256 of a compact, key-sorted JSON preimage of the
# tree, the shared workflow's repository and sha, the job, its inputs and its matrix leg) and
# the record name kayghd-tested-<64 hex>, writes the preimage to
# $RUNNER_TEMP/kayghd-tested/preimage.json, and appends step outputs (name=value) to
# $GITHUB_OUTPUT. A run that is not a push to the default branch, or whose input is off, never
# calls the API. Otherwise it lists the unexpired same-repository records of that name, checks
# the runs of the five newest (a run gone with 404 is passed over), and accepts the first that
# is a pull_request run of the caller's workflow file in this repository: match=true with
# run-id, run-url, run-number, run-attempt (the run's latest attempt), record-id, reports-id
# (the run's newest unexpired `reports` artifact, may be empty) and artifact-ids (record-id,
# then reports-id when there is one).
# Every handled outcome exits 0; a non-match sets match=false, reason and reason-detail:
#   R-perm    the HTTP code (403 or 404) of the artifacts list
#   R-api     "HTTP <code>", "curl exit <n>" or "HTTP <code>, unparsable JSON"
#   R-reject  "<records listed> <caller workflow path>"
#
# record: writes $RUNNER_TEMP/kayghd-tested/out/kayghd-tested.json, the tested-state record of
# a green pull_request job: the preimage object (the same one find keys on), the commit
# (GITHUB_SHA), the run id and attempt as numbers, and reports_artifact_id (REPORTS_ID, a string,
# empty when the job published no `reports`). Unlike find it fails loud (exit 1, cause on
# stderr) when the record cannot be built.
#
# Environment: SKIP_IF_TESTED, TESTED_JOB, TESTED_INPUTS, TESTED_MATRIX, WF_REPO, WF_SHA,
# GH_TOKEN, DEFAULT_BRANCH, CALLER_WORKFLOW_REF, plus the runner's GITHUB_EVENT_NAME, GITHUB_REF,
# GITHUB_REPOSITORY, GITHUB_API_URL, RUNNER_TEMP, GITHUB_OUTPUT; record adds GITHUB_SHA,
# GITHUB_RUN_ID, GITHUB_RUN_ATTEMPT and REPORTS_ID. The token never appears here
# outside an API request header, which curl reads from stdin, and is never printed.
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
    '{v: 1, selection: "full", tree: $tree, workflow_repository: $repo, workflow_sha: $sha,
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

# api_get PATH_QUERY FILE: GETs $GITHUB_API_URL/repos/$GITHUB_REPOSITORY/actions/PATH_QUERY
# into FILE, the token in a header curl reads from stdin. Returns 0 on a 2xx whose body is a
# JSON object; otherwise returns 1 with $API_CODE (the HTTP code, empty after a curl failure)
# and $API_DETAIL (the R-api detail).
api_get() {
  local code rc
  API_CODE=""
  API_DETAIL=""
  code=$(
    printf 'Authorization: Bearer %s\nAccept: application/vnd.github+json\n' "${GH_TOKEN:-}" |
      curl -sS --connect-timeout 10 --max-time 30 -o "$2" -w '%{http_code}' -H @- \
        "$GITHUB_API_URL/repos/$GITHUB_REPOSITORY/actions/$1"
    exit "${PIPESTATUS[1]}"
  )
  rc=$?
  if ((rc != 0)); then
    API_DETAIL="curl exit $rc"
    return 1
  fi
  if [[ "$code" != 2[0-9][0-9] ]]; then
    API_CODE=$code
    API_DETAIL="HTTP $code"
    return 1
  fi
  jq -e 'type == "object"' "$2" >/dev/null 2>&1 || {
    API_CODE=$code
    API_DETAIL="HTTP $code, unparsable JSON"
    return 1
  }
}

# lookup NAME DIR: the record lookup after the scope gates, API responses under DIR/api; writes
# the match or non-match outputs.
lookup() {
  local name=$1 dir=$2/api caller_path found candidates record_id run_id reports_id ids
  mkdir -p "$dir"
  if ! api_get "artifacts?name=$name&per_page=100" "$dir/list.json"; then
    if [[ "$API_CODE" == 403 || "$API_CODE" == 404 ]]; then
      no_match R-perm "$API_CODE"
    else
      no_match R-api "$API_DETAIL"
    fi
    return 0
  fi
  jq '[.artifacts[]?
      | select(.expired == false and .workflow_run != null
          and .workflow_run.id != null and .workflow_run.repository_id != null
          and .workflow_run.head_repository_id == .workflow_run.repository_id)]
    | sort_by(.created_at) | reverse' "$dir/list.json" >"$dir/candidates.json"
  found=$(jq length "$dir/candidates.json")
  candidates=$(jq -r '.[:5][] | "\(.id) \(.workflow_run.id)"' "$dir/candidates.json")
  if [[ -z "$candidates" ]]; then
    no_match R-none ""
    return 0
  fi

  caller_path=${CALLER_WORKFLOW_REF:-}
  caller_path=${caller_path#"$GITHUB_REPOSITORY/"}
  caller_path=${caller_path%%@*}
  while read -r record_id run_id; do
    if ! api_get "runs/$run_id" "$dir/run.json"; then
      if [[ "$API_CODE" == 404 ]]; then
        run_id=""
        continue
      fi
      no_match R-api "$API_DETAIL"
      return 0
    fi
    jq -e --arg repo "$GITHUB_REPOSITORY" --arg path "$caller_path" '
      .event == "pull_request" and .repository.full_name == $repo and .path == $path' \
      "$dir/run.json" >/dev/null && break
    run_id=""
  done <<<"$candidates"
  if [[ -z "$run_id" ]]; then
    no_match R-reject "$found $caller_path"
    return 0
  fi

  if ! api_get "runs/$run_id/artifacts?name=reports" "$dir/reports.json"; then
    no_match R-api "$API_DETAIL"
    return 0
  fi
  reports_id=$(jq -r '[.artifacts[]? | select(.expired == false)]
    | sort_by(.created_at) | last | .id // empty' "$dir/reports.json")
  ids=$record_id${reports_id:+,$reports_id}
  out match true
  out run-id "$run_id"
  out run-url "$(jq -r '.html_url // empty' "$dir/run.json")"
  out run-number "$(jq -r '.run_number // empty' "$dir/run.json")"
  out run-attempt "$(jq -r '.run_attempt // empty' "$dir/run.json")"
  out record-id "$record_id"
  out reports-id "$reports_id"
  out artifact-ids "$ids"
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
  lookup "$name" "$dir"
}

# write_record: the record file of this job, built from the shared preimage.
write_record() {
  local tool dir
  if tool=$(missing_tool); then
    echo "skip-if-tested: record needs $tool" >&2
    return 1
  fi
  preimage || {
    echo "skip-if-tested: cannot record: $PREIMAGE_ERROR" >&2
    return 1
  }
  dir="$RUNNER_TEMP/$SCRATCH_NAME/out"
  mkdir -p "$dir"
  jq -n --argjson preimage "$PREIMAGE" --arg commit "${GITHUB_SHA:-}" \
    --argjson run_id "${GITHUB_RUN_ID:-}" --argjson run_attempt "${GITHUB_RUN_ATTEMPT:-}" \
    --arg reports "${REPORTS_ID:-}" \
    '{preimage: $preimage, commit: $commit, run_id: $run_id, run_attempt: $run_attempt,
      reports_artifact_id: $reports}' >"$dir/kayghd-tested.json" || {
    echo "skip-if-tested: cannot record: GITHUB_RUN_ID or GITHUB_RUN_ATTEMPT is not a number" >&2
    return 1
  }
}

case "${1:-}" in
  find) find_record ;;
  record) write_record ;;
  *)
    echo "usage: skip-if-tested.sh find|record" >&2
    exit 2
    ;;
esac

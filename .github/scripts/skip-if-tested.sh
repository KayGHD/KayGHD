#!/usr/bin/env bash
# Looks up, decides and records the tested state of a job, so a post-merge run can skip a job
# whose exact tree already passed on a pull request.
#
#   skip-if-tested.sh find
#   skip-if-tested.sh decide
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
# decide: from find's outputs and the download step's outcome (env FIND_OUTCOME, MATCH, SCOPE,
# REASON, REASON_DETAIL, DOWNLOAD_OUTCOME, RUN_URL, RUN_NUMBER, RUN_ATTEMPT, REPORTS_ID,
# RECORD_NAME, DEFAULT_BRANCH) decides whether the job's own steps are skipped. It skips only on
# a push to the default branch, when the downloaded record (at $RUNNER_TEMP/kayghd-tested/in/,
# or in/<record name>/ beside in/reports/) carries the local preimage, the run's latest attempt
# and a full selection (a record without one reads as full), and the reports it names were
# downloaded. On that path it writes the job summary: the skip, or the reason for a full run.
# Its outputs skip and reports-dir (the reports to re-publish, or empty) go to $GITHUB_OUTPUT
# in one append, its last action. Every outcome exits 0.
#
# record: writes $RUNNER_TEMP/kayghd-tested/out/kayghd-tested.json, the tested-state record of
# a green pull_request job: the preimage object (the same one find keys on), the commit
# (GITHUB_SHA), the run id and attempt as numbers, and reports_artifact_id (REPORTS_ID, a string,
# empty when the job published no `reports`). The preimage's selection is "partial" when env
# SELECTION is `partial`, else "full"; find always keys on "full". On success it appends
# record-name (the record name of that preimage) to $GITHUB_OUTPUT, its last action. Unlike
# find it fails loud (exit 1, cause on stderr) when the record cannot be built.
#
# Environment: SKIP_IF_TESTED, TESTED_JOB, TESTED_INPUTS, TESTED_MATRIX, WF_REPO, WF_SHA,
# GH_TOKEN, DEFAULT_BRANCH, CALLER_WORKFLOW_REF, plus the runner's GITHUB_EVENT_NAME, GITHUB_REF,
# GITHUB_REPOSITORY, GITHUB_API_URL, RUNNER_TEMP, GITHUB_OUTPUT; record adds GITHUB_SHA,
# GITHUB_RUN_ID, GITHUB_RUN_ATTEMPT and REPORTS_ID; decide reads the env named above and the
# runner's GITHUB_SHA, GITHUB_WORKFLOW (the caller workflow's name) and GITHUB_STEP_SUMMARY. The token never appears here
# outside an API request header, which curl reads from stdin, and is never printed.
set -uo pipefail

SCRATCH_NAME=kayghd-tested
# The selection find always keys on: a skip is only ever earned by a full run.
SELECTION_FULL=full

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

# key_fail REASON DETAIL: the outputs of a lookup whose key could not be computed.
key_fail() {
  out record-name ""
  no_match "$1" "$2"
}

# on_default_push: true on a push to the default branch, the only event that may skip.
on_default_push() {
  [[ "${GITHUB_EVENT_NAME:-}" == push && "${GITHUB_REF:-}" == "refs/heads/${DEFAULT_BRANCH:-}" ]]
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

# preimage SELECTION: sets $PREIMAGE to the compact, key-sorted preimage JSON of this job's
# tested state (no trailing newline). Its selection is "partial" when SELECTION is `partial`,
# else "full". On failure returns 1 with the cause in $PREIMAGE_ERROR. It is called without a
# subshell so both variables reach the caller.
preimage() {
  PREIMAGE=""
  PREIMAGE_ERROR=""
  local tree selection=full
  [[ "$1" == partial ]] && selection=partial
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
    --arg selection "$selection" \
    --argjson inputs "${TESTED_INPUTS:-}" --argjson matrix "${TESTED_MATRIX:-}" \
    '{v: 1, selection: $selection, tree: $tree, workflow_repository: $repo, workflow_sha: $sha,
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
    key_fail R-tool "$tool"
    return 0
  fi
  if ! preimage "$SELECTION_FULL"; then
    key_fail R-key "$PREIMAGE_ERROR"
    return 0
  fi
  name=$(record_name_of "$PREIMAGE") || {
    key_fail R-tool sha256sum
    return 0
  }
  dir="$RUNNER_TEMP/$SCRATCH_NAME"
  mkdir -p "$dir"
  printf '%s' "$PREIMAGE" >"$dir/preimage.json"
  out record-name "$name"

  if ! on_default_push; then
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

# reason_text CODE DETAIL: the "Ran in full" reason for a reason code and its detail.
reason_text() {
  local detail=$2
  case "$1" in
    R-off) printf '%s' "\`skip-if-tested\` is false." ;;
    R-tool) printf '%s' "\`$detail\` is not on the runner's PATH." ;;
    R-key) printf '%s' "the tested-state key could not be computed ($detail)." ;;
    R-perm)
      printf '%s' "the job token cannot read Actions (HTTP $detail): add \`actions: read\` to the calling workflow's \`permissions\`."
      ;;
    R-api) printf '%s' "the record lookup failed ($detail)." ;;
    R-none)
      printf '%s' "no pull_request run recorded this tree with this workflow revision, job and inputs (a direct push, a base that moved before the merge, a shared-workflow move, or an expired record)."
      ;;
    R-reject)
      printf '%s' "${detail%% *} record(s) found, none from a same-repository pull_request run of \`${detail#* }\`."
      ;;
    R-dl) printf '%s' "the PR run's record or reports could not be downloaded ($detail)." ;;
    R-mismatch) printf '%s' "the PR run's record does not match this job's key ($detail)." ;;
    R-reports) printf '%s' "the PR run's \`reports\` artifact is missing." ;;
    *) printf '%s' "the record lookup failed (no reason recorded)." ;;
  esac
}

# full_run CODE DETAIL: the summary of a full run; judge has already set SKIP=false and an empty
# REPORTS_DIR.
full_run() {
  SUMMARY="### Ran in full: $(reason_text "$1" "$2")"
}

# skip_summary RECORD: the skip summary for a record that matched; reads the local preimage.
skip_summary() {
  local pre="$RUNNER_TEMP/$SCRATCH_NAME/preimage.json" tree wf_sha job commit reports
  tree=$(jq -r .tree "$pre")
  wf_sha=$(jq -r .workflow_sha "$pre")
  job=$(jq -r .job "$pre")
  commit=$(jq -r '.commit // ""' "$1")
  if [[ -n "$REPORTS_DIR" ]]; then
    reports="Its \`reports\` artifact was re-published."
  else
    reports="That run published no \`reports\` for this job."
  fi
  printf '%s\n' \
    '### Skipped: this state passed on a pull request' \
    '' \
    "Tree \`${tree:0:12}\` (commit \`${GITHUB_SHA:0:12}\`) was tested by [${GITHUB_WORKFLOW:-} #${RUN_NUMBER:-}](${RUN_URL:-})" \
    "on \`pull_request\`, at test merge commit \`${commit:0:12}\`, with the same shared-workflow" \
    "revision (\`${wf_sha:0:12}\`), job \`$job\`, inputs and matrix leg. None of the job's own steps ran." \
    "$reports" \
    "Set \`skip-if-tested: false\` to always run in full."
}

# judge: the decision of decide. Sets SKIP, REPORTS_DIR (the downloaded reports to re-publish,
# or empty) and SUMMARY (the job summary, empty off the default-branch push path); writes
# nothing.
judge() {
  local dir="$RUNNER_TEMP/$SCRATCH_NAME" in rec="" f local_pre reports
  in="$dir/in"
  SKIP=false
  REPORTS_DIR=""
  SUMMARY=""
  if ! on_default_push; then
    echo "skip-if-tested: not a push to the default branch, full run."
    return 0
  fi
  if [[ "${FIND_OUTCOME:-}" != success ]]; then
    full_run R-api "step failed"
    return 0
  fi
  if [[ "${MATCH:-}" != true ]]; then
    full_run "${REASON:-}" "${REASON_DETAIL:-}"
    return 0
  fi
  if [[ "${DOWNLOAD_OUTCOME:-}" != success ]]; then
    full_run R-dl "download step ${DOWNLOAD_OUTCOME:-not run}"
    return 0
  fi
  for f in "$in/${RECORD_NAME:-}/kayghd-tested.json" "$in/kayghd-tested.json"; do
    if [[ -f "$f" ]]; then
      rec=$f
      break
    fi
  done
  if [[ -z "$rec" ]]; then
    full_run R-dl "record file absent"
    return 0
  fi
  local_pre=$(jq -S -c . "$dir/preimage.json" 2>/dev/null)
  if [[ -z "$local_pre" || "$(jq -S -c .preimage "$rec" 2>/dev/null)" != "$local_pre" ]]; then
    full_run R-mismatch "the preimage differs"
    return 0
  fi
  if [[ "$(jq -r .run_attempt "$rec")" != "${RUN_ATTEMPT:-}" ]]; then
    full_run R-mismatch "a later attempt of the PR run"
    return 0
  fi
  if ! jq -e '(.preimage.selection // "full") == "full"' "$rec" >/dev/null; then
    full_run R-mismatch "the PR run tested a partial selection"
    return 0
  fi
  reports=$(jq -r '.reports_artifact_id // ""' "$rec")
  if [[ -n "$reports" ]]; then
    if [[ "$reports" != "${REPORTS_ID:-}" || -z "$(find "$in/reports" -type f -print -quit 2>/dev/null)" ]]; then
      full_run R-reports ""
      return 0
    fi
    REPORTS_DIR="$in/reports"
  fi
  SKIP=true
  SUMMARY=$(skip_summary "$rec")
}

decide() {
  judge
  if [[ -n "$SUMMARY" ]]; then
    printf '%s\n' "$SUMMARY" | tee -a "$GITHUB_STEP_SUMMARY"
  fi
  {
    printf 'skip=%s\n' "$SKIP"
    printf 'reports-dir=%s\n' "$REPORTS_DIR"
  } >>"$GITHUB_OUTPUT"
}

# write_record: the record file of this job, built from the shared preimage; on success its
# last action appends record-name=<the preimage's record name> to $GITHUB_OUTPUT.
write_record() {
  local tool dir
  if tool=$(missing_tool); then
    echo "skip-if-tested: record needs $tool" >&2
    return 1
  fi
  preimage "${SELECTION:-}" || {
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
  printf 'record-name=%s\n' "$(record_name_of "$PREIMAGE")" >>"$GITHUB_OUTPUT"
}

case "${1:-}" in
  find) find_record ;;
  decide) decide ;;
  record) write_record ;;
  *)
    echo "usage: skip-if-tested.sh find|decide|record" >&2
    exit 2
    ;;
esac

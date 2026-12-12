#!/usr/bin/env bash
# CI test for the Test-workflow capacity rerun helper (#562).
#
# GitHub's hosted macos-latest pool cancelled queued jobs without ever
# acquiring a runner (zero steps, runner_id 0, failure annotation "not
# acquired"). The helper reruns such an attempt automatically, and never
# reruns when a job actually ran steps and failed. It covers pull request
# runs and pushes to the default branch, the two events test.yml runs the
# suite on (#578).
#
# Structure checks pin the wiring in .github/workflows/ci-rerun.yml;
# behavioral checks run .github/scripts/ci-rerun-action.mjs against a stubbed
# gh API and assert the gating rule on every branch.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORKFLOW="$REPO_ROOT/.github/workflows/ci-rerun.yml"
SCRIPT="$REPO_ROOT/.github/scripts/ci-rerun-action.mjs"
TEST_YML="$REPO_ROOT/.github/workflows/test.yml"

fail() { echo "FAIL: $1" >&2; exit 1; }
pass() { echo "OK: $1"; }

[ -f "$WORKFLOW" ] || fail "rerun helper workflow not found at $WORKFLOW"
[ -f "$SCRIPT" ] || fail "rerun decision script not found at $SCRIPT"
command -v node >/dev/null 2>&1 || fail "node is required to run the rerun decision script"

# --- structure ---------------------------------------------------------------

grep -Eq '^[[:space:]]*workflow_run:' "$WORKFLOW" \
  || fail "the helper must trigger on workflow_run"
grep -Eq 'workflows:[[:space:]]*\["Test"\]' "$WORKFLOW" \
  || fail "the helper must watch the Test workflow"
grep -Eq 'types:[[:space:]]*\[completed\]' "$WORKFLOW" \
  || fail "the helper must trigger on completed Test runs only"
grep -Fq "github.event.workflow_run.conclusion == 'failure'" "$WORKFLOW" \
  && grep -Fq "github.event.workflow_run.conclusion == 'cancelled'" "$WORKFLOW" \
  || fail "the helper job must gate on a failed or cancelled Test run"
echo "OK: workflow_run trigger on completed Test runs with a failure/cancelled gate"

# Permissions are job-scoped (#446): the header before "jobs:" holds no write
# grant, and the job itself keeps exactly the four needed permissions.
HEADER_SECTION="$(awk '/^jobs:/{exit} {print}' "$WORKFLOW")"
if printf '%s\n' "$HEADER_SECTION" | grep -Eq '^[[:space:]]*[a-z-]+:[[:space:]]*write([[:space:]]|$)'; then
  fail "the helper grants a write permission at the workflow level; keep permissions job-scoped"
fi
JOB_BLOCK="$(awk '/^  rerun-capacity-cancels:/{in_job=1} in_job' "$WORKFLOW")"
if ! printf '%s\n' "$JOB_BLOCK" | grep -Eq '^[[:space:]]+actions:[[:space:]]*write[[:space:]]*$'; then
  fail "the rerun job does not hold actions:write"
fi
for wanted in 'contents: read' 'pull-requests: read' 'checks: read'; do
  grep -Fq "$wanted" "$WORKFLOW" || fail "the helper permission '$wanted' is missing"
done
if grep -Eq '^[[:space:]]*contents:[[:space:]]*write' "$WORKFLOW"; then
  fail "the helper must not hold contents:write"
fi
for forbidden in 'id-token' 'deployments' 'packages' 'security-events'; do
  if grep -Eq "^[[:space:]]*${forbidden}:" "$WORKFLOW"; then
    fail "the helper requests unrelated permission '$forbidden'"
  fi
done
echo "OK: job-scoped permissions stay at contents:read, actions:write, pull-requests:read, checks:read"

# The helper may only run default-branch code: it must not reference the
# triggering run's head SHA or pull refs anywhere.
if grep -Eq 'head_sha|refs/pull|workflow_run\.head_branch[[:space:]]*\}' "$WORKFLOW"; then
  fail "the helper must not check out or run the triggering run's head code"
fi
grep -Fq 'node .github/scripts/ci-rerun-action.mjs --apply' "$WORKFLOW" \
  || fail "the helper must run the decision script with --apply"
echo "OK: the helper only runs the default-branch decision script"

grep -Fq 'bash tests/test_ci_rerun_gating.sh' "$TEST_YML" \
  || fail "test.yml does not run tests/test_ci_rerun_gating.sh in the CI matrix"
echo "OK: the CI matrix runs this test"

# --- behavioral: stubbed gh API ----------------------------------------------

WORK="$(mktemp -d "${TMPDIR:-/tmp}/ci-rerun-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

STUB_DIR="$WORK/stubs"
BIN="$WORK/bin"
mkdir -p "$STUB_DIR" "$BIN"

key_of() { printf '%s' "$1" | tr -c 'A-Za-z0-9' '_'; }

cat > "$BIN/gh" <<'STUB'
#!/usr/bin/env bash
set -eu
method="GET"
path=""
expect_method_value=0
for arg in "$@"; do
  if [ "$expect_method_value" -eq 1 ]; then
    method="$arg"
    expect_method_value=0
    continue
  fi
  case "$arg" in
    api) continue ;;
    -X) expect_method_value=1 ;;
    *) [ -z "$path" ] && path="$arg" ;;
  esac
done
key="$(printf '%s' "$path" | tr -c 'A-Za-z0-9' '_')"
printf '%s %s\n' "$method" "$path" >> "$GH_CALLS_FILE"
if [ -f "$GH_STUB_DIR/$key.json" ]; then
  cat "$GH_STUB_DIR/$key.json"
  exit 0
fi
if [ -f "$GH_STUB_DIR/$key.err" ]; then
  head -n1 "$GH_STUB_DIR/$key.err" >&2
  exit 1
fi
if [ -f "$GH_STUB_DIR/$key.http" ]; then
  code="$(head -n1 "$GH_STUB_DIR/$key.http" | awk '{print $2}')"
  echo "gh: simulated failure (HTTP $code)" >&2
  exit 1
fi
echo "gh: stub has no canned response for $method $path (key $key)" >&2
exit 1
STUB
chmod +x "$BIN/gh"

# Emit one job object. Cancelled jobs default to runner_id 0 and an empty
# runner_name, matching a job that never acquired a runner.
# usage: job id name conclusion step_count runner_id runner_name
job() {
  local steps="" s
  for ((s = 0; s < ${4:-0}; s++)); do
    [ -n "$steps" ] && steps+=","
    steps+="{}"
  done
  printf '{"id":%s,"name":"%s","conclusion":"%s","runner_id":%s,"runner_name":"%s","steps":[%s]}' \
    "$1" "$2" "$3" "${5:-0}" "${6:-}" "$steps"
}

capacity_annotations() {
  printf '[{"annotation_level":"failure","message":"The job was not acquired by Runner of type hosted even after multiple attempts"},{"annotation_level":"notice","message":"Due to capacity constraints, jobs targeting macOS arm64 runners may experience longer queue times."}]'
}

write_event() { # file run_id attempt event conclusion
  cat > "$1" <<EOF
{"workflow_run":{"id":$2,"run_attempt":$3,"event":"$4","conclusion":"$5","head_branch":"feature/x","head_repository":{"full_name":"forkland/demo","owner":{"login":"forkland"}}}}
EOF
}

write_push_event() { # file run_id attempt conclusion branch head_repository
  cat > "$1" <<EOF
{"workflow_run":{"id":$2,"run_attempt":$3,"event":"push","conclusion":"$4","head_branch":"$5","head_repository":{"full_name":"$6","owner":{"login":"octo"}}}}
EOF
}

stub_repo() { # json
  printf '%s' "$1" > "$STUB_DIR/$CASE/$(key_of "repos/octo/demo").json"
}

stub_pulls_open() {
  printf '[{"number":1}]' > "$STUB_DIR/$CASE/$(key_of "repos/octo/demo/pulls?state=open&head=forkland%3Afeature%2Fx&per_page=100&page=1").json"
}
stub_run_attempt() { # run_id attempt
  printf '{"id":%s,"run_attempt":%s}' "$1" "$2" > "$STUB_DIR/$CASE/$(key_of "repos/octo/demo/actions/runs/$1").json"
}
stub_jobs() { # run_id attempt json
  printf '%s' "$3" > "$STUB_DIR/$CASE/$(key_of "repos/octo/demo/actions/runs/$1/attempts/$2/jobs?per_page=100&page=1").json"
}
stub_annotations() { # job_id json
  printf '%s' "$2" > "$STUB_DIR/$CASE/$(key_of "repos/octo/demo/check-runs/$1/annotations?per_page=100&page=1").json"
}
stub_rerun_ok() { # endpoint-path  (empty success body, like the real 201)
  printf '' > "$STUB_DIR/$CASE/$(key_of "$1").json"
}

run_case() { # label expected_exit [expect_stdout_substring]
  local label="$1" expect_exit="$2" expect_out="${3:-}" rc
  local out
  set +e
  out="$(GH_STUB_DIR="$STUB_DIR/$CASE" GH_CALLS_FILE="$WORK/calls.$CASE" PATH="$BIN:$PATH" GITHUB_REPOSITORY="octo/demo" GITHUB_EVENT_PATH="$WORK/event.$CASE" node "$SCRIPT" ${APPLY:+--apply} 2>&1)"
  rc=$?
  set -e
  if [ "$rc" -ne "$expect_exit" ]; then
    fail "case '$label': expected exit $expect_exit, got $rc
$out"
  fi
  if [ -n "$expect_out" ] && ! printf '%s' "$out" | grep -qF -- "$expect_out"; then
    fail "case '$label': expected output to contain '$expect_out'
$out"
  fi
  pass "$label"
}

expect_calls() { # label needle...
  local label="$1"; shift
  [ -f "$WORK/calls.$CASE" ] || fail "case '$label': no API calls recorded"
  for needle in "$@"; do
    grep -qF -- "$needle" "$WORK/calls.$CASE" \
      || fail "case '$label': expected a call containing '$needle'
$(cat "$WORK/calls.$CASE")"
  done
  pass "$label: call log matches"
}

expect_call_line() { # label exact "METHOD path"
  local label="$1" line="$2"
  [ -f "$WORK/calls.$CASE" ] || fail "case '$label': no API calls recorded"
  grep -qxF -- "$line" "$WORK/calls.$CASE" \
    || fail "case '$label': expected an exact call '$line'
$(cat "$WORK/calls.$CASE")"
  pass "$label: exact call '$line' recorded"
}

expect_no_call() { # label needle
  local label="$1" needle="$2"
  if [ -f "$WORK/calls.$CASE" ] && grep -qF -- "$needle" "$WORK/calls.$CASE"; then
    fail "case '$label': unexpected call containing '$needle'
$(cat "$WORK/calls.$CASE")"
  fi
  pass "$label: no '$needle' call"
}

scenario() { CASE="$1"; mkdir -p "$STUB_DIR/$1"; rm -f "$WORK/calls.$CASE"; }

# case 1: capacity-only cancel on attempt 1 reruns (issue acceptance)
scenario capacity-rerun
stub_pulls_open
stub_run_attempt 4242 1
stub_jobs 4242 1 "{\"total_count\":3,\"jobs\":[$(job 100 "Headless smoke test" success 5 42 "runner-42"),$(job 101 "macOS validation" cancelled),$(job 102 "Export validation (macOS)" cancelled)]}"
stub_annotations 101 "$(capacity_annotations)"
stub_annotations 102 "$(capacity_annotations)"
stub_rerun_ok "repos/octo/demo/actions/runs/4242/rerun-failed-jobs"
write_event "$WORK/event.capacity-rerun" 4242 1 pull_request failure
APPLY=1 run_case "capacity-only cancel attempt 1 reruns" 0 "decision=rerun"
expect_call_line "capacity-only rerun" "POST repos/octo/demo/actions/runs/4242/rerun-failed-jobs"

# case 2: a real failing job alongside a capacity cancel never reruns
scenario real-failure
stub_pulls_open
stub_jobs 4242 2 "{\"total_count\":3,\"jobs\":[$(job 101 "macOS validation" cancelled),$(job 102 "Export validation (macOS)" cancelled),$(job 103 "Script test suite" failure 6 9 "runner-9")]}"
stub_annotations 101 "$(capacity_annotations)"
stub_annotations 102 "$(capacity_annotations)"
write_event "$WORK/event.real-failure" 4242 2 pull_request failure
APPLY=1 run_case "a job that ran steps and failed is never rerun" 0 "decision=skip reason=not-a-capacity-cancel"
expect_no_call "real failure" "rerun"

# case 3: three total attempts is the cap, with no API probing at all
scenario attempt-cap
write_event "$WORK/event.attempt-cap" 4242 3 pull_request failure
APPLY=1 run_case "attempt 3 stops before any API probing" 0 "decision=skip reason=attempt-cap-reached"
[ ! -f "$WORK/calls.attempt-cap" ] || fail "case attempt cap: expected no API calls, got: $(cat "$WORK/calls.attempt-cap")"
pass "attempt cap: no API calls recorded"

# case 4: a cancel without the failure-level capacity annotation is not rerun
scenario no-annotation
stub_pulls_open
stub_jobs 4242 1 "{\"total_count\":1,\"jobs\":[$(job 101 "macOS validation" cancelled)]}"
stub_annotations 101 '[{"annotation_level":"notice","message":"Due to capacity constraints, jobs targeting macOS arm64 runners may experience longer queue times."}]'
write_event "$WORK/event.no-annotation" 4242 1 pull_request failure
APPLY=1 run_case "cancel without a failure-level capacity annotation is not rerun" 0 "decision=skip reason=not-a-capacity-cancel"
expect_no_call "no failure annotation" "POST"

# case 5: a cancelled job that ran steps is a real failure, not a capacity cancel
scenario cancel-with-steps
stub_pulls_open
stub_jobs 4242 1 "{\"total_count\":1,\"jobs\":[$(job 101 "macOS validation" cancelled 3 7 "runner-7")]}"
write_event "$WORK/event.cancel-with-steps" 4242 1 pull_request failure
APPLY=1 run_case "a cancelled job that ran steps is not rerun" 0 "decision=skip reason=not-a-capacity-cancel"
expect_no_call "cancel with steps" "POST"

# case 6: no open PR means no rerun
scenario closed-pr
printf '[]' > "$STUB_DIR/$CASE/$(key_of "repos/octo/demo/pulls?state=open&head=forkland%3Afeature%2Fx&per_page=100&page=1").json"
write_event "$WORK/event.closed-pr" 4242 1 pull_request failure
APPLY=1 run_case "no open pull request means no rerun" 0 "decision=skip reason=no-open-pull-request"
expect_no_call "closed pr" "POST"

# case 7: a push run to a branch that is not the default branch is never rerun
scenario push-run
stub_repo '{"default_branch":"main"}'
write_push_event "$WORK/event.push-run" 4242 1 failure feature/x octo/demo
APPLY=1 run_case "a push run to a branch that is not the default branch is never rerun" 0 "decision=skip reason=push-run-not-on-the-default-branch"

# case 8: a dependency-cascaded cancel (notice banner only, no runner) is not rerun
scenario dependency-cancel
stub_pulls_open
stub_jobs 4242 1 "{\"total_count\":2,\"jobs\":[$(job 102 "Publish" cancelled),$(job 101 "Script test suite" failure 6 9 "runner-9")]}"
stub_annotations 102 '[{"annotation_level":"notice","message":"Due to capacity constraints, jobs targeting macOS arm64 runners may experience longer queue times."}]'
write_event "$WORK/event.dependency-cancel" 4242 1 pull_request failure
APPLY=1 run_case "a cascaded cancel with only the notice banner is not rerun" 0 "decision=skip reason=not-a-capacity-cancel"
expect_no_call "dependency cancel" "POST"

# case 9: a refused failed-jobs rerun falls back to one full rerun
scenario fallback-rerun
stub_pulls_open
stub_run_attempt 777 1
stub_jobs 777 1 "{\"total_count\":1,\"jobs\":[$(job 101 "macOS validation" cancelled)]}"
stub_annotations 101 "$(capacity_annotations)"
printf 'HTTP 422\n' > "$STUB_DIR/$CASE/$(key_of "repos/octo/demo/actions/runs/777/rerun-failed-jobs").http"
stub_rerun_ok "repos/octo/demo/actions/runs/777/rerun"
write_event "$WORK/event.fallback-rerun" 777 1 pull_request cancelled
APPLY=1 run_case "refused failed-jobs rerun falls back to a full rerun" 0 "falling back to a full rerun"
expect_call_line "fallback rerun" "POST repos/octo/demo/actions/runs/777/rerun"

# case 10: a refusal whose error text carries no HTTP status still falls back
scenario fallback-statusless
stub_pulls_open
stub_run_attempt 778 1
stub_jobs 778 1 "{\"total_count\":1,\"jobs\":[$(job 101 "macOS validation" cancelled)]}"
stub_annotations 101 "$(capacity_annotations)"
printf 'gh: the request could not be completed for reasons beyond a status line\n' \
  > "$STUB_DIR/$CASE/$(key_of "repos/octo/demo/actions/runs/778/rerun-failed-jobs").err"
stub_rerun_ok "repos/octo/demo/actions/runs/778/rerun"
write_event "$WORK/event.fallback-statusless" 778 1 pull_request failure
APPLY=1 run_case "a status-less refusal still falls back to a full rerun" 0 "falling back to a full rerun"
expect_call_line "status-less fallback" "POST repos/octo/demo/actions/runs/778/rerun"

# case 11: a failed full-rerun fallback fails closed with exit 1
scenario fallback-fails
stub_pulls_open
stub_run_attempt 779 1
stub_jobs 779 1 "{\"total_count\":1,\"jobs\":[$(job 101 "macOS validation" cancelled)]}"
stub_annotations 101 "$(capacity_annotations)"
printf 'HTTP 422\n' > "$STUB_DIR/$CASE/$(key_of "repos/octo/demo/actions/runs/779/rerun-failed-jobs").http"
printf 'HTTP 500\n' > "$STUB_DIR/$CASE/$(key_of "repos/octo/demo/actions/runs/779/rerun").http"
write_event "$WORK/event.fallback-fails" 779 1 pull_request failure
APPLY=1 run_case "a failed full-rerun fallback fails closed" 1 "rerun failed"

# case 12: a stale event for an older attempt never reruns the newest attempt
scenario stale-attempt
stub_pulls_open
stub_run_attempt 555 2
stub_jobs 555 1 "{\"total_count\":1,\"jobs\":[$(job 101 "macOS validation" cancelled)]}"
stub_annotations 101 "$(capacity_annotations)"
write_event "$WORK/event.stale-attempt" 555 1 pull_request failure
APPLY=1 run_case "a late event for an old attempt does not rerun the current attempt" 0 "decision=skip reason=stale-attempt"
expect_no_call "stale attempt" "POST"

# case 13: attempt 2 reruns too (the cap is three total attempts)
scenario attempt-two-rerun
stub_pulls_open
stub_run_attempt 888 2
stub_jobs 888 2 "{\"total_count\":1,\"jobs\":[$(job 101 "macOS validation" cancelled)]}"
stub_annotations 101 "$(capacity_annotations)"
stub_rerun_ok "repos/octo/demo/actions/runs/888/rerun-failed-jobs"
write_event "$WORK/event.attempt-two-rerun" 888 2 pull_request failure
APPLY=1 run_case "capacity-only cancel on attempt 2 reruns" 0 "decision=rerun"
expect_call_line "attempt 2 rerun" "POST repos/octo/demo/actions/runs/888/rerun-failed-jobs"

# case 14: a failed lookup fails closed with exit 1 and no rerun
scenario api-error
stub_pulls_open
write_event "$WORK/event.api-error" 999 1 pull_request failure
APPLY=1 run_case "a failed GET fails closed" 1 "actions/runs/999/attempts/1/jobs?per_page=100&page=1 failed"
expect_no_call "api error" "POST"

# case 15: a capacity-cancelled push run to the default branch reruns
scenario push-capacity-rerun
stub_repo '{"default_branch":"main"}'
stub_run_attempt 4243 1
stub_jobs 4243 1 "{\"total_count\":2,\"jobs\":[$(job 101 "macOS validation" cancelled),$(job 102 "Script test suite" success 4 42 "runner-42")]}"
stub_annotations 101 "$(capacity_annotations)"
stub_rerun_ok "repos/octo/demo/actions/runs/4243/rerun-failed-jobs"
write_push_event "$WORK/event.push-capacity-rerun" 4243 1 failure main octo/demo
APPLY=1 run_case "a capacity-cancelled push run to the default branch reruns" 0 "decision=rerun"
expect_call_line "push capacity rerun" "POST repos/octo/demo/actions/runs/4243/rerun-failed-jobs"

# case 16: a push run to the default branch with a real failure never reruns
scenario push-real-failure
stub_repo '{"default_branch":"main"}'
stub_jobs 4244 1 "{\"total_count\":2,\"jobs\":[$(job 101 "macOS validation" cancelled),$(job 102 "Script test suite" failure 6 9 "runner-9")]}"
stub_annotations 101 "$(capacity_annotations)"
write_push_event "$WORK/event.push-real-failure" 4244 1 failure main octo/demo
APPLY=1 run_case "a push run to the default branch with a real failure is never rerun" 0 "decision=skip reason=not-a-capacity-cancel"
expect_no_call "push real failure" "POST"

# case 17: a push run from another repository is never rerun
scenario push-other-repo
stub_repo '{"default_branch":"main"}'
write_push_event "$WORK/event.push-other-repo" 4245 1 failure main forkland/demo
APPLY=1 run_case "a push run from another repository is never rerun" 0 "decision=skip reason=push-run-from-another-repository"

# case 18: without --apply the script decides but never posts
CASE=capacity-rerun
rm -f "$WORK/calls.capacity-rerun"
APPLY="" run_case "dry run reports the rerun without posting" 0 "decision=rerun"
expect_no_call "dry run" "POST"

echo "All CI rerun gating checks passed"

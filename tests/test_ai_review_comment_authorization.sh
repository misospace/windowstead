#!/usr/bin/env bash
# CI test for comment-triggered AI review authorization (#548).
#
# A `/ai-review` comment on a PR runs the default-branch workflow with a minted
# bot token, so the commenter must hold write or triage access. Pins:
#
# Static checks on .github/workflows/ai-pr-review.yaml:
# 1. The /ai-review comment trigger and the pull_request same-repo non-draft gate survive.
# 2. The comment resolve step queries the collaborator permission endpoint, passes the
#    commenter login via env (never shell-interpolated), and runs before token minting.
# 3. The app-token and review steps stay gated on the resolve step's eligible output.
#
# Behavioral checks: run the resolve step's extracted script against a stubbed gh
# API and assert that authorized (admin, maintain, write, triage) commenters pass,
# unauthorized (read, none, failed lookup, malformed payload, custom role,
# injection-shaped login) commenters cannot produce eligible=true, and the
# open/same-repo/non-draft PR checks still gate.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
AI_REVIEW_YAML="$REPO_ROOT/.github/workflows/ai-pr-review.yaml"

fail() { echo "FAIL: $1" >&2; exit 1; }
pass() { echo "OK: $1"; }

[ -f "$AI_REVIEW_YAML" ] || fail "review workflow not found at $AI_REVIEW_YAML"
command -v jq >/dev/null 2>&1 || fail "jq is required to run the resolve step script"

# Print one step block, from its "- name: <step>" line to the next step name.
extract_step() {
  awk -v step="$1" '
    index($0, "- name: " step) { found = 1 }
    found && /^[[:space:]]*-[[:space:]]+name:/ && index($0, "- name: " step) == 0 { exit }
    found { print }
  ' "$AI_REVIEW_YAML"
}

# Print the body of a step block's "run: |" scalar, dedented by 10 columns.
extract_run_script() {
  printf '%s\n' "$1" | awk '
    /^[[:space:]]*run:[[:space:]]*\|[[:space:]]*$/ { in_run = 1; next }
    in_run && $0 ~ /^[[:space:]]*$/ { print ""; next }
    in_run && $0 !~ /^          / { exit }
    in_run { sub(/^          /, ""); print }
  '
}

# --- static wiring ----------------------------------------------------------

grep -Eq '^[[:space:]]*issue_comment:' "$AI_REVIEW_YAML" \
  || fail "issue_comment trigger removed from the review workflow"
grep -Fq "github.event.comment.body == '/ai-review'" "$AI_REVIEW_YAML" \
  || fail "the exact /ai-review comment body gate is gone"
grep -Fq 'github.event.pull_request.head.repo.id == github.repository_id' "$AI_REVIEW_YAML" \
  || fail "the pull_request same-repo gate is gone"
grep -Fq '!github.event.pull_request.draft' "$AI_REVIEW_YAML" \
  || fail "the pull_request non-draft gate is gone"
echo "OK: comment trigger and same-repo/non-draft gates intact"

RESOLVE_BLOCK="$(extract_step 'Resolve PR head for comment re-review')"
[ -n "$RESOLVE_BLOCK" ] || fail "the comment resolve step is missing from the workflow"
grep -Fq 'COMMENTER: ${{ github.event.comment.user.login }}' <<< "$RESOLVE_BLOCK" \
  || fail "the commenter login must reach the step through an env var, not shell interpolation"
grep -Fq 'collaborators/${api_login}/permission' <<< "$RESOLVE_BLOCK" \
  || fail "the resolve step does not query the collaborator permission endpoint"
grep -Fq 'role_name' <<< "$RESOLVE_BLOCK" \
  || fail "the authorization ignores role_name and would deny triage (legacy permission maps triage->read)"
grep -E '^[[:space:]]*COMMENTER:' <<< "$RESOLVE_BLOCK" >/dev/null \
  || fail "COMMENTER is not set in the step env block"
RESOLVE_LINE="$(grep -n 'Resolve PR head for comment re-review' "$AI_REVIEW_YAML" | head -1 | cut -d: -f1)"
TOKEN_LINE="$(grep -n 'actions/create-github-app-token' "$AI_REVIEW_YAML" | head -1 | cut -d: -f1)"
REVIEW_LINE="$(grep -n 'misospace/pr-reviewer-action@' "$AI_REVIEW_YAML" | head -1 | cut -d: -f1)"
[ "$RESOLVE_LINE" -lt "$TOKEN_LINE" ] \
  || fail "authorization must run before the app token is minted"
[ "$TOKEN_LINE" -lt "$REVIEW_LINE" ] || fail "unexpected step order in the review workflow"

TOKEN_BLOCK="$(extract_step 'Generate bot token')"
grep -Fq "steps.prctx.outputs.eligible == 'true'" <<< "$TOKEN_BLOCK" \
  || fail "the app-token step is not gated on the comment authorization result"
REVIEW_BLOCK="$(extract_step 'Review PR')"
grep -Fq "steps.prctx.outputs.eligible == 'true'" <<< "$REVIEW_BLOCK" \
  || fail "the review step is not gated on the comment authorization result"
echo "OK: permission check precedes token minting, and privileged steps stay gated"

# --- behavioral -------------------------------------------------------------

RESOLVE_SCRIPT="$(extract_run_script "$RESOLVE_BLOCK")"
[ -n "$RESOLVE_SCRIPT" ] || fail "could not extract the resolve step script"
if grep -Fq '${{' <<< "$RESOLVE_SCRIPT"; then
  fail "the resolve step script interpolates workflow expressions (injection surface)"
fi

WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT
mkdir -p "$WORKDIR/bin"
cat > "$WORKDIR/bin/gh" <<'STUB'
#!/usr/bin/env bash
sub="${1:-}"; shift || true
[ "$sub" = "api" ] || { echo "stub gh: unsupported invocation: $*" >&2; exit 2; }
url="${1:-}"
printf '%s\n' "$url" >> "$STUB_LOG"
case "$url" in
  */collaborators/*/permission*)
    if [ "${STUB_PERM_MODE:-body}" = "http_error" ]; then
      echo "gh: ${STUB_PERM_MESSAGE:-Resource not found} (HTTP ${STUB_PERM_STATUS:-404})" >&2
      exit 1
    fi
    printf '%s\n' "${STUB_PERM_BODY}"
    ;;
  */pulls/*)
    printf '%s\n' "${STUB_PULLS_BODY:-}"
    ;;
  *)
    echo "stub gh: unexpected API path: $url" >&2
    exit 3
    ;;
esac
STUB
chmod +x "$WORKDIR/bin/gh"

HEAD_SHA="0123456789abcdef0123456789abcdef01234567"
OPEN_PR="{\"state\":\"open\",\"draft\":false,\"head\":{\"sha\":\"$HEAD_SHA\",\"repo\":{\"id\":42}}}"

CASE_COMMENTER="" CASE_PR_NUMBER="548" CASE_REPOSITORY_ID="42"
CASE_STUB_PERM_MODE="body" CASE_STUB_PERM_BODY="" CASE_STUB_PERM_MESSAGE=""
CASE_STUB_PERM_STATUS="" CASE_STUB_PULLS_BODY="$OPEN_PR"

# run_case <name> <eligible|denied|denied-no-api> [VAR=VALUE ...]
run_case() {
  local name="$1" expect="$2"; shift 2
  local out="$WORKDIR/out" summary="$WORKDIR/summary" log="$WORKDIR/calls" err="$WORKDIR/stderr"
  : > "$out"; : > "$summary"; : > "$log"; : > "$err"
  while [ $# -gt 0 ]; do export "$1"; shift; done
  local rc=0
  PATH="$WORKDIR/bin:$PATH" \
  GITHUB_REPOSITORY="misospace/windowstead" GH_TOKEN=stub \
  GITHUB_OUTPUT="$out" GITHUB_STEP_SUMMARY="$summary" \
  COMMENTER="$CASE_COMMENTER" PR_NUMBER="$CASE_PR_NUMBER" REPOSITORY_ID="$CASE_REPOSITORY_ID" \
  STUB_LOG="$log" STUB_PERM_MODE="$CASE_STUB_PERM_MODE" STUB_PERM_BODY="$CASE_STUB_PERM_BODY" \
  STUB_PERM_MESSAGE="$CASE_STUB_PERM_MESSAGE" STUB_PERM_STATUS="$CASE_STUB_PERM_STATUS" \
  STUB_PULLS_BODY="$CASE_STUB_PULLS_BODY" \
  bash -c "$RESOLVE_SCRIPT" > "$WORKDIR/stdout" 2> "$err" || rc=$?
  if [ "$expect" = "eligible" ]; then
    [ "$rc" -eq 0 ] || fail "$name: step exited $rc: $(tr '\n' ' ' < "$err" | head -c 200)"
    grep -qx 'eligible=true' "$out" || fail "$name: expected eligible=true, got: $(tr '\n' ' ' < "$out") $(tr '\n' ' ' < "$summary")"
    grep -qx "head_sha=$HEAD_SHA" "$out" || fail "$name: expected the resolved head_sha"
  else
    if grep -q 'eligible=true' "$out"; then
      fail "$name: unauthorized input produced eligible=true"
    fi
    if [ "$rc" -eq 0 ] && ! grep -q 'eligible=false' "$out"; then
      fail "$name: expected eligible=false or a hard failure, got rc 0 with: $(tr '\n' ' ' < "$out")"
    fi
    if grep -q 'head_sha' "$out"; then
      fail "$name: unauthorized input still exported a head_sha"
    fi
    if [ "$expect" = "denied-no-api" ] && [ -s "$log" ]; then
      fail "$name: called the API before validating the login: $(cat "$log")"
    fi
  fi
  pass "$name"
}

CASE_COMMENTER=repo-admin
run_case "admin commenter is eligible" eligible \
  'CASE_STUB_PERM_BODY={"permission":"admin","role_name":"admin"}'
run_case "write commenter is eligible" eligible \
  'CASE_STUB_PERM_BODY={"permission":"write","role_name":"write"}'
run_case "triage commenter is eligible despite legacy permission=read" eligible \
  'CASE_STUB_PERM_BODY={"permission":"read","role_name":"triage"}'
run_case "maintain commenter is eligible" eligible \
  'CASE_STUB_PERM_BODY={"permission":"write","role_name":"maintain"}'
run_case "triage bot commenter is eligible" eligible \
  'CASE_COMMENTER=review-bot[bot]' \
  'CASE_STUB_PERM_BODY={"permission":"read","role_name":"triage"}'

CASE_STUB_PULLS_BODY="$OPEN_PR"
run_case "read commenter is denied" denied \
  'CASE_STUB_PERM_BODY={"permission":"read","role_name":"read"}'
run_case "none commenter is denied" denied \
  'CASE_STUB_PERM_BODY={"permission":"none","role_name":"none"}'
run_case "custom read-based role is denied" denied \
  'CASE_STUB_PERM_BODY={"permission":"read","role_name":"release captain"}'
run_case "failed permission lookup is denied (fail closed)" denied \
  'CASE_STUB_PERM_MODE=http_error' 'CASE_STUB_PERM_MESSAGE=Resource not found' 'CASE_STUB_PERM_STATUS=404' \
  'CASE_STUB_PERM_BODY='
run_case "error document payload is denied" denied \
  'CASE_STUB_PERM_BODY={"message":"Resource not found","documentation_url":"https://docs.github.com"}'
run_case "malformed permission payload is denied" denied \
  'CASE_STUB_PERM_BODY=not json at all'
run_case "injection-shaped login never reaches the API" denied-no-api \
  'CASE_COMMENTER=a$(reboot); rm -rf /'
run_case "oversized login is denied" denied-no-api \
  'CASE_COMMENTER=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'

CASE_COMMENTER=repo-admin
CASE_STUB_PERM_BODY='{"permission":"write","role_name":"write"}'
run_case "authorized commenter on a closed PR is denied" denied \
  'CASE_STUB_PULLS_BODY={"state":"closed","draft":false,"head":{"sha":"'"$HEAD_SHA"'","repo":{"id":42}}}'
run_case "authorized commenter on a draft PR is denied" denied \
  'CASE_STUB_PULLS_BODY={"state":"open","draft":true,"head":{"sha":"'"$HEAD_SHA"'","repo":{"id":42}}}'
run_case "authorized commenter on a fork PR is denied" denied \
  'CASE_STUB_PULLS_BODY={"state":"open","draft":false,"head":{"sha":"'"$HEAD_SHA"'","repo":{"id":99}}}'

echo "All AI review comment authorization checks passed"

#!/usr/bin/env bash
# CI test for the Test workflow's main-push trigger (#578).
#
# The release runbook asks maintainers to confirm green CI on main, but the
# Test workflow ran for pull requests only, so the merged main commit was
# never tested by itself. Issue #578 adds a push trigger for main.
#
# Verifies:
# 1. test.yml keeps its pull_request trigger, so PR validation is unchanged.
# 2. test.yml runs on pushes to main: the push trigger lists main under
#    branches.
# 3. The push trigger stays branch-scoped, so it does not start the whole
#    Test suite on every branch or tag push.
# 4. The workflow keeps the name "Test", which ci-rerun.yml watches.
# 5. The push run records the checks the release runbook needs: Headless
#    smoke test, Script test suite and macOS validation.
# 6. Release triggering is unchanged: release.yml and manual-release.yml
#    still start on release published and workflow_dispatch, and neither
#    gains a push trigger.
# 7. test.yml keeps the job that runs this guard.
# 8. The trigger checks reject a workflow with a dropped push trigger, a
#    bare push trigger, another branch, or no pull_request trigger.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEST_YML="$REPO_ROOT/.github/workflows/test.yml"
RELEASE_YML="$REPO_ROOT/.github/workflows/release.yml"
MANUAL_RELEASE_YML="$REPO_ROOT/.github/workflows/manual-release.yml"

fail() {
  echo "::error::$1"
  exit 1
}

# Print the body of a workflow's "on:" mapping.
on_block() {
  awk '
    /^on:[[:space:]]*$/ { in_on = 1; next }
    in_on && /^[^[:space:]#]/ { in_on = 0 }
    in_on { print }
  ' "$1"
}

# Print the body of the "on:" mapping's push entry.
push_block() {
  on_block "$1" | awk '
    /^  push:[[:space:]]*$/ { in_push = 1; next }
    in_push && /^  [A-Za-z_-]+:[[:space:]]*$/ { in_push = 0 }
    in_push { print }
  '
}

# Print the first problem with the trigger wiring of a Test workflow file.
# Print nothing when the wiring is correct.
trigger_problem() {
  local file="$1"
  local on_body push_body
  on_body="$(on_block "$file")"
  push_body="$(push_block "$file")"
  if ! printf '%s\n' "$on_body" | grep -qE '^[[:space:]]+pull_request:'; then
    echo "the pull_request trigger is missing"
    return 1
  fi
  if ! printf '%s\n' "$push_body" | grep -qE '^[[:space:]]+branches:'; then
    echo "the push trigger has no branches filter"
    return 1
  fi
  if ! printf '%s\n' "$push_body" | grep -qE '^[[:space:]]+-[[:space:]]*main[[:space:]]*$'; then
    echo "the push trigger does not list main"
    return 1
  fi
  if printf '%s\n' "$push_body" | grep -qE '^[[:space:]]+tags:'; then
    echo "the push trigger is not branch-scoped"
    return 1
  fi
  return 0
}

[ -f "$TEST_YML" ] || fail "Test workflow not found at $TEST_YML"
[ -f "$RELEASE_YML" ] || fail "release workflow not found at $RELEASE_YML"
[ -f "$MANUAL_RELEASE_YML" ] || fail "manual release workflow not found at $MANUAL_RELEASE_YML"

# 1-3. The workflow runs for pull requests and for pushes to main.
PROBLEM="$(trigger_problem "$TEST_YML" || true)"
[ -z "$PROBLEM" ] || fail "test.yml: $PROBLEM"
echo "OK: test.yml runs for pull requests and for pushes to main"

# 4. The workflow keeps the name "Test", which ci-rerun.yml watches.
grep -qE '^name:[[:space:]]*Test[[:space:]]*$' "$TEST_YML" \
  || fail "test.yml must keep the workflow name Test (ci-rerun.yml watches it by name)"
echo "OK: the workflow keeps the name Test"

# 5. The push run records the checks the release runbook needs.
for job_name in "Headless smoke test" "Script test suite" "macOS validation"; do
  grep -qE "^[[:space:]]+name:[[:space:]]*${job_name}[[:space:]]*$" "$TEST_YML" \
    || fail "test.yml no longer has the '$job_name' job"
done
echo "OK: the push run records Headless smoke test, Script test suite and macOS validation"

# 6. Release triggering is unchanged.
grep -qE '^  release:[[:space:]]*$' "$RELEASE_YML" \
  || fail "release.yml must keep its release trigger"
grep -qE '^  workflow_dispatch:[[:space:]]*$' "$RELEASE_YML" \
  || fail "release.yml must keep its workflow_dispatch trigger"
grep -qE '^  workflow_dispatch:[[:space:]]*$' "$MANUAL_RELEASE_YML" \
  || fail "manual-release.yml must keep its workflow_dispatch trigger"
if grep -qE '^  push:' "$RELEASE_YML"; then
  fail "release.yml must not gain a push trigger"
fi
if grep -qE '^  push:' "$MANUAL_RELEASE_YML"; then
  fail "manual-release.yml must not gain a push trigger"
fi
echo "OK: release triggering is unchanged"

# 7. test.yml runs this guard, so it cannot be dropped silently.
grep -qF 'bash tests/test_main_push_trigger.sh' "$TEST_YML" \
  || fail "test.yml no longer runs tests/test_main_push_trigger.sh"
echo "OK: test.yml runs this guard"

# 8. Negative controls: the trigger checks must reject broken wiring, so a
#    passing guard cannot be a vacuous pass.
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

awk '
  /^  push:[[:space:]]*$/ { skip = 1; next }
  skip && (/^[^[:space:]#]/ || /^  [A-Za-z_-]+:/) { skip = 0 }
  !skip { print }
' "$TEST_YML" > "$TMP_DIR/no_push.yml"

sed -e '/^    branches:[[:space:]]*$/d' -e '/^      - main[[:space:]]*$/d' \
  "$TEST_YML" > "$TMP_DIR/bare_push.yml"

sed 's/^\([[:space:]]*\)-[[:space:]]*main[[:space:]]*$/\1- develop/' \
  "$TEST_YML" > "$TMP_DIR/other_branch.yml"

sed '/^  pull_request:[[:space:]]*$/d' "$TEST_YML" > "$TMP_DIR/no_pr.yml"

expect_rejection() {
  local label="$1" mutated="$2" problem
  problem="$(trigger_problem "$mutated" || true)"
  [ -n "$problem" ] || fail "the trigger checks accepted a workflow with $label"
  echo "OK: the trigger checks reject a workflow with $label"
}

expect_rejection "no push trigger" "$TMP_DIR/no_push.yml"
expect_rejection "a push trigger without a branches filter" "$TMP_DIR/bare_push.yml"
expect_rejection "a push trigger for another branch" "$TMP_DIR/other_branch.yml"
expect_rejection "no pull_request trigger" "$TMP_DIR/no_pr.yml"

echo "All main push trigger checks passed"

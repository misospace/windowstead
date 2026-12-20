#!/usr/bin/env bash
# CI test for release asset gating (#443).
#
# The release workflow used to upload each platform's zip from that platform's
# own export job, so a failing export still published the release with a
# silently missing platform asset (0.1.0 shipped Linux/Windows/Web, no macOS).
#
# Verifies that:
# 1. Every "gh release upload" call in release.yml lives in the publish job —
#    only publish may upload to the release. Comments are stripped from both
#    sides of that comparison, so mentioning the command in prose can neither
#    satisfy it nor break it.
# 2. The publish job needs all four export jobs.
# 3. No export job uploads to the release or mints an app token, and every
#    export job still depends on the validate job.
# 4. Every export job stages its packaged zip as a SHA-pinned workflow
#    artifact.
# 5. The publish job downloads all four staged artifacts.
# 6. The publish job uploads all four staged zips — refusing to upload
#    anything until every one of them is present — and then verifies that all
#    four assets exist on the release.
# 7. Permissions are job-scoped (#446): the workflow level grants no
#    contents:write, validate and the export jobs run with contents:read, and
#    publish alone holds contents:write.
# 8. Upload rollback (#453 + #596): if a "gh release upload" fails, a partial
#    asset set must never be left published. When the release was not already
#    complete before the run, every expected asset still attached is removed —
#    including leftovers from an earlier failed publish. When the release
#    already carried the complete verified set, a failed rerun must leave it
#    in place instead of taking live downloads offline (#596); a --clobber
#    upload that detached the asset it replaced is restored by re-uploading the
#    staged archive, and a keep-path re-check that cannot list the release must
#    fail the job loudly instead of returning success. The sweep must not
#    depend on being able to list the release's assets first, and a deletion
#    that fails must fail the job loudly instead of being ignored.
# 9. App split (#462): the workflow that opens pull requests
#    (release-please.yaml) must not mint its token from the same GitHub App
#    as the workflow that publishes the AI PR review (ai-pr-review.yaml),
#    because GitHub rejects a native APPROVE from the app that authored the
#    PR (PR #459 failed its review check with "Native approval failed." for
#    exactly this reason).
# 10. Behavioral publish simulation (#596): the upload step's extracted run
#     script is executed against a stubbed gh backed by a mock asset state,
#     asserting that a failed rerun onto a complete release leaves that set
#     intact, a detached asset is re-uploaded from the staged archive, a
#     failed first publication leaves no partial set, a normal first
#     publication attaches all four archives, and a keep-path repair that
#     leaves every archive from this run reports a consistent tag instead of
#     the mixed-build advisory.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RELEASE_YML="$REPO_ROOT/.github/workflows/release.yml"
RELEASE_PLEASE_YAML="$REPO_ROOT/.github/workflows/release-please.yaml"
AI_REVIEW_YAML="$REPO_ROOT/.github/workflows/ai-pr-review.yaml"

PLATFORMS=(linux windows macos web)

fail() {
  echo "::error::$1"
  exit 1
}

# Print the body of a single job block. A job block starts at a line matching
# "^  <jobname>:" and ends at the next line matching "^  [A-Za-z0-9_-]+:".
extract_job() {
  local job="$1"
  awk -v job="$job" '
    $0 ~ "^  " job ":[[:space:]]*$" { in_job = 1; next }
    in_job && /^  [A-Za-z0-9_-]+:[[:space:]]*$/ { in_job = 0 }
    in_job { print }
  ' "$RELEASE_YML"
}

# Print every step block of a job, each preceded by a "--- step ---" marker.
# Steps of these workflows are indented by six spaces.
extract_steps() {
  local job="$1"
  extract_job "$job" | awk '
    /^      -[[:space:]]/ { print "--- step ---" }
    { print }
  '
}

# Print every step block of a job whose text matches the given regex.
steps_with() {
  local job="$1"
  local pattern="$2"
  extract_steps "$job" | awk -v pattern="$pattern" '
    /^--- step ---$/ {
      if (buf ~ pattern) print buf
      buf = ""
      next
    }
    { buf = buf $0 "\n" }
    END { if (buf ~ pattern) print buf }
  '
}

# Print the non-comment lines of YAML/shell text read from stdin (comments
# cannot satisfy a check on their own, and must not be able to break one).
# A "#" opens a comment only at line start or after whitespace, so trailing
# comments are stripped too.
strip_comments() {
  sed -E 's/(^|[[:space:]])#.*$/\1/'
}

# Print the non-comment lines of a step block.
step_code() {
  printf '%s\n' "$1" | strip_comments
}

# Print the body of a step block's "run: |" scalar, dedented by 10 columns.
extract_run_script() {
  printf '%s\n' "$1" | awk '
    /^[[:space:]]*run:[[:space:]]*\|[[:space:]]*$/ { in_run = 1; next }
    in_run && /^[[:space:]]*$/ { print ""; next }
    in_run && !/^          / { exit }
    in_run { sub(/^          /, ""); print }
  '
}

# Print the job names listed under a job's "needs:" key. Handles both the
# inline list form and the block list form.
extract_needs() {
  local job="$1"
  extract_job "$job" | awk '
    /^[[:space:]]*needs:[[:space:]]*\[/ {
      line = $0
      sub(/^[[:space:]]*needs:[[:space:]]*\[/, "", line)
      sub(/\].*$/, "", line)
      count = split(line, items, ",")
      for (i = 1; i <= count; i++) {
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", items[i])
        if (items[i] != "") print items[i]
      }
      next
    }
    /^[[:space:]]*needs:[[:space:]]*[A-Za-z0-9_-]+[[:space:]]*$/ {
      line = $0
      sub(/^[[:space:]]*needs:[[:space:]]*/, "", line)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", line)
      print line
      next
    }
    /^[[:space:]]*needs:[[:space:]]*$/ { in_needs = 1; next }
    in_needs && /^[[:space:]]*-[[:space:]]*/ {
      item = $0
      sub(/^[[:space:]]*-[[:space:]]*/, "", item)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", item)
      print item
      next
    }
    in_needs { in_needs = 0 }
  '
}

# A pinned action reference is a 40 character commit SHA, never a tag.
is_sha_pinned() {
  printf '%s\n' "$1" | grep -q -E '@[0-9a-f]{40}([[:space:]]|$)'
}

# Print the sorted unique names of every "secrets.<NAME>" input consumed by
# an actions/create-github-app-token step in the given workflow file (the
# "with:" inputs following the "uses:" line). Comparing these sets — instead
# of grepping for one literal secret name — keeps the app-split check working
# if either secret pair is renamed later.
minted_token_secrets() {
  awk '
    /^[[:space:]]*uses:[[:space:]]*actions\/create-github-app-token@/ { in_token = 1; next }
    in_token {
      if ($0 ~ /^[[:space:]]*#/) { next }
      if ($0 !~ /^[[:space:]]+[A-Za-z0-9_-]+:/) { in_token = 0; next }
      line = $0
      while (match(line, /secrets\.[A-Za-z0-9_]+/)) {
        print substr(line, RSTART + length("secrets."), RLENGTH - length("secrets."))
        line = substr(line, RSTART + RLENGTH)
      }
    }
  ' "$1" | sort -u
}

[ -f "$RELEASE_YML" ] || fail "release workflow not found at $RELEASE_YML"

PUBLISH_BLOCK="$(extract_job publish)"
[ -n "$PUBLISH_BLOCK" ] || fail "release.yml has no publish job"

# Regression: a commented mention of the upload command — whole-line or
# trailing — must not reach check 1's counts, and real code must survive.
if printf 'run: ./build.sh # gh release upload\n# gh release upload\n' | strip_comments | grep -qF 'gh release upload'; then
  fail "strip_comments still counts a commented mention of 'gh release upload'"
fi
if ! printf 'gh release upload "$TAG" "$asset"\n' | strip_comments | grep -qF 'gh release upload'; then
  fail "strip_comments removed a real 'gh release upload' code line"
fi

# 1. Every "gh release upload" in the whole file is inside publish: only the
#    publish job may upload to the release. Both counts skip comments —
#    whole-line or trailing — so prose about the command can neither satisfy
#    the check nor break it.
UPLOAD_COUNT="$(strip_comments < "$RELEASE_YML" | grep -o -F 'gh release upload' | wc -l || true)"
[ "$UPLOAD_COUNT" -ge 1 ] \
  || fail "release.yml has no 'gh release upload' — the publish job cannot publish"
PUBLISH_UPLOAD_COUNT="$(printf '%s\n' "$PUBLISH_BLOCK" | strip_comments | grep -o -F 'gh release upload' | wc -l || true)"
[ "$UPLOAD_COUNT" -eq "$PUBLISH_UPLOAD_COUNT" ] \
  || fail "a 'gh release upload' lives outside the publish job ($UPLOAD_COUNT in the file, $PUBLISH_UPLOAD_COUNT inside it) — only publish may upload to the release"
echo "OK: every 'gh release upload' lives inside the publish job"

# 2. The publish job needs all four export jobs.
PUBLISH_NEEDS="$(extract_needs publish)"
for platform in "${PLATFORMS[@]}"; do
  if ! printf '%s\n' "$PUBLISH_NEEDS" | grep -qx "$platform"; then
    fail "the publish job does not need the $platform job (needs: $(printf '%s ' $PUBLISH_NEEDS))"
  fi
done
echo "OK: the publish job needs linux, windows, macos and web"

# 3. Export jobs must not upload to the release or mint an app token, and
#    must keep depending on the validate job.
for platform in "${PLATFORMS[@]}"; do
  PLATFORM_BLOCK="$(extract_job "$platform")"
  [ -n "$PLATFORM_BLOCK" ] || fail "release.yml has no $platform job"
  if printf '%s\n' "$PLATFORM_BLOCK" | strip_comments | grep -q -F 'gh release upload'; then
    fail "the $platform job still uploads to the release — only publish may upload"
  fi
  if printf '%s\n' "$PLATFORM_BLOCK" | grep -q -F 'actions/create-github-app-token'; then
    fail "the $platform job still mints an app token — only publish may mint one"
  fi
  PLATFORM_NEEDS="$(extract_needs "$platform")"
  if ! printf '%s\n' "$PLATFORM_NEEDS" | grep -qx 'validate'; then
    fail "the $platform job no longer needs the validate job (needs: $(printf '%s ' $PLATFORM_NEEDS))"
  fi
done
echo "OK: no export job uploads to the release or mints an app token, and each still needs validate"

# 4. Every export job stages its packaged zip as a SHA-pinned artifact.
for platform in "${PLATFORMS[@]}"; do
  STAGE_STEP="$(steps_with "$platform" 'actions/upload-artifact')"
  [ -n "$STAGE_STEP" ] || fail "the $platform job does not stage its release asset"
  if ! printf '%s\n' "$STAGE_STEP" \
    | grep -q -E "^[[:space:]]*name:[[:space:]]*windowstead-$platform[[:space:]]*$"; then
    fail "the $platform staging step does not name artifact windowstead-$platform"
  fi
  if ! printf '%s\n' "$STAGE_STEP" \
    | grep -q -E "^[[:space:]]*path:[[:space:]]*build/windowstead-$platform\.zip[[:space:]]*$"; then
    fail "the $platform staging step does not stage build/windowstead-$platform.zip"
  fi
  if ! printf '%s\n' "$STAGE_STEP" \
    | grep -q -E "^[[:space:]]*if-no-files-found:[[:space:]]*error[[:space:]]*$"; then
    fail "the $platform staging step does not fail when the packaged zip is missing"
  fi
  if ! printf '%s\n' "$STAGE_STEP" | grep -q -E '^[[:space:]]*retention-days:[[:space:]]*[0-9]+[[:space:]]*$'; then
    fail "the $platform staging step does not set a retention period for the staged artifact"
  fi
  STAGE_USES="$(printf '%s\n' "$STAGE_STEP" | grep -E '^[[:space:]]*uses:[[:space:]]*actions/upload-artifact@' || true)"
  is_sha_pinned "$STAGE_USES" \
    || fail "the $platform staging step does not pin actions/upload-artifact to a commit SHA"
done
echo "OK: every export job stages build/windowstead-<platform>.zip as a SHA-pinned artifact"

# 5. The publish job downloads all four staged artifacts.
DOWNLOAD_STEPS="$(steps_with publish 'actions/download-artifact')"
[ -n "$DOWNLOAD_STEPS" ] || fail "the publish job does not download any staged artifacts"
for platform in "${PLATFORMS[@]}"; do
  if ! printf '%s\n' "$DOWNLOAD_STEPS" \
    | grep -q -E "^[[:space:]]*name:[[:space:]]*windowstead-$platform[[:space:]]*$"; then
    fail "the publish job does not download the windowstead-$platform artifact"
  fi
done
DOWNLOAD_USES="$(printf '%s\n' "$DOWNLOAD_STEPS" | grep -E '^[[:space:]]*uses:[[:space:]]*actions/download-artifact@' || true)"
is_sha_pinned "$DOWNLOAD_USES" \
  || fail "the publish job does not pin actions/download-artifact to a commit SHA"
echo "OK: the publish job downloads all four staged artifacts"

# 6. The publish job uploads all four staged zips, checks that every one of
#    them is present before uploading anything, and then verifies the release.
UPLOAD_STEP="$(steps_with publish 'gh release upload')"
[ -n "$UPLOAD_STEP" ] || fail "the publish job has no step that uploads to the release"
UPLOAD_CODE="$(step_code "$UPLOAD_STEP")"
if ! printf '%s\n' "$UPLOAD_CODE" | grep -q -F 'gh release upload'; then
  fail "the release upload is only mentioned in a comment"
fi
if ! printf '%s\n' "$UPLOAD_CODE" | grep -q -F 'env.RELEASE_TAG'; then
  fail "the release upload does not target the release tag"
fi
for platform in "${PLATFORMS[@]}"; do
  if ! printf '%s\n' "$UPLOAD_CODE" | grep -q -F "build/assets/$platform/windowstead-$platform.zip"; then
    fail "the release upload does not upload build/assets/$platform/windowstead-$platform.zip"
  fi
done
if ! printf '%s\n' "$UPLOAD_CODE" | grep -q -F '[ ! -s "$asset" ]'; then
  fail "the release upload does not check that every staged asset is present before uploading"
fi

VERIFY_STEP="$(extract_steps publish | awk '
  /^--- step ---$/ { if (buf ~ /gh release view/ && buf ~ /EXPECTED=\(/) print buf; buf = ""; next }
  { buf = buf $0 "\n" }
  END { if (buf ~ /gh release view/ && buf ~ /EXPECTED=\(/) print buf }
')"
[ -n "$VERIFY_STEP" ] || fail "the publish job does not verify the uploaded assets"
VERIFY_CODE="$(step_code "$VERIFY_STEP")"
if ! printf '%s\n' "$VERIFY_CODE" | grep -q -F 'gh release view'; then
  fail "the asset verification is only mentioned in a comment"
fi
if printf '%s\n' "$VERIFY_CODE" | grep -q -F 'gh release upload'; then
  fail "the upload and the asset verification must be separate steps"
fi
for platform in "${PLATFORMS[@]}"; do
  if ! printf '%s\n' "$VERIFY_CODE" \
    | grep -q -E "(^|[^A-Za-z0-9/._-])windowstead-$platform\.zip([^A-Za-z0-9._-]|$)"; then
    fail "the publish job does not check the windowstead-$platform.zip asset"
  fi
done

# The upload step's rollback also lists release assets, so the verification
# step is identified by its EXPECTED=( asset-name array, and its view must
# come after the upload.
UPLOAD_LINE="$(printf '%s\n' "$PUBLISH_BLOCK" | grep -n -F 'gh release upload' | head -n1 | cut -d: -f1)"
VERIFY_LINE="$(printf '%s\n' "$PUBLISH_BLOCK" | grep -n 'EXPECTED=(' | head -n1 | cut -d: -f1)"
[ -n "$UPLOAD_LINE" ] || fail "could not locate the upload step in the publish job"
[ -n "$VERIFY_LINE" ] || fail "could not locate the asset verification step in the publish job"
[ "$VERIFY_LINE" -gt "$UPLOAD_LINE" ] \
  || fail "the publish job verifies assets (line $VERIFY_LINE) before uploading them (line $UPLOAD_LINE)"
echo "OK: the publish job uploads all four staged zips and verifies the release assets"

# 7. Permissions are job-scoped: no workflow-level contents:write, validate
#    and the export jobs run with contents:read, and publish alone holds
#    contents:write. The app-token step's "permission-contents: write" is a
#    different key and must not trip the "contents:" checks below, so every
#    match is anchored at the start of the key.
HEADER_SECTION="$(awk '/^jobs:/{exit} {print}' "$RELEASE_YML")"
if printf '%s\n' "$HEADER_SECTION" | grep -q -E '^[[:space:]]*contents:[[:space:]]*write[[:space:]]*$'; then
  fail "release.yml still grants contents:write at the workflow level"
fi
echo "OK: the workflow level does not grant contents:write"

for job in validate "${PLATFORMS[@]}"; do
  JOB_BLOCK="$(extract_job "$job")"
  [ -n "$JOB_BLOCK" ] || fail "release.yml has no $job job"
  if ! printf '%s\n' "$JOB_BLOCK" | grep -q -E '^[[:space:]]+contents:[[:space:]]*read[[:space:]]*$'; then
    fail "the $job job does not run with contents:read"
  fi
  if printf '%s\n' "$JOB_BLOCK" | grep -q -E '^[[:space:]]+contents:[[:space:]]*write[[:space:]]*$'; then
    fail "the $job job must not hold contents:write"
  fi
done
echo "OK: validate and the export jobs run with contents:read"

if ! printf '%s\n' "$PUBLISH_BLOCK" | grep -q -E '^[[:space:]]+contents:[[:space:]]*write[[:space:]]*$'; then
  fail "the publish job does not hold contents:write"
fi
WRITE_HOLDERS=0
for job in validate "${PLATFORMS[@]}" publish; do
  JOB_BLOCK="$(extract_job "$job")"
  if printf '%s\n' "$JOB_BLOCK" | grep -q -E '^[[:space:]]+contents:[[:space:]]*write[[:space:]]*$'; then
    WRITE_HOLDERS=$((WRITE_HOLDERS + 1))
  fi
done
[ "$WRITE_HOLDERS" -eq 1 ] \
  || fail "expected exactly 1 job holding contents:write, found $WRITE_HOLDERS"
echo "OK: publish is the only job holding contents:write"

# 8. Rollback wiring (#453): when a "gh release upload" fails, every expected
#    asset still attached to the release is removed — including pre-existing
#    assets left by an earlier failed publish — so a partial asset set is
#    never left published.
ROLLBACK_STEP="$(steps_with publish 'gh release delete-asset')"
[ -n "$ROLLBACK_STEP" ] \
  || fail "the publish job never removes already-uploaded assets when an upload fails"
ROLLBACK_CODE="$(step_code "$ROLLBACK_STEP")"
if ! printf '%s\n' "$ROLLBACK_CODE" | grep -q -F 'gh release delete-asset'; then
  fail "the asset rollback is only mentioned in a comment, not in code"
fi
if ! printf '%s\n' "$ROLLBACK_CODE" | grep -q -F 'gh release upload'; then
  fail "the asset rollback is not wired into the step that uploads release assets"
fi
# The uploads must be failure-guarded so the rollback runs on a failed upload.
if ! printf '%s\n' "$ROLLBACK_CODE" | grep -q -E 'if ! gh release upload|trap [^ ]+.*ERR'; then
  fail "the upload loop is not guarded on failure — a failed upload would skip the rollback"
fi
# The step must snapshot the release's assets before uploading anything, so
# the rollback can tell this attempt's uploads apart from a complete set
# published by an earlier run (#596).
if ! printf '%s\n' "$ROLLBACK_CODE" | grep -q -F -- '--json assets' \
  || ! printf '%s\n' "$ROLLBACK_CODE" | grep -q -F '.assets[].name'; then
  fail "the upload step does not list the release's current assets — the rollback could not tell a rerun onto an already-complete release apart from a first publish"
fi
if ! printf '%s\n' "$ROLLBACK_CODE" | grep -q -F 'basename "$asset"'; then
  fail "the rollback does not enumerate the expected asset names — it could not remove every asset a failed publish left behind"
fi
# The delete must be non-interactive, or gh would prompt on a CI runner.
if ! printf '%s\n' "$ROLLBACK_CODE" | grep -q -F -- '--yes'; then
  fail "gh release delete-asset is missing --yes — it would prompt on a CI runner"
fi
# The pre-upload snapshot must precede the first upload, and the sweep's
# verification listing must come after its deletes: deletion must not depend
# on a successful listing, or a failed listing would skip the sweep and leave
# a partial asset set published.
SNAPSHOT_LINE="$(printf '%s\n' "$ROLLBACK_CODE" | grep -n -F -- '--json assets' | head -n1 | cut -d: -f1)"
UPLOAD_FIRST_LINE="$(printf '%s\n' "$ROLLBACK_CODE" | grep -n -F 'gh release upload' | head -n1 | cut -d: -f1)"
DELETE_LINE="$(printf '%s\n' "$ROLLBACK_CODE" | grep -n -F 'gh release delete-asset' | head -n1 | cut -d: -f1)"
VERIFY_LIST_LINE="$(printf '%s\n' "$ROLLBACK_CODE" | grep -n -F -- '--json assets' | tail -n1 | cut -d: -f1)"
[ -n "$SNAPSHOT_LINE" ] || fail "could not locate the pre-upload asset snapshot in the upload step"
[ -n "$UPLOAD_FIRST_LINE" ] || fail "could not locate the release upload call in the upload step"
[ -n "$DELETE_LINE" ] || fail "could not locate the delete-asset call in the upload step"
[ -n "$VERIFY_LIST_LINE" ] || fail "could not locate the verification asset listing in the upload step"
[ "$SNAPSHOT_LINE" -lt "$UPLOAD_FIRST_LINE" ] \
  || fail "the upload step uploads before snapshotting the release's assets — a failed rerun could not protect an already-complete asset set"
[ "$DELETE_LINE" -lt "$VERIFY_LIST_LINE" ] \
  || fail "the rollback deletes only after a successful asset listing — a failed listing would skip the sweep and leave a partial asset set published"
# A failed deletion is not ignored: after the sweep, the release's actual
# asset list is checked and anything still attached fails the job loudly.
if ! printf '%s\n' "$ROLLBACK_CODE" | grep -q -F 'still attached'; then
  fail "the rollback ignores failed deletions — an asset that survives the sweep must fail the job loudly"
fi
echo "OK: a failed upload rolls back every expected asset on the release and verifies the sweep"

# 9. The PR-authoring app must differ from the PR-reviewing app (#462).
#    GitHub rejects a native APPROVE when the reviewing app authored the PR,
#    and pr-reviewer-action v3.x no longer has an allow-approve escape hatch,
#    so the only protection is that the two workflows mint tokens from
#    different apps. Compare the secret-name sets each workflow feeds to
#    create-github-app-token: any overlap means the same app is used twice.
[ -f "$RELEASE_PLEASE_YAML" ] \
  || fail "PR-authoring workflow not found at $RELEASE_PLEASE_YAML"
[ -f "$AI_REVIEW_YAML" ] \
  || fail "review workflow not found at $AI_REVIEW_YAML"

RP_TOKEN_SECRETS="$(minted_token_secrets "$RELEASE_PLEASE_YAML")"
REVIEW_TOKEN_SECRETS="$(minted_token_secrets "$AI_REVIEW_YAML")"
[ -n "$RP_TOKEN_SECRETS" ] \
  || fail "release-please.yaml mints no GitHub App token — the app-split check cannot run"
[ -n "$REVIEW_TOKEN_SECRETS" ] \
  || fail "ai-pr-review.yaml mints no GitHub App token — the app-split check cannot run"

SHARED_APP_SECRETS="$(comm -12 \
  <(printf '%s\n' "$RP_TOKEN_SECRETS") \
  <(printf '%s\n' "$REVIEW_TOKEN_SECRETS"))"
[ -z "$SHARED_APP_SECRETS" ] \
  || fail "release-please.yaml and ai-pr-review.yaml mint their tokens from the same GitHub App (shared secrets: $(printf '%s ' $SHARED_APP_SECRETS)) — the reviewer app would author the PR it reviews and the native APPROVE would fail (see PR #459)"

echo "OK: the PR-authoring workflow and the review workflow mint tokens from different GitHub Apps"

# 10. Behavioral publish simulation (#596): execute the upload step's real
#     script against a stubbed gh whose release state is a plain file of
#     attached asset names.
UPLOAD_SCRIPT="$(extract_run_script "$UPLOAD_STEP" | sed 's/\${{ env\.RELEASE_TAG }}/$RELEASE_TAG/g')"
[ -n "$UPLOAD_SCRIPT" ] || fail "could not extract the upload step's run script"
if printf '%s\n' "$UPLOAD_SCRIPT" | grep -q -F '${{'; then
  fail "the extracted upload script still contains a workflow expression the harness cannot evaluate"
fi

SIM="$(mktemp -d "${TMPDIR:-/tmp}/windowstead-release-sim.XXXXXX")"
trap 'rm -rf "$SIM"' EXIT
printf '%s\n' "$UPLOAD_SCRIPT" > "$SIM/upload_step.sh"
for platform in "${PLATFORMS[@]}"; do
  mkdir -p "$SIM/build/assets/$platform"
  printf 'stub archive\n' > "$SIM/build/assets/$platform/windowstead-$platform.zip"
done

cat > "$SIM/gh" <<'STUB'
#!/usr/bin/env bash
# Fake GitHub CLI: attached asset names live one per line in $FAKE_GH_STATE,
# every call is journaled to $FAKE_GH_LOG, and the FAKE_GH_* knobs inject
# failures.
set -u
printf '%s\n' "$*" >> "$FAKE_GH_LOG"
if [ "${1:-}" != "release" ]; then
  echo "stub gh: unsupported command: $*" >&2
  exit 2
fi
shift
action="${1:-}"
shift
case "$action" in
  view)
    if [ "${FAKE_GH_VIEW_FAIL:-0}" = "1" ]; then
      echo "stub gh: asset listing failed" >&2
      exit 1
    fi
    # FAKE_GH_VIEW_FAIL_FROM fails listings from its call onward, so a case
    # can keep the pre-upload snapshot and fail a later re-check.
    if [ -n "${FAKE_GH_VIEW_FAIL_FROM:-}" ]; then
      views="$(grep -c '^release view' "$FAKE_GH_LOG" || true)"
      if [ "$views" -ge "$FAKE_GH_VIEW_FAIL_FROM" ]; then
        echo "stub gh: asset listing failed" >&2
        exit 1
      fi
    fi
    [ -f "$FAKE_GH_STATE" ] && cat "$FAKE_GH_STATE"
    ;;
  upload)
    # Remaining args: TAG FILE --clobber --repo REPO
    name="$(basename "${2:-}")"
    fail_upload=0
    if printf '%s\n' "${FAKE_GH_UPLOAD_FAIL:-}" | grep -qxF -e "$name"; then
      if [ "${FAKE_GH_UPLOAD_FAIL_ONCE:-0}" = "1" ]; then
        # Fail-once journal: a name that already failed earlier in the case
        # succeeds now, modelling a transient upload error.
        if [ -f "$FAKE_GH_FAIL_ONCE" ] && grep -qxF -e "$name" "$FAKE_GH_FAIL_ONCE"; then
          fail_upload=0
        else
          { [ -f "$FAKE_GH_FAIL_ONCE" ] && cat "$FAKE_GH_FAIL_ONCE"; echo "$name"; } > "$FAKE_GH_FAIL_ONCE.tmp"
          mv "$FAKE_GH_FAIL_ONCE.tmp" "$FAKE_GH_FAIL_ONCE"
          fail_upload=1
        fi
      else
        fail_upload=1
      fi
    fi
    if [ "$fail_upload" -eq 1 ]; then
      # --clobber can detach the asset it replaces before the upload fails.
      if [ "${FAKE_GH_DETACH_ON_FAIL:-0}" = "1" ] && [ -f "$FAKE_GH_STATE" ]; then
        grep -vxF -e "$name" "$FAKE_GH_STATE" > "$FAKE_GH_STATE.tmp" || true
        mv "$FAKE_GH_STATE.tmp" "$FAKE_GH_STATE"
      fi
      echo "stub gh: upload of $name failed" >&2
      exit 1
    fi
    { [ -f "$FAKE_GH_STATE" ] && grep -vxF -e "$name" "$FAKE_GH_STATE" || true; echo "$name"; } > "$FAKE_GH_STATE.tmp"
    mv "$FAKE_GH_STATE.tmp" "$FAKE_GH_STATE"
    ;;
  delete-asset)
    # Remaining args: TAG NAME --yes --repo REPO
    name="${2:-}"
    if [ -f "$FAKE_GH_STATE" ] && grep -qxF -e "$name" "$FAKE_GH_STATE"; then
      grep -vxF -e "$name" "$FAKE_GH_STATE" > "$FAKE_GH_STATE.tmp" || true
      mv "$FAKE_GH_STATE.tmp" "$FAKE_GH_STATE"
    else
      echo "stub gh: $name is not attached" >&2
      exit 1
    fi
    ;;
  *)
    echo "stub gh: unsupported release subcommand: $action" >&2
    exit 2
    ;;
esac
STUB
chmod +x "$SIM/gh"

ALL_ASSETS=(
  "windowstead-linux.zip"
  "windowstead-windows.zip"
  "windowstead-macos.zip"
  "windowstead-web.zip"
)

seed_state() {
  : > "$SIM/state"
  local asset
  for asset in "$@"; do
    printf '%s\n' "$asset" >> "$SIM/state"
  done
}

run_publish_case() {
  local case_name="$1" expect="$2" rc=0
  : > "$SIM/log"
  rm -f "$SIM/fail_once"
  (
    cd "$SIM"
    PATH="$SIM:$PATH" \
    RELEASE_TAG="0.0.0-test" \
    GITHUB_REPOSITORY="misospace/windowstead" \
    GH_TOKEN="stub-token" \
    FAKE_GH_STATE="$SIM/state" \
    FAKE_GH_LOG="$SIM/log" \
    FAKE_GH_FAIL_ONCE="$SIM/fail_once" \
    bash "$SIM/upload_step.sh" > "$SIM/stdout" 2> "$SIM/stderr"
  ) || rc=$?
  case "$expect" in
    zero)
      [ "$rc" -eq 0 ] \
        || fail "$case_name: expected exit 0, got $rc (stderr: $(tr '\n' ' ' < "$SIM/stderr"))"
      ;;
    nonzero)
      [ "$rc" -ne 0 ] || fail "$case_name: expected the publish to fail, but the step exited 0"
      ;;
    *) fail "$case_name: harness bug, unknown expectation '$expect'" ;;
  esac
}

assert_state() {
  local case_name="$1" want got
  shift
  want="$( [ "$#" -eq 0 ] || printf '%s\n' "$@" | sort )"
  got="$(sort "$SIM/state" 2>/dev/null || true)"
  [ "$got" = "$want" ] \
    || fail "$case_name: expected release assets [$(printf '%s ' "$@")], state holds [$(tr '\n' ' ' < "$SIM/state")]"
}

# A rerun against a release that already has the complete verified set keeps
# that set attached even when the very first upload fails before writing.
seed_state "${ALL_ASSETS[@]}"
export FAKE_GH_UPLOAD_FAIL="windowstead-linux.zip" FAKE_GH_UPLOAD_FAIL_ONCE=0 FAKE_GH_DETACH_ON_FAIL=0 FAKE_GH_VIEW_FAIL=0 FAKE_GH_VIEW_FAIL_FROM=""
run_publish_case "failed rerun onto a complete release" nonzero
assert_state "failed rerun onto a complete release" "${ALL_ASSETS[@]}"
grep -qF 'already carried the complete asset set' "$SIM/stdout" \
  || fail "failed rerun onto a complete release: the rollback deleted instead of keeping the published set"
if grep -qF 'now come from this run' "$SIM/stdout"; then
  fail "failed rerun onto a complete release: reported a tag mixing two builds although no archive was replaced"
fi
echo "OK: a failed rerun onto a complete release leaves the published asset set intact"

# The same rerun failing mid-loop, after --clobber already replaced one
# archive, still leaves all four assets attached.
seed_state "${ALL_ASSETS[@]}"
export FAKE_GH_UPLOAD_FAIL="windowstead-windows.zip" FAKE_GH_UPLOAD_FAIL_ONCE=0 FAKE_GH_DETACH_ON_FAIL=0 FAKE_GH_VIEW_FAIL=0 FAKE_GH_VIEW_FAIL_FROM=""
run_publish_case "mid-loop failed rerun onto a complete release" nonzero
assert_state "mid-loop failed rerun onto a complete release" "${ALL_ASSETS[@]}"
grep -qF '1 of 4 archives on 0.0.0-test now come from this run' "$SIM/stdout" \
  || fail "mid-loop failed rerun onto a complete release: the tag left serving this build's linux archive and the previous build's rest was not reported"
echo "OK: a mid-loop failed rerun onto a complete release keeps all four assets attached"

# A failed --clobber upload that detached the asset it replaced keeps the
# rest in place and names the gap loudly when the re-upload of the staged
# archive fails too.
seed_state "${ALL_ASSETS[@]}"
export FAKE_GH_UPLOAD_FAIL="windowstead-macos.zip" FAKE_GH_UPLOAD_FAIL_ONCE=0 FAKE_GH_DETACH_ON_FAIL=1 FAKE_GH_VIEW_FAIL=0 FAKE_GH_VIEW_FAIL_FROM=""
run_publish_case "rerun upload that detached a live asset" nonzero
assert_state "rerun upload that detached a live asset" \
  windowstead-linux.zip windowstead-windows.zip windowstead-web.zip
grep -qF 'windowstead-macos.zip was detached by the failed upload and could not be re-uploaded' "$SIM/stdout" \
  || fail "the rollback did not name the asset a failed upload detached and could not re-upload"
echo "OK: a rerun that detaches a live asset keeps the rest and reports the unrestored gap"

# A transient upload error that detached a live asset is repaired by the
# keep path: the staged archive is re-uploaded, so the full set stays
# attached even though the run still fails loudly.
seed_state "${ALL_ASSETS[@]}"
export FAKE_GH_UPLOAD_FAIL="windowstead-macos.zip" FAKE_GH_UPLOAD_FAIL_ONCE=1 FAKE_GH_DETACH_ON_FAIL=1 FAKE_GH_VIEW_FAIL=0 FAKE_GH_VIEW_FAIL_FROM=""
run_publish_case "rerun upload that detached a live asset, re-upload succeeds" nonzero
assert_state "rerun upload that detached a live asset, re-upload succeeds" "${ALL_ASSETS[@]}"
grep -qF 'windowstead-macos.zip was detached by the failed upload — re-uploaded the staged asset' "$SIM/stdout" \
  || fail "the keep path did not re-upload the asset a failed upload detached from a complete release"
if grep -qF 'could not be re-uploaded' "$SIM/stdout"; then
  fail "the keep path reported a gap even though the re-upload restored the detached asset"
fi
grep -qF '3 of 4 archives on 0.0.0-test now come from this run' "$SIM/stdout" \
  || fail "the keep path did not count the archive it re-uploaded among the ones now serving this build"
echo "OK: a detached asset is re-uploaded from the staged archive instead of leaving a partial set"

# A transient failure on the last archive that the keep path fully repairs
# leaves every expected archive from this run, so the tag is consistent and
# the mixed-build advisory must not fire.
seed_state "${ALL_ASSETS[@]}"
export FAKE_GH_UPLOAD_FAIL="windowstead-web.zip" FAKE_GH_UPLOAD_FAIL_ONCE=1 FAKE_GH_DETACH_ON_FAIL=1 FAKE_GH_VIEW_FAIL=0 FAKE_GH_VIEW_FAIL_FROM=""
run_publish_case "rerun whose keep-path repair replaces every archive" nonzero
assert_state "rerun whose keep-path repair replaces every archive" "${ALL_ASSETS[@]}"
grep -qF '4 of 4 archives on 0.0.0-test now come from this run' "$SIM/stdout" \
  || fail "the keep path did not report the fully repaired tag"
if grep -qF 'the rest may come from one or more earlier builds' "$SIM/stdout"; then
  fail "the keep path advised re-publishing although every archive on the tag now comes from this run"
fi
echo "OK: a fully repaired keep path reports a consistent tag instead of a mixed build"

# When the keep path's post-failure listing itself fails, the step must not
# treat the release as confirmed healthy: the caller's "could not confirm"
# error has to fire.
seed_state "${ALL_ASSETS[@]}"
export FAKE_GH_UPLOAD_FAIL="windowstead-linux.zip" FAKE_GH_UPLOAD_FAIL_ONCE=0 FAKE_GH_DETACH_ON_FAIL=0 FAKE_GH_VIEW_FAIL=0 FAKE_GH_VIEW_FAIL_FROM=2
run_publish_case "keep path whose post-failure listing fails" nonzero
assert_state "keep path whose post-failure listing fails" "${ALL_ASSETS[@]}"
grep -qF 'could not be listed after the failed upload' "$SIM/stdout" \
  || fail "the keep path did not report the failed post-failure listing"
grep -qF 'Rollback could not confirm a healthy release' "$SIM/stdout" \
  || fail "the keep path returned success after an unlistable post-failure check, suppressing the caller's error"
echo "OK: a keep path whose post-failure listing fails still reports an unconfirmed release"

# A first publication that fails part-way must leave no partial set (#453).
seed_state
export FAKE_GH_UPLOAD_FAIL="windowstead-windows.zip" FAKE_GH_UPLOAD_FAIL_ONCE=0 FAKE_GH_DETACH_ON_FAIL=0 FAKE_GH_VIEW_FAIL=0 FAKE_GH_VIEW_FAIL_FROM=""
run_publish_case "failed first publication" nonzero
assert_state "failed first publication"
echo "OK: a failed first publication leaves no partial asset set"

# A rerun onto a release left partial by an earlier failed publish still
# sweeps the leftovers when it fails too (#453).
seed_state windowstead-linux.zip windowstead-windows.zip
export FAKE_GH_UPLOAD_FAIL="windowstead-windows.zip" FAKE_GH_UPLOAD_FAIL_ONCE=0 FAKE_GH_DETACH_ON_FAIL=0 FAKE_GH_VIEW_FAIL=0 FAKE_GH_VIEW_FAIL_FROM=""
run_publish_case "failed rerun onto a partial release" nonzero
assert_state "failed rerun onto a partial release"
echo "OK: a failed rerun onto a partial release sweeps the leftover assets"

# A normal first-time successful publish attaches all four archives.
seed_state
export FAKE_GH_UPLOAD_FAIL="" FAKE_GH_UPLOAD_FAIL_ONCE=0 FAKE_GH_DETACH_ON_FAIL=0 FAKE_GH_VIEW_FAIL=0 FAKE_GH_VIEW_FAIL_FROM=""
run_publish_case "first successful publication" zero
assert_state "first successful publication" "${ALL_ASSETS[@]}"
echo "OK: a normal first publication attaches all four archives"

# When the pre-upload snapshot cannot be listed, the step must refuse to
# upload at all instead of sweeping blind over a possibly-live release.
seed_state "${ALL_ASSETS[@]}"
export FAKE_GH_UPLOAD_FAIL="" FAKE_GH_UPLOAD_FAIL_ONCE=0 FAKE_GH_DETACH_ON_FAIL=0 FAKE_GH_VIEW_FAIL=1 FAKE_GH_VIEW_FAIL_FROM=""
run_publish_case "unlistable release refuses upload" nonzero
assert_state "unlistable release refuses upload" "${ALL_ASSETS[@]}"
if grep -qF 'release upload' "$SIM/log"; then
  fail "the step uploaded to a release whose existing assets it could not list"
fi
echo "OK: an unlistable release is refused before any upload touches it"

echo "All release asset gating checks passed"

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
#    anything until every one of them is present — and then verifies all four
#    assets on the release by content digest against this run's staged
#    archives (#603), gating on whether the release was already complete
#    before the run. When the upload step exited before exporting that
#    snapshot, verification reports its skipped verdict instead of blaming an
#    untouched release for this run's bytes.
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
# 10. Behavioral publish simulation (#596 + #603): the upload and verification
#     steps' extracted run scripts are executed against a stubbed gh backed by a
#     mock asset state of "name + digest + backing file" lines, so attached
#     archives carry content digests, serve downloadable bytes, and a
#     mixed-build release is reachable. An asset the listing exposes no digest
#     for must be verified by hashing the downloaded archive. The simulation
#     also asserts that a failed rerun onto a complete release leaves that set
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

# Content verification (#603): names cannot tell which build an attached
# archive came from, so the verification step must compare each asset's
# content digest against this run's staged archive, and must know whether the
# release was already complete before the run to gate keep-path mismatches.
if ! printf '%s\n' "$UPLOAD_STEP" | grep -q -E '^[[:space:]]*id:[[:space:]]*upload-assets[[:space:]]*$'; then
  fail "the upload step has no id for the verification step to read its outputs from"
fi
if ! printf '%s\n' "$UPLOAD_CODE" | grep -q -F 'complete_before'; then
  fail "the upload step does not export whether the release was already complete before this run"
fi
if ! printf '%s\n' "$UPLOAD_CODE" | grep -q -F '$GITHUB_OUTPUT'; then
  fail "the upload step's pre-run completeness is not published as a step output"
fi
if ! printf '%s\n' "$VERIFY_STEP" | grep -q -F 'steps.upload-assets.outputs.complete_before'; then
  fail "the verification step does not read whether the release was already complete before this run"
fi
if ! printf '%s\n' "$VERIFY_CODE" | grep -q -F '.digest'; then
  fail "the verification step does not read the release assets' content digests"
fi
if ! printf '%s\n' "$VERIFY_CODE" | grep -q -F 'sha256sum'; then
  fail "the verification step does not hash this run's staged archives"
fi
if ! printf '%s\n' "$VERIFY_CODE" | grep -q -F 'gh release download'; then
  fail "the verification step has no download fallback for assets the listing exposes no digest for"
fi
for platform in "${PLATFORMS[@]}"; do
  if ! printf '%s\n' "$VERIFY_CODE" | grep -q -F "build/assets/$platform/windowstead-$platform.zip"; then
    fail "the verification step does not compare the release against build/assets/$platform/windowstead-$platform.zip"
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

# 10. Behavioral publish simulation (#596 + #603): execute the upload and
#     verification steps' real scripts against a stubbed gh whose release
#     state is a file of "name<TAB>digest" lines, so attached archives carry
#     content digests and a mixed-build release is reachable.
UPLOAD_SCRIPT="$(extract_run_script "$UPLOAD_STEP" | sed 's/\${{ env\.RELEASE_TAG }}/$RELEASE_TAG/g')"
[ -n "$UPLOAD_SCRIPT" ] || fail "could not extract the upload step's run script"
VERIFY_SCRIPT="$(extract_run_script "$VERIFY_STEP" \
  | sed -e 's/\${{ env\.RELEASE_TAG }}/$RELEASE_TAG/g' \
        -e 's/\${{ steps\.upload-assets\.outputs\.complete_before }}/$COMPLETE_BEFORE/g')"
[ -n "$VERIFY_SCRIPT" ] || fail "could not extract the verification step's run script"
if printf '%s\n' "$UPLOAD_SCRIPT" | grep -q -F '${{'; then
  fail "the extracted upload script still contains a workflow expression the harness cannot evaluate"
fi
if printf '%s\n' "$VERIFY_SCRIPT" | grep -q -F '${{'; then
  fail "the extracted verification script still contains a workflow expression the harness cannot evaluate"
fi

SIM="$(mktemp -d "${TMPDIR:-/tmp}/windowstead-release-sim.XXXXXX")"
trap 'rm -rf "$SIM"' EXIT
printf '%s\n' "$UPLOAD_SCRIPT" > "$SIM/upload_step.sh"
printf '%s\n' "$VERIFY_SCRIPT" > "$SIM/verify_step.sh"
for platform in "${PLATFORMS[@]}"; do
  mkdir -p "$SIM/build/assets/$platform"
  printf 'stub archive from this build: %s\n' "$platform" \
    > "$SIM/build/assets/$platform/windowstead-$platform.zip"
done

cat > "$SIM/gh" <<'STUB'
#!/usr/bin/env bash
# Fake GitHub CLI: attached assets live one per line in $FAKE_GH_STATE as
# "name<TAB>digest<TAB>backing-file" (the backing file holds the bytes a
# download would serve), every call is journaled to $FAKE_GH_LOG, and the
# FAKE_GH_* knobs inject failures.
set -u
printf '%s\n' "$*" >> "$FAKE_GH_LOG"
if [ "${1:-}" != "release" ]; then
  echo "stub gh: unsupported command: $*" >&2
  exit 2
fi
shift
action="${1:-}"
shift
has_name() {
  [ -f "$FAKE_GH_STATE" ] &&
    awk -F '\t' -v n="$1" '$1 == n { found = 1 } END { exit !found }' "$FAKE_GH_STATE"
}
remove_name() {
  awk -F '\t' -v n="$1" '$1 != n' "$FAKE_GH_STATE" > "$FAKE_GH_STATE.tmp"
  mv "$FAKE_GH_STATE.tmp" "$FAKE_GH_STATE"
}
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
    [ -s "$FAKE_GH_STATE" ] || exit 0
    # Serve the two --jq filters the workflow uses, nothing else.
    filter=""
    while [ "$#" -gt 0 ]; do
      if [ "$1" = "--jq" ] && [ "$#" -gt 1 ]; then filter="$2"; shift 2; else shift; fi
    done
    case "$filter" in
      *'.assets[].name'*) cut -f1 "$FAKE_GH_STATE" ;;
      *) awk -F '\t' '{ printf "%s\t%s\n", $1, $2 }' "$FAKE_GH_STATE" ;;
    esac
    ;;
  upload)
    # Remaining args: TAG FILE --clobber --repo REPO
    file="${2:-}"
    name="$(basename "$file")"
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
      if [ "${FAKE_GH_DETACH_ON_FAIL:-0}" = "1" ] && has_name "$name"; then
        remove_name "$name"
      fi
      echo "stub gh: upload of $name failed" >&2
      exit 1
    fi
    if has_name "$name" && printf '%s\n' "${FAKE_GH_STALE_SUCCESS:-}" | grep -qxF -e "$name"; then
      # The mixed-build state #603 must catch: the upload reports success
      # but the release keeps serving the earlier build's bytes.
      echo "stub gh: $name kept its old bytes despite a successful upload" >&2
      exit 0
    fi
    digest="sha256:$(sha256sum "$file" | cut -d' ' -f1)"
    { [ -f "$FAKE_GH_STATE" ] && awk -F '\t' -v n="$name" '$1 != n' "$FAKE_GH_STATE"
      printf '%s\t%s\t%s\n' "$name" "$digest" "$file"; } > "$FAKE_GH_STATE.tmp"
    mv "$FAKE_GH_STATE.tmp" "$FAKE_GH_STATE"
    ;;
  download)
    # Remaining args: TAG --repo REPO --pattern NAME --dir DIR --clobber
    pattern="" dir=""
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --pattern) pattern="${2:-}"; shift 2 ;;
        --dir) dir="${2:-}"; shift 2 ;;
        *) shift ;;
      esac
    done
    backing="$(awk -F '\t' -v n="$pattern" '$1 == n { print $3; exit }' \
      "${FAKE_GH_STATE:-/dev/null}" 2>/dev/null || true)"
    if [ -z "$backing" ] || [ ! -s "$backing" ]; then
      echo "stub gh: no asset found matching $pattern" >&2
      exit 1
    fi
    cp "$backing" "$dir/$pattern"
    ;;
  delete-asset)
    # Remaining args: TAG NAME --yes --repo REPO
    name="${2:-}"
    if has_name "$name"; then
      remove_name "$name"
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

# Stands for an archive an earlier build attached and this run did not
# replace: its bytes differ from every staged stub archive.
OLD_DIGEST="sha256:1111111111111111111111111111111111111111111111111111111111111111"
for name in "${ALL_ASSETS[@]}"; do
  printf 'stale archive from an earlier build: %s\n' "$name" > "$SIM/old-$name"
done

# Seed the mock release state. Each argument is "NAME" (attached with
# OLD_DIGEST and served from an earlier-build backing file), "NAME=DIGEST"
# (an empty DIGEST models an asset the listing reports no digest for), or
# "NAME=DIGEST=FILE" to serve specific bytes on download.
seed_state() {
  : > "$SIM/state"
  local entry name rest digest backing
  for entry in "$@"; do
    name="${entry%%=*}"
    rest="${entry#*=}"
    if [ "$name" = "$entry" ]; then
      digest="$OLD_DIGEST"
      backing="$SIM/old-$name"
    else
      digest="${rest%%=*}"
      backing="${rest#*=}"
      if [ "$digest" = "$rest" ]; then backing="$SIM/old-$name"; fi
    fi
    printf '%s\t%s\t%s\n' "$name" "$digest" "$backing" >> "$SIM/state"
  done
}

# Run the upload step, then the verification step (if: always() follows the
# upload in the real workflow). The case fails if either step fails; the
# verification step's verdict is read from the upload step's exported
# complete_before output, exactly like the workflow's steps context.
run_publish_case() {
  local case_name="$1" expect="$2" upload_rc=0 verify_rc=0 rc complete_before
  : > "$SIM/log"
  rm -f "$SIM/fail_once"
  : > "$SIM/output"
  (
    cd "$SIM"
    PATH="$SIM:$PATH" \
    RELEASE_TAG="0.0.0-test" \
    GITHUB_REPOSITORY="misospace/windowstead" \
    GH_TOKEN="stub-token" \
    GITHUB_OUTPUT="$SIM/output" \
    FAKE_GH_STATE="$SIM/state" \
    FAKE_GH_LOG="$SIM/log" \
    FAKE_GH_FAIL_ONCE="$SIM/fail_once" \
    bash "$SIM/upload_step.sh" > "$SIM/stdout" 2> "$SIM/stderr"
  ) || upload_rc=$?
  complete_before="$(grep '^complete_before=' "$SIM/output" | tail -n1 | cut -d= -f2- || true)"
  (
    cd "$SIM"
    PATH="$SIM:$PATH" \
    RELEASE_TAG="0.0.0-test" \
    GITHUB_REPOSITORY="misospace/windowstead" \
    GH_TOKEN="stub-token" \
    COMPLETE_BEFORE="$complete_before" \
    FAKE_GH_STATE="$SIM/state" \
    FAKE_GH_LOG="$SIM/log" \
    bash "$SIM/verify_step.sh" >> "$SIM/stdout" 2>> "$SIM/stderr"
  ) || verify_rc=$?
  rc="$upload_rc"
  if [ "$rc" -eq 0 ]; then rc="$verify_rc"; fi
  case "$expect" in
    zero)
      [ "$rc" -eq 0 ] \
        || fail "$case_name: expected exit 0, got $rc (stderr: $(tr '\n' ' ' < "$SIM/stderr"))"
      ;;
    nonzero)
      [ "$rc" -ne 0 ] \
        || fail "$case_name: expected the publish to fail, but both publish steps exited 0"
      ;;
    *) fail "$case_name: harness bug, unknown expectation '$expect'" ;;
  esac
}

assert_state() {
  local case_name="$1" want got
  shift
  want="$( [ "$#" -eq 0 ] || printf '%s\n' "$@" | sort )"
  got="$( [ -s "$SIM/state" ] && cut -f1 "$SIM/state" | sort || true )"
  [ "$got" = "$want" ] \
    || fail "$case_name: expected release assets [$(printf '%s ' "$@")], state holds [$(tr '\n' ' ' < "$SIM/state" 2>/dev/null)]"
}

# Assert the release serves the given digest for one asset name.
assert_serving() {
  local case_name="$1" name="$2" want="$3" got
  got="$(awk -F '\t' -v n="$name" '$1 == n { print $2; exit }' "$SIM/state" 2>/dev/null || true)"
  [ "$got" = "$want" ] \
    || fail "$case_name: expected $name to serve [$want], state holds [$got]"
}

digest_of() {
  sha256sum "$1" | cut -d' ' -f1
}

# A rerun against a release that already has the complete verified set keeps
# that set attached even when the very first upload fails before writing.
# Verification must warn about the earlier build's bytes, not fail them.
seed_state "${ALL_ASSETS[@]}"
export FAKE_GH_UPLOAD_FAIL="windowstead-linux.zip" FAKE_GH_UPLOAD_FAIL_ONCE=0 FAKE_GH_DETACH_ON_FAIL=0 FAKE_GH_VIEW_FAIL=0 FAKE_GH_VIEW_FAIL_FROM="" FAKE_GH_STALE_SUCCESS=""
run_publish_case "failed rerun onto a complete release" nonzero
assert_state "failed rerun onto a complete release" "${ALL_ASSETS[@]}"
grep -qF 'already carried the complete asset set' "$SIM/stdout" \
  || fail "failed rerun onto a complete release: the rollback deleted instead of keeping the published set"
if grep -qF 'now come from this run' "$SIM/stdout"; then
  fail "failed rerun onto a complete release: reported a tag mixing two builds although no archive was replaced"
fi
grep -qF 'keeps downloads online' "$SIM/stdout" \
  || fail "failed rerun onto a complete release: verification did not warn that the kept archives stay online with earlier-build bytes"
grep -qF 'tolerated on the keep path' "$SIM/stdout" \
  || fail "failed rerun onto a complete release: verification did not state that digest mismatches were tolerated"
if grep -qF 'aborting publish' "$SIM/stdout"; then
  fail "failed rerun onto a complete release: verification failed an asset set that predates this run"
fi
if grep -qF 'verified by content digest' "$SIM/stdout"; then
  fail "failed rerun onto a complete release: verification claimed digest verification despite the mismatch warnings"
fi
echo "OK: a failed rerun onto a complete release leaves the published asset set intact"

# The same keep path when an upload reports success while the attached archive
# keeps another build's bytes (#603 gate): the release was complete before the
# run, so the mix is tolerated and the downloads stay online — but the log must
# not claim a failed rerun or digest verification.
seed_state "${ALL_ASSETS[@]}"
export FAKE_GH_UPLOAD_FAIL="" FAKE_GH_UPLOAD_FAIL_ONCE=0 FAKE_GH_DETACH_ON_FAIL=0 FAKE_GH_VIEW_FAIL=0 FAKE_GH_VIEW_FAIL_FROM="" FAKE_GH_STALE_SUCCESS="windowstead-web.zip"
run_publish_case "silent stale success onto a complete release" zero
assert_state "silent stale success onto a complete release" "${ALL_ASSETS[@]}"
assert_serving "silent stale success onto a complete release" windowstead-web.zip "$OLD_DIGEST"
grep -qF 'windowstead-web.zip serves different bytes than this run staged' "$SIM/stdout" \
  || fail "silent stale success onto a complete release: verification did not name the archive that kept another build's bytes"
grep -qF 'tolerated on the keep path' "$SIM/stdout" \
  || fail "silent stale success onto a complete release: verification did not state that the mix was tolerated"
if grep -qF 'verified by content digest' "$SIM/stdout"; then
  fail "silent stale success onto a complete release: verification claimed digest verification despite the tolerated mix"
fi
if grep -qF 'failed rerun' "$SIM/stdout"; then
  fail "silent stale success onto a complete release: verification claimed a failed rerun when every upload reported success"
fi
echo "OK: a silent stale success onto a complete release stays green without claiming a failed rerun or verification"

# The same rerun failing mid-loop, after --clobber already replaced one
# archive, still leaves all four assets attached.
seed_state "${ALL_ASSETS[@]}"
export FAKE_GH_UPLOAD_FAIL="windowstead-windows.zip" FAKE_GH_UPLOAD_FAIL_ONCE=0 FAKE_GH_DETACH_ON_FAIL=0 FAKE_GH_VIEW_FAIL=0 FAKE_GH_VIEW_FAIL_FROM="" FAKE_GH_STALE_SUCCESS=""
run_publish_case "mid-loop failed rerun onto a complete release" nonzero
assert_state "mid-loop failed rerun onto a complete release" "${ALL_ASSETS[@]}"
grep -qF '1 of 4 archives on 0.0.0-test now come from this run' "$SIM/stdout" \
  || fail "mid-loop failed rerun onto a complete release: the tag left serving this build's linux archive and the previous build's rest was not reported"
assert_serving "mid-loop failed rerun onto a complete release" \
  windowstead-linux.zip "sha256:$(digest_of "$SIM/build/assets/linux/windowstead-linux.zip")"
echo "OK: a mid-loop failed rerun onto a complete release keeps all four assets attached"

# A failed --clobber upload that detached the asset it replaced keeps the
# rest in place and names the gap loudly when the re-upload of the staged
# archive fails too.
seed_state "${ALL_ASSETS[@]}"
export FAKE_GH_UPLOAD_FAIL="windowstead-macos.zip" FAKE_GH_UPLOAD_FAIL_ONCE=0 FAKE_GH_DETACH_ON_FAIL=1 FAKE_GH_VIEW_FAIL=0 FAKE_GH_VIEW_FAIL_FROM="" FAKE_GH_STALE_SUCCESS=""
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
export FAKE_GH_UPLOAD_FAIL="windowstead-macos.zip" FAKE_GH_UPLOAD_FAIL_ONCE=1 FAKE_GH_DETACH_ON_FAIL=1 FAKE_GH_VIEW_FAIL=0 FAKE_GH_VIEW_FAIL_FROM="" FAKE_GH_STALE_SUCCESS=""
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
export FAKE_GH_UPLOAD_FAIL="windowstead-web.zip" FAKE_GH_UPLOAD_FAIL_ONCE=1 FAKE_GH_DETACH_ON_FAIL=1 FAKE_GH_VIEW_FAIL=0 FAKE_GH_VIEW_FAIL_FROM="" FAKE_GH_STALE_SUCCESS=""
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
export FAKE_GH_UPLOAD_FAIL="windowstead-linux.zip" FAKE_GH_UPLOAD_FAIL_ONCE=0 FAKE_GH_DETACH_ON_FAIL=0 FAKE_GH_VIEW_FAIL=0 FAKE_GH_VIEW_FAIL_FROM=2 FAKE_GH_STALE_SUCCESS=""
run_publish_case "keep path whose post-failure listing fails" nonzero
assert_state "keep path whose post-failure listing fails" "${ALL_ASSETS[@]}"
grep -qF 'could not be listed after the failed upload' "$SIM/stdout" \
  || fail "the keep path did not report the failed post-failure listing"
grep -qF 'Rollback could not confirm a healthy release' "$SIM/stdout" \
  || fail "the keep path returned success after an unlistable post-failure check, suppressing the caller's error"
echo "OK: a keep path whose post-failure listing fails still reports an unconfirmed release"

# A first publication that fails part-way must leave no partial set (#453).
seed_state
export FAKE_GH_UPLOAD_FAIL="windowstead-windows.zip" FAKE_GH_UPLOAD_FAIL_ONCE=0 FAKE_GH_DETACH_ON_FAIL=0 FAKE_GH_VIEW_FAIL=0 FAKE_GH_VIEW_FAIL_FROM="" FAKE_GH_STALE_SUCCESS=""
run_publish_case "failed first publication" nonzero
assert_state "failed first publication"
echo "OK: a failed first publication leaves no partial asset set"

# A rerun onto a release left partial by an earlier failed publish still
# sweeps the leftovers when it fails too (#453).
seed_state windowstead-linux.zip windowstead-windows.zip
export FAKE_GH_UPLOAD_FAIL="windowstead-macos.zip" FAKE_GH_UPLOAD_FAIL_ONCE=0 FAKE_GH_DETACH_ON_FAIL=0 FAKE_GH_VIEW_FAIL=0 FAKE_GH_VIEW_FAIL_FROM="" FAKE_GH_STALE_SUCCESS=""
run_publish_case "failed rerun onto a partial release" nonzero
assert_state "failed rerun onto a partial release"
echo "OK: a failed rerun onto a partial release sweeps the leftover assets"

# A normal first-time successful publish attaches all four archives, each
# matching its staged file's sha256 digest.
seed_state
export FAKE_GH_UPLOAD_FAIL="" FAKE_GH_UPLOAD_FAIL_ONCE=0 FAKE_GH_DETACH_ON_FAIL=0 FAKE_GH_VIEW_FAIL=0 FAKE_GH_VIEW_FAIL_FROM="" FAKE_GH_STALE_SUCCESS=""
run_publish_case "first successful publication" zero
assert_state "first successful publication" "${ALL_ASSETS[@]}"
for platform in "${PLATFORMS[@]}"; do
  assert_serving "first successful publication" \
    "windowstead-$platform.zip" "sha256:$(digest_of "$SIM/build/assets/$platform/windowstead-$platform.zip")"
done
grep -qF 'verified by content digest' "$SIM/stdout" \
  || fail "first successful publication: a clean digest match did not report verification"
echo "OK: a normal first publication attaches all four archives"

# A successful rerun onto an earlier build's complete set reconciles every
# digest with this run's staged archives.
seed_state "${ALL_ASSETS[@]}"
export FAKE_GH_UPLOAD_FAIL="" FAKE_GH_UPLOAD_FAIL_ONCE=0 FAKE_GH_DETACH_ON_FAIL=0 FAKE_GH_VIEW_FAIL=0 FAKE_GH_VIEW_FAIL_FROM="" FAKE_GH_STALE_SUCCESS=""
run_publish_case "successful rerun reconciles digests" zero
for platform in "${PLATFORMS[@]}"; do
  assert_serving "successful rerun reconciles digests" \
    "windowstead-$platform.zip" "sha256:$(digest_of "$SIM/build/assets/$platform/windowstead-$platform.zip")"
done
echo "OK: a successful rerun reconciles every asset digest with this run's build"

# The #603 regression: the release was not complete before the run, and an
# upload reported success while the attached archive kept another build's
# bytes. Name-only verification passed this mix; digest verification must
# fail the publish and name the mismatching asset.
seed_state windowstead-web.zip
export FAKE_GH_UPLOAD_FAIL="" FAKE_GH_UPLOAD_FAIL_ONCE=0 FAKE_GH_DETACH_ON_FAIL=0 FAKE_GH_VIEW_FAIL=0 FAKE_GH_VIEW_FAIL_FROM="" FAKE_GH_STALE_SUCCESS="windowstead-web.zip"
run_publish_case "mixed-build release after a silent clobber" nonzero
assert_state "mixed-build release after a silent clobber" "${ALL_ASSETS[@]}"
assert_serving "mixed-build release after a silent clobber" windowstead-web.zip "$OLD_DIGEST"
grep -qF 'windowstead-web.zip serves different bytes than this run staged' "$SIM/stdout" \
  || fail "digest verification did not name the attached archive that serves another build's bytes"
grep -qF "does not serve this run's staged builds" "$SIM/stdout" \
  || fail "a mixed-build release the run could have produced did not abort the publish"
grep -qF 'aborting publish; re-run this workflow to reconcile every asset with one build' "$SIM/stdout" \
  || fail "the fatal mismatch error did not point at the rerun remedy"
echo "OK: an attached archive from another build fails verification"

# An asset whose listing carries no digest is verified by hashing the
# downloaded archive: when the download serves another build's bytes and this
# run could have produced the state, that is a hard failure, not a pass.
seed_state "windowstead-web.zip="
export FAKE_GH_UPLOAD_FAIL="" FAKE_GH_UPLOAD_FAIL_ONCE=0 FAKE_GH_DETACH_ON_FAIL=0 FAKE_GH_VIEW_FAIL=0 FAKE_GH_VIEW_FAIL_FROM="" FAKE_GH_STALE_SUCCESS="windowstead-web.zip"
run_publish_case "asset without a digest serving earlier bytes" nonzero
grep -qF 'windowstead-web.zip serves different bytes than this run staged' "$SIM/stdout" \
  || fail "an asset without a digest was not verified against its downloaded bytes"
echo "OK: a digest-free asset serving another build's bytes fails verification"

# The digest-listing schema gap the fallback exists for: the listing exposes
# no digest anywhere, yet the attached bytes are this run's — verification
# hashes the download and passes instead of aborting a healthy publish.
seed_state "windowstead-web.zip==$SIM/build/assets/web/windowstead-web.zip"
export FAKE_GH_UPLOAD_FAIL="" FAKE_GH_UPLOAD_FAIL_ONCE=0 FAKE_GH_DETACH_ON_FAIL=0 FAKE_GH_VIEW_FAIL=0 FAKE_GH_VIEW_FAIL_FROM="" FAKE_GH_STALE_SUCCESS="windowstead-web.zip"
run_publish_case "asset without a digest but matching bytes" zero
grep -qF 'verified by content digest' "$SIM/stdout" \
  || fail "a digest-free listing with matching bytes did not report verification"
echo "OK: a digest-free asset is verified by hashing the downloaded archive"

# An asset with no digest that cannot even be downloaded is unverifiable and
# must fail the publish loudly, not pass.
seed_state "windowstead-web.zip==$SIM/no-such-archive"
export FAKE_GH_UPLOAD_FAIL="" FAKE_GH_UPLOAD_FAIL_ONCE=0 FAKE_GH_DETACH_ON_FAIL=0 FAKE_GH_VIEW_FAIL=0 FAKE_GH_VIEW_FAIL_FROM="" FAKE_GH_STALE_SUCCESS="windowstead-web.zip"
run_publish_case "asset without a digest and not downloadable" nonzero
grep -qF 'windowstead-web.zip exposes no content digest and could not be downloaded' "$SIM/stdout" \
  || fail "an undownloadable digest-free asset did not fail verification"
echo "OK: an undownloadable digest-free asset fails verification explicitly"

# A listing digest naming another algorithm must not be compared against the
# staged sha256: the downloaded bytes decide, so matching bytes keep a fresh
# publish green instead of failing every asset spuriously.
seed_state "windowstead-web.zip=sha512:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa=$SIM/build/assets/web/windowstead-web.zip"
export FAKE_GH_UPLOAD_FAIL="" FAKE_GH_UPLOAD_FAIL_ONCE=0 FAKE_GH_DETACH_ON_FAIL=0 FAKE_GH_VIEW_FAIL=0 FAKE_GH_VIEW_FAIL_FROM="" FAKE_GH_STALE_SUCCESS="windowstead-web.zip"
run_publish_case "foreign-algorithm digest with matching bytes" zero
if grep -qF 'windowstead-web.zip serves different bytes than this run staged' "$SIM/stdout"; then
  fail "foreign-algorithm digest with matching bytes: a non-sha256 listing value was compared against the staged sha256"
fi
if ! grep -qF 'release download' "$SIM/log"; then
  fail "foreign-algorithm digest with matching bytes: verification did not hash the downloaded archive"
fi
grep -qF 'verified by content digest' "$SIM/stdout" \
  || fail "foreign-algorithm digest with matching bytes did not report verification"
echo "OK: a digest naming another algorithm falls back to hashing the downloaded archive"

# The same unusable listing digest hiding an earlier build's bytes is still a
# mix the download fallback must see and fail on a fresh release.
seed_state "windowstead-web.zip=sha512:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa=$SIM/old-windowstead-web.zip"
export FAKE_GH_UPLOAD_FAIL="" FAKE_GH_UPLOAD_FAIL_ONCE=0 FAKE_GH_DETACH_ON_FAIL=0 FAKE_GH_VIEW_FAIL=0 FAKE_GH_VIEW_FAIL_FROM="" FAKE_GH_STALE_SUCCESS="windowstead-web.zip"
run_publish_case "foreign-algorithm digest over earlier bytes" nonzero
grep -qF 'windowstead-web.zip serves different bytes than this run staged' "$SIM/stdout" \
  || fail "foreign-algorithm digest over earlier bytes: the mix behind the unusable listing value went unnoticed"
echo "OK: a foreign-algorithm digest cannot hide an earlier build's bytes"

# When the pre-upload snapshot cannot be listed, the step must refuse to
# upload at all instead of sweeping blind over a possibly-live release.
seed_state "${ALL_ASSETS[@]}"
export FAKE_GH_UPLOAD_FAIL="" FAKE_GH_UPLOAD_FAIL_ONCE=0 FAKE_GH_DETACH_ON_FAIL=0 FAKE_GH_VIEW_FAIL=1 FAKE_GH_VIEW_FAIL_FROM="" FAKE_GH_STALE_SUCCESS=""
run_publish_case "unlistable release refuses upload" nonzero
assert_state "unlistable release refuses upload" "${ALL_ASSETS[@]}"
if grep -qF 'release upload' "$SIM/log"; then
  fail "the step uploaded to a release whose existing assets it could not list"
fi
grep -qF 'exited before exporting complete_before' "$SIM/stdout" \
  || fail "unlistable release: verification did not report that it skipped its verdict"
if grep -qF 'aborting publish' "$SIM/stdout"; then
  fail "unlistable release: verification blamed an untouched release for this run's staged builds"
fi
echo "OK: an unlistable release is refused before any upload touches it"

# A missing staged archive stops the upload step before it snapshots the
# release; verification must report its skipped verdict rather than blame an
# untouched release. Restores the archive it removes.
rm "$SIM/build/assets/web/windowstead-web.zip"
seed_state "${ALL_ASSETS[@]}"
export FAKE_GH_UPLOAD_FAIL="" FAKE_GH_UPLOAD_FAIL_ONCE=0 FAKE_GH_DETACH_ON_FAIL=0 FAKE_GH_VIEW_FAIL=0 FAKE_GH_VIEW_FAIL_FROM="" FAKE_GH_STALE_SUCCESS=""
run_publish_case "missing staged archive refuses upload" nonzero
printf 'stub archive from this build: web\n' > "$SIM/build/assets/web/windowstead-web.zip"
assert_state "missing staged archive refuses upload" "${ALL_ASSETS[@]}"
grep -qF 'Staged release asset missing or empty' "$SIM/stdout" \
  || fail "missing staged archive: the upload step did not name the missing archive"
grep -qF 'exited before exporting complete_before' "$SIM/stdout" \
  || fail "missing staged archive: verification did not report that it skipped its verdict"
if grep -qF 'aborting publish' "$SIM/stdout"; then
  fail "missing staged archive: verification blamed an untouched release for this run's staged builds"
fi
echo "OK: a missing staged archive fails the upload step and verification skips its verdict"

echo "All release asset gating checks passed"

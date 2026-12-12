#!/usr/bin/env node
// Rerun Test workflow attempts that GitHub cancelled without ever giving them
// a runner (macOS hosted-pool capacity windows, issue #562). Triggered by
// .github/workflows/ci-rerun.yml on a completed Test run. A rerun happens
// only when every non-successful job of the attempt is cancelled, ran zero
// steps, never had a runner, and carries the per-job failure annotation that
// the runner was not acquired. One rerun per completed attempt, and never
// past attempt MAX_TOTAL_ATTEMPTS. Exit 1 fails the helper closed: no rerun.
// Pull request runs and pushes to the default branch are covered, because
// test.yml runs the suite on both and the release gate reads the main run.

import { readFileSync } from "node:fs";
import { spawnSync } from "node:child_process";

const MAX_TOTAL_ATTEMPTS = 3;
const PER_PAGE = 100;

const applyMode = process.argv.includes("--apply");

function fail(message) {
  console.error(`::error::${message}`);
  process.exit(1);
}

function skip(reason, detail) {
  console.log(`decision=skip reason=${reason}${detail ? ` detail="${detail}"` : ""}`);
  process.exit(0);
}

const repo = process.env.GITHUB_REPOSITORY;
const eventPath = process.env.GITHUB_EVENT_PATH;
if (!repo) fail("GITHUB_REPOSITORY is not set");
if (!eventPath) fail("GITHUB_EVENT_PATH is not set");

function ghApi(method, path) {
  const args = ["api"];
  if (method !== "GET") args.push("-X", method);
  args.push(path);
  const result = spawnSync("gh", args, { encoding: "utf8", maxBuffer: 16 * 1024 * 1024 });
  if (result.error || result.status !== 0) {
    return { ok: false, message: (result.stderr || String(result.error)).trim() };
  }
  if (!(result.stdout ?? "").trim()) return { ok: true, body: null };
  try {
    return { ok: true, body: JSON.parse(result.stdout) };
  } catch {
    return { ok: false, message: `gh api ${path} returned non-JSON output` };
  }
}

function ghGet(path) {
  const res = ghApi("GET", path);
  if (!res.ok) fail(`GET ${path} failed: ${res.message}`);
  return res.body;
}

function ghListItems(path, itemsKey) {
  const items = [];
  for (let page = 1; ; page += 1) {
    const body = ghGet(`${path}${path.includes("?") ? "&" : "?"}per_page=${PER_PAGE}&page=${page}`);
    const batch = itemsKey ? body?.[itemsKey] : body;
    if (!Array.isArray(batch)) fail(`${path} did not return a list`);
    items.push(...batch);
    if (batch.length < PER_PAGE) return items;
  }
}

function isCapacityCancel(job) {
  if (job.conclusion !== "cancelled") return false;
  if ((job.steps ?? []).length > 0) return false;
  if (job.runner_id || job.runner_name) return false;
  const annotations = ghListItems(`repos/${repo}/check-runs/${job.id}/annotations`);
  // Only the per-job failure annotation proves a capacity cancel. The repo-wide
  // "capacity constraints" notice rides along and must not count as proof.
  return annotations.some(
    (annotation) => annotation?.annotation_level === "failure"
      && /not acquired/i.test(annotation?.message ?? ""),
  );
}

let event;
try {
  event = JSON.parse(readFileSync(eventPath, "utf8"));
} catch (error) {
  fail(`cannot read the workflow event payload: ${error.message}`);
}

const run = event.workflow_run;
if (!run || !run.id) fail("event payload has no workflow_run object");

const runId = run.id;
const attempt = Number(run.run_attempt ?? 1);
const conclusion = run.conclusion;
const headRepoFullName = run.head_repository?.full_name ?? null;
const headBranch = run.head_branch;
const isPullRequestRun = run.event === "pull_request";
const isPushRun = run.event === "push";

if (!isPullRequestRun && !isPushRun) skip("unsupported-run-event", `event=${run.event}`);
if (conclusion !== "failure" && conclusion !== "cancelled") skip("run-did-not-fail", `conclusion=${conclusion}`);
if (!(attempt < MAX_TOTAL_ATTEMPTS)) skip("attempt-cap-reached", `attempt=${attempt}`);
if (!headBranch) skip("missing-head-info");

if (isPushRun) {
  // test.yml runs the suite on pushes to the default branch only, so that run
  // is the one the release gate reads. Other push events are not ours.
  if (headRepoFullName && headRepoFullName !== repo) {
    skip("push-run-from-another-repository", `head=${headRepoFullName}`);
  }
  const defaultBranch = ghGet(`repos/${repo}`)?.default_branch;
  if (!defaultBranch) skip("no-default-branch");
  if (headBranch !== defaultBranch) {
    skip("push-run-not-on-the-default-branch", `branch=${headBranch} default=${defaultBranch}`);
  }
} else {
  if (!headRepoFullName) skip("missing-head-info");
  const headUser = run.head_repository?.owner?.login ?? headRepoFullName.split("/")[0];
  const openPrs = ghListItems(`repos/${repo}/pulls?state=open&head=${encodeURIComponent(`${headUser}:${headBranch}`)}`);
  if (openPrs.length === 0) skip("no-open-pull-request", `head=${headUser}:${headBranch}`);
}

const jobs = ghListItems(`repos/${repo}/actions/runs/${runId}/attempts/${attempt}/jobs`, "jobs");
const candidates = jobs.filter((job) => job.conclusion !== "success" && job.conclusion !== "skipped");
if (candidates.length === 0) skip("no-failed-jobs-to-classify");

for (const job of candidates) {
  const name = job.name ?? String(job.id);
  if (!isCapacityCancel(job)) {
    const shape = `conclusion=${job.conclusion} steps=${(job.steps ?? []).length} runner="${job.runner_name || job.runner_id || "none"}"`;
    skip("not-a-capacity-cancel", `job="${name}" ${shape}`);
  }
}

if (applyMode) {
  // Rerun endpoints always act on the newest attempt: a late or redelivered
  // event for an older attempt must not rerun an attempt that was never gated.
  const currentRun = ghGet(`repos/${repo}/actions/runs/${runId}`);
  if (Number(currentRun?.run_attempt ?? 0) !== attempt) {
    skip("stale-attempt", `event=${attempt} current=${currentRun?.run_attempt}`);
  }
}

console.log(`decision=rerun run=${runId} attempt=${attempt} jobs=${candidates.map((job) => job.name).join(",")}`);

if (!applyMode) {
  console.log("mode=dry-run no rerun requested");
  process.exit(0);
}

const targeted = ghApi("POST", `repos/${repo}/actions/runs/${runId}/rerun-failed-jobs`);
let res = targeted;
if (!targeted.ok) {
  // The gate already proved this attempt is a pure capacity cancel, so a full rerun is an
  // equivalent recovery for any failed-jobs refusal; never trust gh's error text to carry a status.
  console.log(`rerun-failed-jobs refused (${targeted.message}); falling back to a full rerun`);
  res = ghApi("POST", `repos/${repo}/actions/runs/${runId}/rerun`);
}
if (!res.ok) fail(`rerun failed: ${res.message}`);
console.log("rerun requested");

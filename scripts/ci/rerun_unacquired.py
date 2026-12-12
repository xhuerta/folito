#!/usr/bin/env python3
"""Re-runs the jobs of a workflow run that GitHub never gave a runner (rerun-unacquired.yml).

The nightly "Accessibility audit" (accessibility.yml) starts eight macOS jobs at once. From 2026-12-07 on, every
nightly run on main failed although the code had not changed: one to four jobs per night ended "cancelled" with no
runner and no steps, and the annotation "The job was not acquired by Runner of type hosted even after multiple
attempts" (with the notice "Due to capacity constraints, jobs targeting macOS arm64 runners may experience longer
queue times"). Runs 47828560362, 48080044416, 48350693696, 48611439397 and 48858286747; 48858286747 had no other
failure at all. Nothing in the repository can make GitHub find a runner, but such jobs can be run again.

A job counts as unacquired when it was cancelled, never ran a step, and its check run carries that annotation. The
run's failed jobs are re-run (POST .../rerun-failed-jobs, which also re-runs its cancelled jobs) only when every
job that did not succeed is unacquired. When a job really failed (a test, a timeout), nothing is re-run: that
would run the failed tests again and could hide a real failure; the unacquired jobs are listed instead.

Usage: scripts/ci/rerun_unacquired.py <owner/repo> <run_id> <attempt>   # decides, and re-runs unless --dry-run
       scripts/ci/rerun_unacquired.py --self-test
"""
import argparse
import json
import subprocess
import sys

UNACQUIRED_MESSAGE = "was not acquired by Runner"
OK_CONCLUSIONS = {"success", "skipped", "neutral"}


def gh(*args):
    return subprocess.run(["gh", "api", *args], check=True, capture_output=True, text=True).stdout


def is_unacquired(job, annotations):
    """`annotations`: the messages of the job's check run."""
    return (job.get("conclusion") == "cancelled" and not job.get("steps")
            and any(UNACQUIRED_MESSAGE in m for m in annotations))


def decide(jobs, annotations_by_id):
    """(rerun, unacquired job names, other failed job names)."""
    unacquired, failed = [], []
    for job in jobs:
        if job.get("conclusion") in OK_CONCLUSIONS:
            continue
        if is_unacquired(job, annotations_by_id.get(job["id"], [])):
            unacquired.append(job["name"])
        else:
            failed.append(job["name"])
    return bool(unacquired) and not failed, unacquired, failed


def fetch(repo, run_id, attempt):
    jobs = []
    for line in gh("--paginate", f"repos/{repo}/actions/runs/{run_id}/attempts/{attempt}/jobs?per_page=100",
                   "--jq", ".jobs[] | @json").splitlines():
        jobs.append(json.loads(line))
    annotations = {}
    for job in jobs:
        if job.get("conclusion") == "cancelled" and not job.get("steps"):
            out = gh(f"repos/{repo}/check-runs/{job['id']}/annotations", "--jq", ".[].message")
            annotations[job["id"]] = out.splitlines()
    return jobs, annotations


def self_test():
    msg = ["The job was not acquired by Runner of type hosted even after multiple attempts"]
    ok = {"id": 1, "name": "ios (browse)", "conclusion": "success", "steps": [{"name": "x"}]}
    skipped = {"id": 2, "name": "targeted", "conclusion": "skipped", "steps": []}
    lost = {"id": 3, "name": "ios (library)", "conclusion": "cancelled", "steps": []}
    lost2 = {"id": 4, "name": "ios (signin)", "conclusion": "cancelled", "steps": []}
    failed = {"id": 5, "name": "ios (rest)", "conclusion": "failure", "steps": [{"name": "x"}]}
    stopped = {"id": 6, "name": "ios (book)", "conclusion": "cancelled", "steps": [{"name": "x"}]}
    cases = [
        # Nightly 48858286747: two shards never got a runner, everything else passed.
        ([ok, skipped, lost, lost2], {3: msg, 4: msg}, (True, ["ios (library)", "ios (signin)"], [])),
        # Nightly 48611439397: a shard failed (simulator), another was never acquired: no re-run.
        ([ok, lost, failed], {3: msg}, (False, ["ios (library)"], ["ios (rest)"])),
        # Cancelled with no steps but without the annotation (e.g. a cancelled run): not ours to re-run.
        ([ok, lost], {3: []}, (False, [], ["ios (library)"])),
        # Cancelled after it started (a step timed out or the run was cancelled): a real stop.
        ([ok, stopped], {}, (False, [], ["ios (book)"])),
        ([ok, skipped], {}, (False, [], [])),
    ]
    failures = 0
    for jobs, annotations, want in cases:
        got = decide(jobs, annotations)
        if got != want:
            print(f"FAIL {[j['name'] for j in jobs]}: got {got}, want {want}")
            failures += 1
    print(f"{len(cases) - failures}/{len(cases)} rerun_unacquired cases pass")
    return 1 if failures else 0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("repo", nargs="?")
    ap.add_argument("run_id", nargs="?")
    ap.add_argument("attempt", nargs="?")
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--self-test", action="store_true")
    args = ap.parse_args()
    if args.self_test:
        return self_test()
    if not (args.repo and args.run_id and args.attempt):
        ap.error("repo, run_id and attempt are required")
    jobs, annotations = fetch(args.repo, args.run_id, args.attempt)
    rerun, unacquired, failed = decide(jobs, annotations)
    print(f"never got a runner: {unacquired or 'none'}")
    print(f"failed otherwise: {failed or 'none'}")
    if not rerun:
        if unacquired:
            print(f"::warning::Not re-run because other jobs failed; never audited in this run: {', '.join(unacquired)}")
        else:
            print("Nothing to re-run.")
        return 0
    print(f"Re-running the jobs that never got a runner (attempt {args.attempt} -> {int(args.attempt) + 1}).")
    if not args.dry_run:
        gh("-X", "POST", f"repos/{args.repo}/actions/runs/{args.run_id}/rerun-failed-jobs")
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
"""Falsifier X2 of docs/spec.md: does an app report every change, so that a read may ask only for what changed?

Usage: changes.py --name NAME [--fixtures form,web,browser] [--reps 500]
The fixture changes itself in many ways, one at a time. After each change bench/notify reads the window twice, by notifications and in full.
Reads only: no typing, no clicks, no screenshots.
"""
import argparse, datetime, json, os, subprocess, sys, tempfile, time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import run

PAUSES = [0, 0.02, 0.1]     # seconds between a change and the read: a notification may come later than the change


def verdict(rows):
    """Per fixture and kind of change. A change nobody can see in a full walk is not a change here."""
    out = ["| fixture | change | seen by a full walk | nothing reported | wrong answer | late | round trips | full | p50 ms | full |", "|---|---|---|---|---|---|---|---|---|---|"]
    groups, failed = {}, []
    for r in rows:
        if r["changed"] and not r["stopped"]:
            groups.setdefault((r["fixture"], "all"), []).append(r)
            groups.setdefault((r["fixture"], r["kind"]), []).append(r)
    for (fixture, kind), some in groups.items():
        mid = lambda key: run.percentile([r[key] for r in some], 50)
        wrong, silent = sum(not r["same"] for r in some), sum(r["heard"] == 0 for r in some)
        out.append(f"| {fixture} | {kind} | {len(some)} | {silent} | {wrong} | {sum(r['late'] for r in some)} | {mid('quick_trips')} | {mid('full_trips')} | {mid('quick_ms'):.1f} | {mid('full_ms'):.1f} |")
        if kind == "all" and wrong > len(some) / 100: failed.append(fixture)
    kinds = {f: len(k) for f in {f for f, _ in groups} for k in [[k for g, k in groups if g == f]]}
    out += ["", "X2: " + ("nothing was measured" if not kinds else "more than 1 percent wrong on " + ", ".join(failed) + ", so changed-only reads stay off there" if failed
                          else "at most 1 percent wrong on every fixture")]
    return out


def summary(meta, rows):
    return "\n".join(["# " + meta["name"], "", f"{meta['machine']}, macOS {meta['macos']}, load average {meta['load_start']:.1f} at the start and {meta['load_end']:.1f} at the end.",
                      "`nothing reported` counts changes without any notification, which are only wrong answers where the read does not ask anyway.",
                      "`late` was right 0.2 s later. Raw data: `changes.jsonl`.", ""] + verdict(rows) + [""] + [f"- {n}" for n in meta["not_measured"]]) + "\n"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--name", required=True)
    parser.add_argument("--fixtures", default="form,web,browser")
    parser.add_argument("--reps", type=int, default=500)
    args = parser.parse_args()
    kinds = args.fixtures.split(",")
    directory = os.path.join(run.ROOT, "bench/results", f"{datetime.date.today()}-{args.name}")
    if os.path.exists(directory): sys.exit(f"{directory} exists, choose another --name")
    for build in [["bench/fixtures/build.sh"]] + [[run.BUILDS[k]] for k in kinds if k in run.BUILDS]:
        subprocess.run([os.path.join(run.ROOT, build[0])], check=True, stdout=subprocess.DEVNULL)
    subprocess.run(["swift", "build", "--package-path", run.ROOT, "-c", "release", "--product", "notify"], check=True, stdout=subprocess.DEVNULL)
    state = run.preflight()
    if not state["accessibility"]: sys.exit("not measured: no Accessibility grant for this terminal")
    if state["screen_locked"]: sys.exit("not measured: the screen is locked")
    subprocess.Popen(["/usr/bin/caffeinate", "-di", "-w", str(os.getpid())])
    meta = {**run.machine(), "name": args.name, "reps": args.reps, "load_start": os.getloadavg()[0], "not_measured": []}
    os.makedirs(directory)
    rows = []
    try:
        with tempfile.TemporaryDirectory(prefix="qh") as tmp, open(os.path.join(directory, "changes.jsonl"), "w") as log:
            for kind in kinds:
                fixture = run.open_fixture(kind, tmp)
                try: watch(fixture, kind, args.reps, rows, log, meta["not_measured"])
                finally: fixture.close()
    finally:
        meta["load_end"] = os.getloadavg()[0]
        with open(os.path.join(directory, "meta.json"), "w") as f: json.dump(meta, f, indent=1)
        with open(os.path.join(directory, "summary.md"), "w") as f: f.write(summary(meta, rows))
    print(directory)
    print(summary(meta, rows))


def watch(fixture, kind, reps, rows, log, not_measured):
    probe = subprocess.Popen([os.path.join(run.ROOT, ".build/release/notify"), str(fixture.pid)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    try:
        if not probe.stdout.readline():
            return not_measured.append(f"{kind}: {run.clean(probe.stderr.read())}")
        for i in range(reps):
            run.unlocked()
            fixture.tell("vary")
            what = fixture.wait("varied")["value"]
            time.sleep(PAUSES[i % len(PAUSES)])
            probe.stdin.write("\n")
            probe.stdin.flush()
            answer = probe.stdout.readline()
            if not answer: return not_measured.append(f"{kind}: the check ended after {i} changes: {run.clean(probe.stderr.read())}")
            if run.locked(): continue
            rows.append({"fixture": kind, "kind": what, "pause": PAUSES[i % len(PAUSES)], **json.loads(answer)})
            log.write(json.dumps(rows[-1]) + "\n")
            log.flush()
    finally:
        probe.stdin.close()
        probe.wait(timeout=30)


if __name__ == "__main__":
    main()

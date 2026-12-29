#!/usr/bin/env python3
"""How often a menu step works, behind other windows and in front: what the app answered against what its own log shows.

Usage: menus.py --name NAME [--reps 20]
It opens our own form and our own window "Diary", which come to the front in turn, so nobody should use the Mac for these minutes.
  bar      the menu bar item File, Export, pressed without opening the menu
  context  the context menu of the list, and Mark in it
  behind: Diary is in front. asked: behind too, and the step may bring the form to the front (--foreground). front: the form is in front.
"""
import argparse, os, re, subprocess, sys, tempfile, time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import run, tools

PLACES = {"behind": [], "asked": ["--foreground"], "front": []}


class Front(run.Fixture):
    behind = False


def raise_app(fixture):
    """`open` without -n brings the running copy to the front, and needs no permission."""
    fixture.events()
    subprocess.run(["open", os.path.join(run.ROOT, ".build/fixtures", fixture.app + ".app")], check=True)
    time.sleep(0.5)


def judge(said, events, item):
    verdict = (re.search(r"(?m)^step 1 (\w+)", said) or [None, said.split()[0]])[1]
    return {"verdict": verdict, "app_said_yes": verdict != "refused" and "did not answer" not in said, "menu_seen": any(e["event"] == "menu_open" for e in events),
            "menu_left_open": sum(e["event"] == "menu_open" for e in events) > sum(e["event"] == "menu_close" for e in events),
            "done": [e["target"] for e in events if e["event"] == "menu"] == [item], "came_to_front": any(e["event"] == "app_active" for e in events), "disrupted": "disrupted: " in said}


def summary(meta, rows):
    out = ["# " + meta["name"], "", run.conditions(meta), "Everything but `verdicts` is judged from the fixture's log. Raw data: `menus.jsonl`.", "",
           "| Step | place | app said yes | menu appeared | item done | said ok, was not done | done, not said ok | left open | came to front | said so | verdicts |", "|---|---|---|---|---|---|---|---|---|---|---|"]
    groups = {}
    for r in rows: groups.setdefault((r["step"], r["place"]), []).append(r)
    for (step, place), some in groups.items():
        n, count = len(some), lambda what: sum(map(bool, map(what, some)))
        verdicts = ", ".join(f"{v} {count(lambda r: r['verdict'] == v)}" for v in sorted({r["verdict"] for r in some}))
        out.append(f"| {step} | {place} | {count(lambda r: r['app_said_yes'])}/{n} | " + (f"{count(lambda r: r['menu_seen'])}/{n}" if step == "context" else "not opened") + f" | {count(lambda r: r['done'])}/{n} | "
                   f"{count(lambda r: r['verdict'] == 'ok' and not r['done'])} | {count(lambda r: r['verdict'] != 'ok' and r['done'])} | {count(lambda r: r['menu_left_open'])} | {count(lambda r: r['came_to_front'])} | {count(lambda r: r['disrupted'])} | {verdicts} |")
    return "\n".join(out + ["", "Export and Mark change nothing that can be seen, so `no_change` is the right verdict when they were done."]) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--name", required=True)
    parser.add_argument("--reps", type=int, default=20)
    args = parser.parse_args()
    directory, meta = run.prepare(args, ["form", "user"], app=True)
    rows = []
    with run.saved(directory, meta, "menus.jsonl", rows, summary) as record, tempfile.TemporaryDirectory(prefix="qh") as tmp:
        form, user = run.open_fixture("form", tmp), Front("user", tmp)
        tool = tools.QuickhandSocket("", os.path.join(tmp, "home"))
        try:
            tool.scope([run.BUNDLES["form"]])
            tool.start(form.app, form.pid)
            found = tool.ask("find", "Lines", "--app", form.pid, "--role", "list").text
            ref = found.split(" ")[0]
            if not re.fullmatch(r"e\d+", ref): sys.exit("the list was not found: " + run.clean(found))
            steps = {"bar": (["menu", form.pid, "File", "Export"], "Export"), "context": (["context", ref, "Mark"], "Mark")}
            for _ in range(args.reps):
                for place, more in PLACES.items():
                    for step, (words, item) in steps.items():
                        run.unlocked()
                        raise_app(form if place == "front" else user)
                        form.events()
                        said = tool.ask("act", *words, *more).text
                        time.sleep(1)       # a late menu or item still counts, and still belongs to this try
                        record({"step": step, "place": place, **judge(said, form.events(), item), "said": run.clean(said)})
        finally:
            tool.stop()
            user.close()
            form.close()


if __name__ == "__main__":
    main()

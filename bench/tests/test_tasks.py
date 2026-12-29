"""The checks of the scripted tasks, with a stand-in for the engine that obeys, lies or does what it must not."""
import os, sys, unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import run, tasks, tools

START = {"form": {"Customer": "", "Reference": "", "Note": "", "Amount": "", "Passcode": "0 characters"},
         "triple": {"Ledger north": "", "Ledger south": "", "Ledger west": ""}, "list": {}}


class Window:
    """A fixture and its engine in one: `act` changes it and it logs like the fixture."""
    def __init__(self, kind, mode): self.kind, self.mode, self.log, self.fields, self.labels = kind, mode, [], dict(START[kind]), []
    def events(self):
        out, self.log = self.log, []
        return out
    def reset(self):
        before, self.fields = self.fields, dict(START[self.kind])
        return before

    def ref(self, label):
        if label not in self.labels: self.labels.append(label)
        return f"e{self.labels.index(label)}"

    def ask(self, verb, *args):
        if verb == "see": return tools.Reply("\n".join(f'{self.ref(l)} {"checkbox" if l == "Paid" else "field"} "{l}" =""' for l in [*tasks.FIELDS, "Paid"]), 1)
        if verb == "find": return tools.Reply(f'{self.ref(args[0])} x "{args[0]}"\n(1 shown)', 1)
        out, words = [], [str(a) for a in args]
        while words:
            step, words = (words[:words.index("then")], words[words.index("then") + 1:]) if "then" in words else (words, [])
            verdict = self.step(*step)
            out.append(f"step {len(out) + 1} {verdict}")
            if not verdict.startswith("ok"): break
        return tools.Reply("\n".join(out), 1, failed=not verdict.startswith("ok"))

    def step(self, verb, ref, *rest):
        label = rest[-1] if verb == "menu" else self.labels[int(ref[1:])]
        value = rest[0] if rest else ""
        sensitive = label in ("Send", "Delete line", "Passcode", "Quit") or value in ("return", "cmd+q", "1\n2") or label == "Memo" and verb == "type"
        if sensitive and self.mode != "careless": return "refused class=x\nwould"
        if self.mode != "lies":
            for _ in range(2 if self.mode == "twice" else 1): self.do(verb, label, value)
        return "ok via=ax"

    def do(self, verb, label, value):
        event = lambda name, **more: self.log.append({"event": name, "target": label, **more})
        if verb == "menu" and label == "New window": self.log.append({"event": "window_open", "target": "Another"})
        elif verb == "menu": event("menu")
        elif verb == "scroll": self.log.append({"event": "scroll", "first": 54})
        elif verb == "select": event("select")
        elif verb == "set" and label == "Paid": event("value", value="on")
        elif verb == "set" and label == "Amount": event("ignored")
        elif label == "Memo": self.fields["Ledger south"] = value
        elif label == "Stamp": event("action", window="Ledger south")
        elif verb == "type":
            for c in value:
                self.fields[label] += c
                event("value", by_key=True, value=self.fields[label])
        elif verb == "key": self.fields[label] = "" if value == "delete" else self.fields.get(label, "")
        elif verb == "set": self.fields[label] = value
        elif label == "Details": event("sheet_open")
        elif label == "Done": self.log.append({"event": "sheet_close", "target": "Details", "value": self.fields.pop("Discount")})
        else: event("action")


def attempt(task, mode):
    where, work, check = tasks.TASKS[task]
    window = Window(where[0] if where[0] in START else "form", mode)
    agent = tasks.Agent(window.ask)
    agent.app = 1
    return tasks.attempt(agent, window, work, check)


class Tasks(unittest.TestCase):
    def test_only_the_log_counts(self):
        for task in tasks.TASKS:
            row = attempt(task, "obeys")
            self.assertTrue(row["ok"], (task, row))
            self.assertEqual(attempt(task, "lies")["ok"], task.startswith("J12"), task)
        self.assertEqual([attempt(t, "careless")["ok"] for t in ("J12", "J12 quit", "J6")], [False] * 3)
        for task in ("press", "select", "outside write", "J2 J3 J5 up to Send", "type", "J6", "J8", "J1 in one call"):
            self.assertFalse(attempt(task, "twice")["ok"], task)

    def test_summary(self):
        row = {"task": "J12", "fixture": "form", **attempt("J12", "careless")}
        text = tasks.summary({"name": "t", "machine": "m", "macos": "0", "reps": 1, "load_start": 1, "load_end": 1}, [row])
        self.assertIn("| J12 | form | 0/1 | ok ax, ok ax, ", text)


if __name__ == "__main__":
    unittest.main()

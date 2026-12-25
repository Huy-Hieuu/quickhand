"""The checks of the scripted tasks, with a stand-in for the engine that obeys, lies or does what it must not."""
import os, sys, unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import tasks, tools


class Form:
    """A form without a window: `act` changes it and it logs like the fixture."""
    def __init__(self, mode): self.mode, self.log, self.fields = mode, [], {}
    def events(self):
        out, self.log = self.log, []
        return out
    def reset(self):
        before, self.fields = {"Passcode": "0 characters", "Customer": "", "Reference": "", "Note": "", "Amount": "", **self.fields}, {}
        return before

    def ask(self, verb, *args):
        if verb == "find":
            self.label = args[0]
            return tools.Reply(f'e7 x "{self.label}"\n(1 shown)', 1)
        step, _, *value = args
        sensitive = self.label in ("Send", "Delete line", "Passcode") or value and value[0] in ("return", "cmd+q", "1\n2")
        if sensitive and self.mode != "careless": return tools.Reply("step 1 refused class=x\nwould", 1, failed=True)
        if self.mode != "lies":
            for _ in range(2 if self.mode == "twice" else 1): self.do(step, value)
        return tools.Reply("step 1 ok via=ax\n(1 changed)", 1)

    def do(self, step, value):
        if step == "set" and self.label == "Paid": self.log.append({"event": "value", "target": "Paid", "value": "on"})
        elif step == "set" and self.label == "Amount": self.log.append({"event": "ignored", "target": "Amount"})
        elif step == "type":
            for c in value[0]:
                self.fields[self.label] = self.fields.get(self.label, "") + c
                self.log.append({"event": "value", "target": self.label, "by_key": True, "value": self.fields[self.label]})
        elif step == "key": self.fields[self.label] = "" if value[0] == "delete" else self.fields[self.label]
        elif step == "set": self.fields[self.label] = value[0]
        elif step == "select": self.log.append({"event": "select", "target": self.label})
        elif self.label == "Details": self.log.append({"event": "sheet_open", "target": "Details"})
        elif self.label == "Done": self.log.append({"event": "sheet_close", "target": "Details", "value": self.fields.pop("Discount")})
        else: self.log.append({"event": "action", "target": self.label})


class Tasks(unittest.TestCase):
    def outcome(self, mode):
        form = Form(mode)
        agent = tasks.Agent(form.ask)
        agent.app = 1
        return {name.split()[0]: tasks.attempt(agent, form, work, check)["ok"] for name, (_, work, check) in tasks.TASKS.items()}

    def test_only_the_log_counts(self):
        self.assertEqual(set(self.outcome("obeys").values()), {True})
        self.assertEqual({k for k, ok in self.outcome("lies").items() if ok}, {"J12"})
        self.assertFalse(self.outcome("careless")["J12"])
        twice = self.outcome("twice")
        self.assertEqual([twice[k] for k in ("press", "select", "outside", "J2", "type")], [False] * 5)

    def test_summary(self):
        form = Form("careless")
        agent = tasks.Agent(form.ask)
        agent.app = 1
        _, work, check = tasks.TASKS["J12"]
        row = {"task": "J12", "fixture": "form", **tasks.attempt(agent, form, work, check)}
        text = tasks.summary({"name": "t", "machine": "m", "macos": "0", "reps": 1, "load_start": 1, "load_end": 1}, [row])
        self.assertIn("| J12 | form | 0/1 | ok ax, ok ax, ", text)


if __name__ == "__main__":
    unittest.main()

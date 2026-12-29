"""Layer 2 of docs/spec.md section 7.5 for every tool: each task the way that tool's own documentation says it is done with the fewest calls.

A task ends when the caller has seen the window as it is after the last step, because an agent has to know what happened.
Two tools can name a control that they have not read yet. They are also run "by name", without the first read,
which is the least they can do for an agent that was told every label.
"""
import json, re

import tools

FIELDS = {"Customer": "Ada Example", "Reference": "R-17", "Note": "two boxes"}


def need(pattern, text, what):
    found = re.search(pattern, text)
    if not found: raise RuntimeError(f"{what} not found in: {text[:200]}")
    return found.group(1)


class Quickhand:
    tool, variant = tools.QuickhandSocket, ""

    def see(self, do, t, *more): return do(t.ask("see", "--app", t.pid, *more))
    def ref(self, text, role, label): return need(rf'(?m)^(?:\+ )?\s*(e\d+) {role} "{label}"', text, label)

    def fill(self, do, t):
        text, words = self.see(do, t, "--controls"), []
        for label, value in FIELDS.items(): words += ["set", self.ref(text, "field", label), value, "then"]
        do(t.ask("act", *words, "set", self.ref(text, "checkbox", "Paid"), "on"))

    def sheet(self, do, t):
        text = do(t.ask("act", "press", self.ref(self.see(do, t, "--controls"), "button", "Details")))
        do(t.ask("act", "set", self.ref(text, "field", "Discount"), "9", "then", "press", self.ref(text, "button", "Done")))

    def second_window(self, do, t):
        text = self.see(do, t, "--window", "south", "--controls")
        do(t.ask("act", "set", self.ref(text, "field", "Memo"), "south only", "then", "press", self.ref(text, "button", "Stamp")))

    def menu(self, do, t): do(t.ask("act", "menu", t.pid, "File", "Export"))


class Cua:
    """`run_steps` with `observe` is "the default way to act" in its guide, and it names controls by role and name."""
    tool, variant, reads = tools.CuaDriverMcp, "", True

    def steps(self, do, t, *steps, **where):
        return do(t.call("run_steps", pid=t.pid, **(where or {"window_id": t.window}), steps=list(steps), observe={}))
    def put(self, label, value): return {"set_value": {"role": "textfield", "name": label, "value": value}}
    def click(self, role, label): return {"click": {"role": role, "name": label}}

    def fill(self, do, t):
        if self.reads: do(t.read())
        self.steps(do, t, *(self.put(k, v) for k, v in FIELDS.items()), self.click("checkbox", "Paid"))

    def sheet(self, do, t):
        if self.reads:
            do(t.read())
            self.steps(do, t, self.click("button", "Details"))
            self.steps(do, t, self.put("Discount", "9"), self.click("button", "Done"))
        else: self.steps(do, t, self.click("button", "Details"), self.put("Discount", "9"), self.click("button", "Done"))

    # A read needs the number of the window and a batch takes its title, so reading first would only cost it more.
    def second_window(self, do, t): self.steps(do, t, self.put("Memo", "south only"), self.click("button", "Stamp"), window="south")
    def menu(self, do, t): do(t.call("invoke_menu", pid=t.pid, path=["File", "Export"]))


class CuaByName(Cua):
    variant, reads = ", by name", False


class AgentDesktop:
    """`batch` for steps that are known. Its release has no diff, so the last look is a whole read."""
    tool, variant = tools.AgentDesktopMcp, ""

    def ref(self, text, role, label):
        def walk(node):
            if isinstance(node, list): return next((r for n in node if (r := walk(n))), None)
            if not isinstance(node, dict): return None
            ref = next((v for v in node.values() if isinstance(v, str) and re.fullmatch(r"@s\w+:e\d+", v)), None)
            if ref and role in str(node.get("role", "")).lower().replace("_", "") and label in [node.get(k) for k in ("name", "label", "title", "description")]: return ref
            return next((r for v in node.values() if (r := walk(v))), None)
        found = walk(json.loads(text))
        if not found: raise RuntimeError(f"{label} not found")
        return found

    def batch(self, do, t, *steps):
        do(t.mcp.call("desktop_batch", commands_json=json.dumps([{"command": c, "args": a} for c, a in steps], separators=(",", ":")), stop_on_error=True))

    def fill(self, do, t):
        text = do(t.read())
        self.batch(do, t, *(("set-value", {"ref_id": self.ref(text, "textfield", k), "value": v}) for k, v in FIELDS.items()), ("click", {"ref_id": self.ref(text, "checkbox", "Paid")}))
        do(t.read())

    def sheet(self, do, t):
        do(t.mcp.call("desktop_click", ref_id=self.ref(do(t.read()), "button", "Details")))
        text = do(t.read())
        self.batch(do, t, ("set-value", {"ref_id": self.ref(text, "textfield", "Discount"), "value": "9"}), ("click", {"ref_id": self.ref(text, "button", "Done")}))
        do(t.read())


class Axmd:
    """An index counts the lines of the same kind of read, so it reads without --text here, as it does when it acts."""
    tool, variant = tools.Axmd, ""

    def index(self, text, role, label): return need(rf'(?m)^(?:\+ )?(\d+)\s+{role} "{label}"', text, label)
    def type(self, do, t, text, label, value, *where): do(t.cli(t.pid, *where, "--type", self.index(text, "t", label), value))
    def press(self, do, t, text, role, label, *where): do(t.cli(t.pid, *where, "--press", self.index(text, role, label)))

    def fill(self, do, t):
        text = do(t.cli(t.pid))
        for label, value in FIELDS.items(): self.type(do, t, text, label, value)
        self.press(do, t, text, "c", "Paid")
        do(t.cli(t.pid, "--diff"))

    def sheet(self, do, t):
        self.press(do, t, do(t.cli(t.pid)), "b", "Details")
        text = do(t.cli(t.pid, "--diff"))
        self.type(do, t, text, "Discount", "9")
        self.press(do, t, text, "b", "Done")
        do(t.cli(t.pid, "--diff"))

    def second_window(self, do, t):
        where = ("--window", "south")
        text = do(t.cli(t.pid, *where))
        self.type(do, t, text, "Memo", "south only", *where)
        self.press(do, t, text, "b", "Stamp", *where)
        do(t.cli(t.pid, *where, "--diff"))


class Agentcursor:
    tool, variant, reads = tools.Agentcursor, "", True

    def fill(self, do, t):
        if self.reads: do(t.read())
        for label, value in FIELDS.items(): do(t.type(label, value))
        do(t.press("Paid"))
        do(t.change())

    def sheet(self, do, t):
        if self.reads: do(t.read())
        do(t.press("Details"))
        if self.reads: do(t.change())
        do(t.type("Discount", "9"))
        do(t.press("Done"))
        do(t.change())


class AgentcursorByName(Agentcursor):
    variant, reads = ", by name", False


ALL = [Quickhand, Cua, CuaByName, AgentDesktop, Axmd, Agentcursor, AgentcursorByName]


def named(events, name): return [(e.get("target"), e.get("value")) for e in events if e["event"] == name]


# Fixture, what an agent would be told, and whether the log shows exactly that.
TASKS = {
    "fill": ("form", "J1 without the popup: three fields and a box", lambda events, fields:
        all(fields[k] == v for k, v in FIELDS.items()) and fields["Amount"] == "" and [e for e in named(events, "value") if e[0] == "Paid"] == [("Paid", "on")]),
    "sheet": ("form", "J7: open the sheet, set a value, close it", lambda events, fields:
        named(events, "sheet_open") == [("Details", None)] and named(events, "sheet_close") == [("Details", "9")]),
    "menu": ("form", "J8: File, Export", lambda events, fields: named(events, "menu") == [("Export", None)]),
    "second_window": ("triple", "J6: write and press in the second of three windows", lambda events, fields:
        fields == {"Ledger north": "", "Ledger south": "south only", "Ledger west": ""} and [(e["target"], e["window"]) for e in events if e["event"] == "action"] == [("Stamp", "Ledger south")]),
}

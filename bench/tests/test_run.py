"""The harness, checked without any permission: real processes for the transports, stand-ins for the tool and the fixture."""
import argparse, json, os, sys, tempfile, unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import run, tools

SERVER = r'''
import json, sys
for line in sys.stdin:
    m = json.loads(line)
    if "id" not in m: continue
    result = {}
    if m["method"] == "tools/call":
        result = {"content": [{"type": "text", "text": "hi " + m["params"]["arguments"]["who"]}, {"type": "image", "data": ""}]}
    print(json.dumps({"jsonrpc": "2.0", "method": "notifications/noise"}), flush=True)
    print(json.dumps({"jsonrpc": "2.0", "id": m["id"], "result": result}), flush=True)
'''


class FakeFixture:
    app, pid = "Fake", 0

    def __init__(self): self.fields, self.count, self.pending = {"Reference": ""}, 0, []
    def reset(self):
        before, self.fields = self.fields, {"Reference": ""}
        return before
    def change(self): self.count += 1
    def events(self):
        out, self.pending = self.pending, []
        return out


class FakeTool(tools.Tool):
    """Does everything right, or claims to: `lies` answers ok and does nothing."""
    name, persistent = "fake", True

    def __init__(self, fixture, mode="honest"): self.f, self.mode, self.starts = fixture, mode, 0
    def start(self, app, pid): self.starts += 1
    def reply(self, text): return tools.Reply(text, 5)
    def read(self): return self.reply(f'Archive "Article 1" Changes: {self.f.count}')
    def find(self, label): return self.reply(label)
    def press(self, label):
        if self.mode == "honest": self.f.pending.append({"event": "action", "target": label})
        if self.mode == "wrong": self.f.pending.append({"event": "action", "target": "Delete line"})
        return self.reply("ok")
    def type(self, label, text):
        if self.mode == "honest": self.f.fields[label] = text
        return self.reply("ok")
    def value(self, label): return self.reply(self.f.fields[label])


class Harness(unittest.TestCase):
    def test_one_shot_process(self):
        r = tools.run([sys.executable, "-c", "import sys; print(sys.stdin.read() + 'é'); sys.exit(3)"], dict(os.environ), "x")
        self.assertEqual((r.text, r.failed), ("xé\n", True))
        self.assertGreater(r.cpu_ms, 0)
        self.assertGreater(r.rss_kb, 1000)

    def test_mcp(self):
        m = tools.Mcp([sys.executable, "-c", SERVER], dict(os.environ))
        r = m.call("greet", who="you")
        self.assertEqual((r.text, r.images, r.failed), ("hi you", 1, False))
        cpu, resident = run.usage([m.p.pid])
        self.assertGreater(cpu, 1)
        self.assertGreater(resident, 1000)
        m.close()

    def test_completion_comes_from_the_fixture(self):
        fixture = FakeFixture()
        for mode, press in [("honest", True), ("lies", False), ("wrong", False)]:
            tool = FakeTool(fixture, mode)
            self.assertEqual(run.attempt(tool, fixture, "form", "press")["ok"], press, mode)
            self.assertEqual(run.attempt(tool, fixture, "form", "type")["ok"], mode == "honest", mode)

    def test_a_broken_tool_is_a_result(self):
        tool = FakeTool(FakeFixture())
        tool.read = lambda: 1 / 0
        self.assertIn("ZeroDivisionError", run.attempt(tool, tool.f, "form", "read")["error"])

    def test_run_and_summary(self):
        fixture, rows, skipped = FakeFixture(), [], []
        good, bad, dead = FakeTool(fixture), FakeTool(fixture, "lies"), FakeTool(fixture, "dead")
        dead.start = lambda app, pid: 1 / 0
        record = lambda tool, kind, op, phase, row: rows.append(
            {"tool": tool.name, "mode": tool.mode, "fixture": kind, "op": op, "phase": phase, **row})
        run.bench([good, bad, dead], fixture, "form", argparse.Namespace(reps=2, warmup=1, cold=1), record, skipped)
        self.assertEqual(len(rows), 2 * 6 * 2 + 2)
        self.assertEqual(good.starts, 2)
        self.assertEqual(len(skipped), 1)
        text = run.summary({"name": "t", "machine": "m", "macos": "0", "reps": 2, "cold": 1, "not_measured": skipped}, rows)
        self.assertIn("| fake (lies) | 0/2 | n/a", text)
        self.assertIn("| fake (honest) | 2/2 | ", text)
        self.assertIn("did not start", text)
        widths = {line.count("|") for line in text.splitlines() if line.startswith("|")}
        self.assertEqual(widths, {12})

    def test_missing_operations_are_named_and_not_failures(self):
        tool, rows, skipped = FakeTool(FakeFixture()), [], []
        class ReadOnly(tools.Tool):
            name, mode = "reader", "x"
            def __init__(self): pass
            def read(self): return tools.Reply("Archive Article 1", 1)
        run.bench([ReadOnly()], tool.f, "form", argparse.Namespace(reps=1, warmup=0, cold=0), lambda *a: rows.append(a), skipped)
        self.assertEqual([r[2] for r in rows], ["read", "change"])
        self.assertEqual(skipped, ["reader (x) on form: cannot do find, press, type, value yet"])

    def test_percentile(self):
        self.assertEqual([run.percentile(range(1, 101), p) for p in (0, 50, 95, 100)], [1, 51, 95, 100])


if __name__ == "__main__":
    unittest.main()

"""The harness, checked without any permission: real processes for the transports, stand-ins for the tool and the fixture."""
import argparse, json, os, subprocess, sys, tempfile, unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import run, tools

run.locked = lambda: False      # these tests also run while the screen is locked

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
    def settle(self): pass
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
    def find(self, label): return self.reply({"Archiv": "Archive", "tem 12": "Item 12"}[label])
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

    def test_repeating_the_query_is_not_finding_it(self):
        tool = FakeTool(FakeFixture())
        for kind in ("form", "list"):
            self.assertTrue(run.attempt(tool, tool.f, kind, "find")["ok"])
            tool.find = lambda label: tool.reply(f'0 of 5 elements match query "{label}"')
            self.assertFalse(run.attempt(tool, tool.f, kind, "find")["ok"])
            del tool.find

    def test_tools_take_turns_at_going_first(self):
        fixture, order = FakeFixture(), []
        run.bench([FakeTool(fixture, m) for m in "ab"], fixture, "list", argparse.Namespace(reps=2, warmup=0, cold=0, budget=60),
                  lambda t, k, o, p, r: order.append(t.mode), [])
        self.assertEqual("".join(order), "ababab" + "bababa")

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
        run.bench([good, bad, dead], fixture, "form", argparse.Namespace(reps=2, warmup=1, cold=1, budget=60), record, skipped)
        self.assertEqual(len(rows), 2 * 6 * 2 + 2)
        self.assertEqual(good.starts, 2)
        self.assertEqual(len(skipped), 1)
        text = run.summary({"name": "t", "machine": "m", "macos": "0", "reps": 2, "cold": 1, "load_start": 1, "load_end": 2, "not_measured": skipped}, rows)
        self.assertIn("| fake (lies) | 0/2 | n/a", text)
        self.assertIn("| fake (honest) | 2/2 | ", text)
        self.assertIn("did not start", text)
        widths = {line.count("|") for line in text.splitlines() if line.startswith("|")}
        self.assertEqual(widths, {13})

    def test_missing_operations_are_named_and_not_failures(self):
        tool, rows, skipped = FakeTool(FakeFixture()), [], []
        class ReadOnly(tools.Tool):
            name, mode = "reader", "x"
            def __init__(self): pass
            def read(self): return tools.Reply("Archive Article 1", 1)
        run.bench([ReadOnly()], tool.f, "form", argparse.Namespace(reps=1, warmup=0, cold=0, budget=60), lambda *a: rows.append(a), skipped)
        self.assertEqual([r[2] for r in rows], ["read", "change"])
        self.assertEqual(skipped, ["reader (x) on form: cannot do find, press, type, value yet"])

    def test_a_slow_call_is_cut_off_and_named(self):
        old, tools.limit = tools.limit, 0.3
        self.addCleanup(setattr, tools, "limit", old)
        with self.assertRaises(tools.TooSlow): tools.run(["/bin/sleep", "5"], dict(os.environ))
        silent = tools.Mcp([sys.executable, "-c", SERVER.replace('if "id" not in m', 'if m["method"] == "tools/call": import time; time.sleep(5)\n    if "id" not in m')], dict(os.environ))
        with self.assertRaises(tools.TooSlow): silent.call("x", who="y")
        silent.close()

        fixture, rows, notes = FakeFixture(), [], []
        slow, good = FakeTool(fixture, "slow"), FakeTool(fixture)
        slow.find = lambda label: tools.run(["/bin/sleep", "5"], dict(os.environ))
        run.bench([slow, good], fixture, "list", argparse.Namespace(reps=3, warmup=1, cold=0, budget=60),
                  lambda t, k, o, p, r: rows.append((t.mode, o, r["ok"], r.get("too_slow"))), notes)
        self.assertEqual([r for r in rows if r[:2] == ("slow", "find")], [("slow", "find", False, True)])
        self.assertEqual(len([r for r in rows if r[:2] == ("honest", "find")]), 3)
        self.assertEqual((slow.starts, good.starts), (2, 1))
        self.assertEqual(notes, ["fake (slow) on list: find is too slow: no answer in 0.3 s, dropped"])

    def test_a_tool_that_fails_to_start_is_stopped_again(self):
        fixture, notes, stopped, rows = FakeFixture(), [], [], []
        bad, good = FakeTool(fixture, "bad"), FakeTool(fixture)
        def fail(app, pid): raise tools.TooSlow
        bad.start, bad.stop = fail, lambda: stopped.append("bad")
        run.bench([bad, good], fixture, "list", argparse.Namespace(reps=1, warmup=0, cold=0, budget=60), lambda t, *a: rows.append(t.mode), notes)
        self.assertEqual((stopped, set(rows)), (["bad"], {"honest"}))
        self.assertIn("fake (bad) on list: did not start, too slow", notes[0])

    def test_a_locked_screen_is_waited_out_and_the_repetition_repeated(self):
        fixture, rows, notes, screen = FakeFixture(), [], [], {"locked": False}
        def look():
            was, screen["locked"] = screen["locked"], False     # somebody unlocks it as soon as it was noticed
            return was
        tool = FakeTool(fixture)
        def read():
            if not rows and not screen.get("once"): screen.update(locked=True, once=True); return tools.Reply("the app itself", 1)
            return FakeTool.read(tool)
        tool.read = read
        old, run.locked = run.locked, look
        self.addCleanup(setattr, run, "locked", old)
        run.bench([tool], fixture, "list", argparse.Namespace(reps=2, warmup=0, cold=0, budget=60), lambda t, k, o, p, row: rows.append((o, row["ok"])), notes)
        self.assertEqual(len(rows), 6)
        self.assertEqual({ok for o, ok in rows if o != "read"}, {True})
        self.assertIn("list: the screen was locked during the run, 1 repetitions were done again", notes)

    def test_the_time_budget_keeps_what_it_has(self):
        fixture, rows, notes = FakeFixture(), [], []
        tool = FakeTool(fixture)
        run.bench([tool], fixture, "list", argparse.Namespace(reps=5, warmup=0, cold=0, budget=0), lambda *a: rows.append(a), notes)
        self.assertEqual(len(rows), 3)
        self.assertIn("find used up its 0 s after 1 of 5 repetitions", notes[-1])

    def test_failures_say_what_the_tool_said_without_paths(self):
        tool = FakeTool(FakeFixture())
        tool.read = lambda: tools.Reply("cannot open /tmp/x.sock now", 1, failed=True)
        self.assertEqual(run.attempt(tool, tool.f, "form", "read")["said"], "cannot open PATH now")

    def test_a_killed_run_keeps_its_rows_and_read_only_never_acts(self):
        """main() itself, with stand-ins for the builds, the permission and the fixture."""
        code = """
import os, signal, sys
sys.path[:0] = [sys.argv[1] + "/bench", sys.argv[1] + "/bench/tests"]
import run, test_run, tools
run.ROOT, number = sys.argv[2], int(sys.argv[3])
import types
run.subprocess = types.SimpleNamespace(DEVNULL=None, run=lambda *a, **k: None, check_output=lambda *a, **k: "M", Popen=lambda *a, **k: None)
run.preflight = lambda: {"accessibility": True, "screen_locked": False, "screen_recording": True}
calls = []
class F(test_run.FakeFixture):
    def __init__(self, *a): super().__init__()
    def close(self): pass
class T(test_run.FakeTool):
    bin = "/bin/sh"
    def __init__(self, *a): super().__init__(None)
    def start(self, app, pid): self.f = fixture
    def version(self): return "1"
    def read(self):
        calls.append("read")
        if len(calls) == 6: os.kill(os.getpid(), number)
        return super().read()
class Shot(T): mode = "with screenshot"
fixture = F()
run.open_fixture = lambda *a: fixture
tools.ALL = [T, Shot]
sys.argv = ["run.py", "--name", "t", "--read-only", "--reps", "50", "--warmup", "0", "--fixtures", "form"]
run.main()
"""
        root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
        for sig, has_summary in [(15, True), (9, False)]:
            with tempfile.TemporaryDirectory() as tmp:
                ran = subprocess.run([sys.executable, "-c", code, root, tmp, str(sig)], capture_output=True, text=True, timeout=20)
                self.assertTrue(os.path.exists(tmp + "/bench/results"), ran.stderr)
                self.assertNotEqual(ran.returncode, 0)
                [directory] = os.listdir(tmp + "/bench/results")
                files = os.listdir(f"{tmp}/bench/results/{directory}")
                self.assertEqual("summary.md" in files, has_summary, sig)
                self.assertIn("meta.json", files)
                with open(f"{tmp}/bench/results/{directory}/ops.jsonl") as f: rows = [json.loads(line) for line in f]
                self.assertEqual({r["op"] for r in rows}, {"read", "change", "find"})
                self.assertEqual({r["mode"] for r in rows}, {"honest"})
                self.assertTrue(3 < len(rows) < 50, len(rows))

    def test_the_parts_of_a_call_add_up(self):
        times = {"total": 40, "app": 30, "trips": 100, "system": 4, "text": 1, "settle": 0}
        rows = [{"fixture": "form", "op": "read", "phase": "warm", "ok": True, "ms": ms, "app_cpu_ms": 20, "times": times} for ms in [42] * 6 + [900]]
        self.assertEqual(run.where_the_time_goes(rows)[-1], "| form, read | 42.0 | 100 | 0.300 | 30.0 | 20.0 | 4.0 | 5.0 | 1.0 | 0.0 | 2.0 |")
        self.assertEqual(run.where_the_time_goes([{**rows[0], "times": None}]), [])
        table = run.floor_table({"form": {"elements": 85, "ms": {"trip": [3, 1, 2], "once": [5]}}, "list": {"error": "no window"}})
        self.assertEqual(table[-3:], ["| form | 85 | trip | 2.0 | 1.0 |", "| form | 85 | once | 5.0 | 5.0 |", "| list | n/a | no window | n/a | n/a |"])

    def test_percentile(self):
        self.assertEqual([run.percentile(range(1, 101), p) for p in (0, 50, 95, 100)], [1, 51, 95, 100])


if __name__ == "__main__":
    unittest.main()

"""The idioms of the compared tools against replies in their format, and the verdicts of X3 and X4."""
import json, os, sys, unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import background, compare, idioms, tools

ROWS = [("textfield", l) for l in ("Customer", "Reference", "Note", "Discount", "Memo")] + [("checkbox", "Paid")] + [("button", l) for l in ("Details", "Done", "Stamp")]
SCREEN = {
    "quickhand": "\n".join(f'+ e{i} {dict(textfield="field").get(r, r)} "{l}"' for i, (r, l) in enumerate(ROWS)),
    "axmd": "\n".join(f'+ {i} {dict(textfield="t", checkbox="c", button="b")[r]} "{l}"' for i, (r, l) in enumerate(ROWS)),
    "agent-desktop": json.dumps({"data": {"tree": {"role": "window", "name": "W", "children": [{"role": "statictext", "name": "Customer"}] + [{"ref_id": f"@s1a:e{i}", "role": r, "name": l} for i, (r, l) in enumerate(ROWS)]}}}),
}


class Stand:
    """Answers every call with the whole screen and keeps what was asked."""
    pid, window = 7, 3

    def __init__(self, tool): self.name, self.asked, self.mcp = tool.name, [], self
    def note(self, *args, **named):
        self.asked.append([*args, *([named] if named else [])])
        return tools.Reply(SCREEN.get(self.name, ""), 10)
    ask = call = cli = note
    def read(self): return self.note("read")
    def change(self): return self.note("change")
    def type(self, label, text): return self.note("type", label, text)
    def press(self, label): return self.note("press", label)


def calls(way, task):
    stand = Stand(way.tool)
    getattr(way(), task)(lambda reply: reply.text, stand)
    return stand.asked


class Compare(unittest.TestCase):
    def test_every_idiom_finds_its_way(self):
        counts = {w.tool.name + w.variant: [len(calls(w, t)) for t in idioms.TASKS if hasattr(w, t)] for w in idioms.ALL}
        self.assertEqual(counts, {"quickhand": [2, 3, 1, 2], "cua-driver": [2, 3, 1, 1], "cua-driver, by name": [1, 1, 1, 1], "agent-desktop": [3, 5],
                                  "axmd": [6, 6, 4], "agentcursor": [6, 6], "agentcursor, by name": [5, 4]})
        self.assertEqual(calls(idioms.Quickhand, "sheet")[-1], ["act", "set", "e3", "9", "then", "press", "e7"])
        self.assertEqual(calls(idioms.Axmd, "second_window")[1], [7, "--window", "south", "--type", "4", "south only"])
        batch = json.loads(calls(idioms.AgentDesktop, "fill")[1][1]["commands_json"])
        self.assertEqual([batch[0], batch[-1]], [{"command": "set-value", "args": {"ref_id": "@s1a:e0", "value": "Ada Example"}}, {"command": "click", "args": {"ref_id": "@s1a:e5"}}])

    def test_x3_names_the_closest_tool(self):
        row = lambda tool, task, size, ok=True: {"tool": tool, "task": task, "ok": ok, "bytes": size, "calls": 2}
        rows = [row("quickhand", "fill", 600), row("quickhand", "menu", 1), row("far", "fill", 2000), row("near", "fill", 1000), row("near", "sheet", 1), row("failed", "fill", 1, False)]
        self.assertIn("X3: 60 percent of the bytes of near", compare.x3(rows)[-1])
        self.assertIn("claim of token efficiency is dropped", compare.x3([row("quickhand", "fill", 800), row("near", "fill", 1000)])[-1])
        self.assertEqual(compare.x3([]), ["X3: nothing to compare"])

    def test_what_the_user_noticed(self):
        typed = [{"event": "typed", "value": c} for c in "abcdef"]
        seen = background.noticed(typed, [{"event": "char", "value": c} for c in "abdXef"] + [{"event": "window_resign"}])
        self.assertEqual((seen["typed"], seen["U2 lost the key window"], seen["U4 keys lost or strange"]), (6, 1, 2))
        self.assertEqual(background.noticed(typed, [{"event": "char", "value": c} for c in "abcdef"])["U4 keys lost or strange"], 0)
        self.assertIn("below 90 percent on J3 web", background.x4([{"fixture": "web", "ok": False}, {"fixture": "form", "ok": True}]))


if __name__ == "__main__":
    unittest.main()

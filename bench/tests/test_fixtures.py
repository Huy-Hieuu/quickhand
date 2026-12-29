"""The fixture logs, checked without any permission: each fixture drives its own controls with --selftest."""
import json, os, subprocess, tempfile, unittest

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))


def selftest(name, executable=None):
    with tempfile.TemporaryDirectory() as tmp:
        log = os.path.join(tmp, "log.jsonl")
        binary = os.path.join(ROOT, ".build/fixtures", name + ".app", "Contents/MacOS", executable or name)
        subprocess.run([binary, "--selftest", "--log", log], check=True, timeout=30, stderr=subprocess.DEVNULL)
        with open(log) as f:
            return [json.loads(line) for line in f]


def pick(events, event, *keys):
    return [tuple(e.get(k) for k in keys) for e in events if e["event"] == event]


class Fixtures(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        subprocess.run([os.path.join(ROOT, "bench/fixtures/build.sh")], check=True, stdout=subprocess.DEVNULL)

    def test_form(self):
        log = selftest("QHForm")
        [(labels, ids)] = pick(log, "exposed", "labels", "ids")
        for name in ["Customer", "Reference", "Amount", "Note", "Passcode", "Paid", "Urgent", "Currency", "Send"]:
            self.assertIn(name, labels)
            self.assertIn(name.lower(), ids)
        self.assertEqual(pick(log, "send_enabled", "after", "value"),
                         [("accessibility value write", False), ("key event", True)])
        self.assertEqual(pick(log, "action", "target"), [("Send",)])
        values = pick(log, "value", "target", "value")
        for expected in [("Paid", "on"), ("Currency", "USD"), ("Passcode", "2 characters"), ("Discount", "9")]:
            self.assertIn(expected, values)
        self.assertEqual(pick(log, "select", "target")[0], ("Article 3",))
        self.assertEqual(pick(log, "sheet_close", "value"), [("9",)])
        # The last reset shows what the fields held, also for values that posted no change event.
        self.assertEqual(pick(log, "reset", "fields")[-1][0]["Amount"], "5")
        self.assertEqual(pick(log, "menu", "target"), [("Export",)])
        self.assertEqual(pick(log, "changed", "value"), [(1,)])
        self.assertEqual(len({kind for kind, in pick(log, "varied", "value")}), 12)

    def test_web(self):
        if not os.path.exists(ROOT + "/.build/fixtures/QHWeb.app"): self.skipTest("not built, run bench/fixtures/web/build.sh")
        subprocess.run([ROOT + "/bench/fixtures/web/build.sh"], check=True)
        log = selftest("QHWeb", "Electron")
        self.assertEqual(pick(log, "send_enabled", "after", "value", "shown"), [("outside write", False, "7"), ("key event", True, "5")])
        self.assertEqual(pick(log, "ignored", "target"), [("Amount",)])
        self.assertEqual(len({kind for kind, in pick(log, "varied", "value")}), 12)
        self.assertEqual(pick(log, "action", "target"), [("Send",)])
        self.assertEqual(pick(log, "reset", "fields")[-1][0]["Amount"], "5")

    def test_list(self):
        log = selftest("QHList")
        self.assertEqual(pick(log, "select", "target"), [("Item 4,321",)])
        self.assertGreater(max(first for first, in pick(log, "scroll", "first")), 50)

    def test_triple(self):
        log = selftest("QHTriple")
        self.assertEqual(pick(log, "action", "target", "window"), [("Stamp", "Ledger south")])
        self.assertEqual(pick(log, "reset", "fields")[-1][0], {"Ledger north": "", "Ledger south": "", "Ledger west": "west only"})

    def test_chat(self):
        log = selftest("QHChat")
        self.assertEqual(pick(log, "send_shown", "value"), [(True,)])
        self.assertEqual(pick(log, "attached", "bytes"), [(3,)])
        sent = pick(log, "sent", "to", "text", "file")
        self.assertEqual([s[:2] for s in sent], [("Ada Example (You)", "see you"), ("Ada Example (You)", "look")])
        self.assertTrue(sent[1][2].endswith(".png") and sent[0][2] == "")
        self.assertIn(("Ben Example",), pick(log, "opened", "value"))

    def test_user(self):
        self.assertEqual(pick(selftest("QHUser"), "char", "value"), [("a",), ("b",), ("c",)])


if __name__ == "__main__":
    unittest.main()

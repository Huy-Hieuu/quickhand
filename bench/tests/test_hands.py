"""The live check without a Mac to act on: a stand-in answers, and the check has to judge, stop and keep quiet the right way."""
import json, os, sys, unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import hands

hands.time.sleep = lambda _: None

NAME = "Somebody Private (You)"


class Quiet:
    def round(self): return {"front_changes": 0, "came_to_front": [], "pointer_moved": False, "clipboard_same": True}


class Stand:
    """Answers like the engine. `text`, `image` and `headless` say how each send ends."""
    def __init__(self, **ends): self.ends, self.calls, self.approved, self.left = {"text": "sent", "image": "sent", "headless": "sent", **ends}, [], set(), 0

    def answer(self, words):
        what = words[3].split()[1]
        said = self.ends.get(what, "sent")
        return (0 if said == "sent" else 1), f'{said} the conversation with "{NAME}" shows it'

    def person(self, *words):
        self.calls.append(words)
        if words[0] == "see": return 0, f'e1 window "WhatsApp"\n e2 heading "\\u{{200e}}{NAME}"\n e3 field "Message" =""\n e4 text "a private line"\n(4 elements)'
        if words[0] == "approve": self.approved.add(self.waits); return 0, "approved"
        if words[0] == "grant": self.left = int(words[words.index("--count") + 1]); return 0, "grant"
        if words[0] == "send":
            if words not in self.approved: self.waits = words; return 1, "not_sent needs_permission id=0badcafe class=send"
            self.approved.remove(words)
            return self.answer(words)
        return 0, ""

    def script(self, *words):
        self.calls.append(("--headless", *words))
        if not self.left: return 4, "not_sent refused class=send"
        self.left -= 1
        code, text = self.answer(words)
        return (3 if text.startswith("unknown") else code), text

    def sends(self): return [w[3].split()[1] if w[0] == "send" else "headless " + w[4].split()[1] for w in self.calls if "send" in w[:2]]


def whatsapp(stand, answers):
    answers = iter(answers)
    check = hands.Check(stand, Quiet(), ask=lambda _: next(answers))
    check.part = "whatsapp"
    try: check.whatsapp(os.environ.get("TMPDIR", "/tmp").rstrip("/")); ended = None
    except hands.Stop as stop: ended = str(stop)
    return check, ended


class Hands(unittest.TestCase):
    def test_the_whole_way(self):
        stand = Stand()
        check, ended = whatsapp(stand, [NAME, "SELF", "y", "y", "y"])
        self.assertIsNone(ended)
        self.assertTrue(all(r["good"] for r in check.rows), check.rows)
        self.assertEqual(stand.sends(), ["text", "text", "image", "image", "headless headless", "headless too"])
        # Nobody's name and no line from the screen is in what gets written.
        self.assertNotIn("rivate", json.dumps(check.rows))
        self.assertTrue(all(w[w.index("to") + 1] == NAME for w in stand.calls if "send" in w[:2]))

    def test_only_the_chat_with_oneself(self):
        for answers in [[NAME, "y"], [NAME, ""], ["", "SELF"], ["Another Name", "SELF"]]:
            stand = Stand()
            _, ended = whatsapp(stand, answers)
            self.assertIn("nothing was sent", ended)
            self.assertEqual(stand.sends(), [])

    def test_an_unknown_send_ends_it(self):
        for what, before in [("text", ["text", "text"]), ("image", ["text", "text", "image", "image"])]:
            stand = Stand(**{what: "unknown"})
            _, ended = whatsapp(stand, [NAME, "SELF", "y", "y", "y", "y"])
            self.assertIn("unknown", ended)
            self.assertEqual(stand.sends(), before)

    def test_a_wrong_answer_of_a_person_is_a_failure(self):
        check, _ = whatsapp(Stand(), [NAME, "SELF", "n", "y", "y"])
        self.assertEqual([r["step"] for r in check.rows if not r["good"]], ["text: a person looked"])

    def test_words_of_the_screen_are_taken_out(self):
        self.assertEqual(hands.bare(r'sent to "A \"B\" C" in "D"'), 'sent to "..." in "..."')


if __name__ == "__main__":
    unittest.main()

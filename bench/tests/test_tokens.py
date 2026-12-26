"""bench/tokens.py compares formats, so each of them has to hold the same facts."""
import json, os, sys, unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import tokens

REPLY = r'''2 windows, this is e1, others: e40 "Other"
e1 window "Invoice \"0042\""
 e2 field "Amount, net" ="12\n50" focused
 e3 field "Passcode" secure disabled
 e4 checkbox "Paid" =on
 e5 text "aaa"...(340 characters)
 e6 list "Lines" 2 of 240 rows shown
  e7 row "Paper e9 button" "1.50"
  e8 row "Ink\u{202e}" "true"
  e9 row "Pen" "3" selected
   e10 button "Open"
(10 elements, 238 rows not shown, 4 ms)'''


class Tokens(unittest.TestCase):
    def test_the_same_facts_in_each(self):
        n, texts = tokens.formats(REPLY)
        self.assertEqual(n, 10)
        [window] = json.loads(texts["compact JSON"])
        self.assertEqual(window["label"], 'Invoice "0042"')
        amount, passcode, paid, text, lines = window["children"]
        self.assertEqual(amount, {"ref": "e2", "role": "field", "label": "Amount, net", "value": "12\n50", "focused": True})
        self.assertEqual(passcode, {"ref": "e3", "role": "field", "label": "Passcode", "secure": True, "disabled": True})
        self.assertEqual((paid["value"], text["label"]), (True, "aaa...(340 characters)"))
        self.assertEqual((lines["shown"], lines["total"], len(lines["children"])), (2, 240, 3))
        self.assertEqual(lines["children"][1]["label"], ["Ink\u202e", "true"])
        self.assertEqual(lines["children"][2]["children"][0]["ref"], "e10")
        toon = texts["TOON"].splitlines()
        self.assertEqual(toon[0], "elements[8]{ref,depth,role,label,value,rows,state}:")
        self.assertIn('  e2,1,field,"Amount, net","12\\n50",,focused', toon)
        self.assertEqual(toon[-3:], ["e6[2]{ref,c1,c2}:", '  e7,Paper e9 button,"1.50"', '  e8,Ink\u202e,"true"'])
        self.assertIn('  e7,"Paper e9 button","1.50"', texts["TOON, screen text quoted"])
        self.assertEqual([len(a) - len(b) for a, b in zip(texts["our lines"].split("\n"), texts["our lines, one space less"].split("\n"))], [0] + [1] * 9)

    def test_a_line_that_is_not_understood_ends_it(self):
        with self.assertRaises(ValueError): tokens.formats('e1 window "A"\n e2 something new\n(2 elements, 1 ms)')


if __name__ == "__main__":
    unittest.main()

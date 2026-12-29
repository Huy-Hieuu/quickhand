import os, sys, unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import menus


class Menus(unittest.TestCase):
    def test_the_log_decides_and_not_the_reply(self):
        opened, closed, mark = {"event": "menu_open"}, {"event": "menu_close"}, {"event": "menu", "target": "Mark"}
        none = menus.judge("step 1 no_change via=ax the app said yes and no menu appeared. It may", [], "Mark")
        self.assertEqual((none["app_said_yes"], none["menu_seen"], none["done"], none["menu_left_open"]), (True, False, False, False))
        good = menus.judge("step 1 ok via=foreground\ndisrupted: the app was in front", [{"event": "app_active"}, opened, closed, mark], "Mark")
        self.assertTrue(good["menu_seen"] and good["done"] and good["disrupted"] and good["came_to_front"] and not good["menu_left_open"])
        self.assertTrue(menus.judge("step 1 unverified via=ax a menu", [opened], "Mark")["menu_left_open"])
        self.assertFalse(menus.judge("step 1 refused it has no context menu", [], "Mark")["app_said_yes"])
        text = menus.summary({"name": "x"} | META, [{"step": "context", "place": "behind", **none}] * 3)
        self.assertIn("| context | behind | 3/3 | 0/3 | 0/3 | 0 | 0 | 0 | 0 | 0 | no_change 3 |", text)


META = {}
menus.run.conditions = lambda meta: ""

if __name__ == "__main__":
    unittest.main()

"""The engine process, its socket and the CLI client, as far as they work without the Accessibility permission."""
import glob, json, os, shutil, socket, subprocess, tempfile, threading, time, unittest

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))


class Engine(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        subprocess.run([ROOT + "/build.sh"], check=True, stdout=subprocess.DEVNULL)
        cls.app = ROOT + "/.build/Quickhand.app"

    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="qh", dir="/tmp")
        self.env = {**os.environ, "QUICKHAND_DIR": self.dir}
        # A bare copy outside the bundle, so no test starts an engine by accident.
        self.bin = self.dir + "/quickhand"
        shutil.copy(self.app + "/Contents/MacOS/quickhand", self.bin)
        self.engines = []

    def tearDown(self):
        for e in self.engines:
            e.kill()
            e.wait()
        shutil.rmtree(self.dir)

    def run_client(self, *args, binary=None):
        return subprocess.run([binary or self.bin, *args], env=self.env, capture_output=True, text=True, timeout=20)

    def serve(self):
        e = subprocess.Popen([self.bin, "serve"], env=self.env, stderr=subprocess.DEVNULL)
        self.engines.append(e)
        for _ in range(500):
            if self.connect(): return e
            time.sleep(0.01)
        self.fail("no engine")

    def connect(self):
        s = socket.socket(socket.AF_UNIX)
        s.settimeout(10)
        try: s.connect(self.dir + "/engine.sock")
        except OSError:
            s.close()
            return None
        self.addCleanup(s.close)
        return s

    def ask(self, s, *args):
        s.sendall(json.dumps({"client": "t", "args": args}).encode() + b"\n")
        return json.loads(s.makefile().readline())

    def test_client_without_engine_runs_nothing_itself(self):
        r = self.run_client("apps")
        self.assertEqual((r.returncode, r.stdout), (1, ""))
        self.assertIn("no engine is running", r.stderr)

    def test_requests(self):
        self.serve()
        r = self.run_client("apps")
        self.assertEqual(r.returncode, 0, r.stderr)
        r = self.run_client("act", "press")
        self.assertEqual((r.returncode, r.stderr.split()[0]), (1, "bad_request"))
        s = self.connect()
        self.assertTrue(self.ask(s, "apps")["ok"])
        self.assertFalse(self.ask(s, "see", "--app", "no such app")["ok"])
        self.assertEqual(self.run_client("stop").stdout, "stopped\n")
        self.engines[0].wait(5)
        self.assertFalse(os.path.exists(self.dir + "/engine.sock"))

    def test_times_come_only_when_asked_for(self):
        self.serve()
        s = self.connect()
        self.assertNotIn("times", self.ask(s, "apps"))
        s.sendall(b'{"client":"t","args":["apps"],"times":true}\n')
        times = json.loads(s.makefile().readline())["times"]
        self.assertGreater(times["system"], 0)      # the window list
        self.assertEqual(times["trips"], 0)         # no app was asked
        self.assertGreaterEqual(times["total"], times["system"])

    def test_modes_and_one_engine(self):
        self.serve()
        self.assertEqual(os.stat(self.dir + "/engine.sock").st_mode & 0o077, 0)
        second = self.run_client("serve")
        self.assertIn("already running", second.stderr)
        self.assertTrue(self.ask(self.connect(), "apps")["ok"])

    def test_mcp(self):
        """The whole way: a client process, the front, the socket and the engine."""
        binary = self.app + "/Contents/MacOS/quickhand"
        p = subprocess.Popen([binary, "mcp"], env=self.env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        def rpc(method, **params):
            p.stdin.write(json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}) + "\n")
            p.stdin.flush()
            return json.loads(p.stdout.readline())["result"]
        try:
            self.assertEqual(rpc("initialize", protocolVersion="2025-06-18")["serverInfo"]["name"], "quickhand")
            rpc("tools/list")
            self.assertIsNone(self.connect())       # nothing runs before it is needed
            self.assertFalse(rpc("tools/call", name="see", arguments={})["isError"])
            self.assertEqual(self.run_client("stop").stdout, "stopped\n")
            self.assertFalse(rpc("tools/call", name="see", arguments={})["isError"])       # and it comes back
            self.assertTrue(rpc("tools/call", name="act", arguments={"steps": [["press", "e1"]]})["isError"])
        finally:
            p.stdin.close()
            p.wait(5)
            p.stdout.close()
            self.run_client("stop")
        self.assertEqual(p.returncode, 0)

    def test_the_signature(self):
        info = subprocess.run(["codesign", "-dv", self.app], capture_output=True, text=True).stderr
        self.assertIn("Identifier=dev.quickhand.engine", info)
        self.assertRegex(info, r"flags=0x\w+\(.*runtime")
        # A name that does not exist is an error and not an ad hoc signature, and the app that was there stays.
        before = os.stat(self.app + "/Contents/MacOS/quickhand").st_ino
        r = subprocess.run([ROOT + "/build.sh"], env={**os.environ, "QUICKHAND_SIGN_IDENTITY": "no such certificate 0042"}, capture_output=True, text=True)
        self.assertEqual(r.returncode, 1)
        self.assertIn("not signed with", r.stderr)
        self.assertEqual(os.stat(self.app + "/Contents/MacOS/quickhand").st_ino, before)

    def test_nothing_that_ships_can_approve(self):
        """The finger of the tests is in the test target only, and sensitive actions are off until the policy lets them ask."""
        def has(path, name):
            with open(path, "rb") as f: return name in f.read()
        shipped = self.app + "/Contents/MacOS/quickhand"
        self.assertFalse(has(shipped, b"FakePresence"))
        self.assertTrue(has(shipped, b"Approvals"))         # names of types are in there, so the line above means something
        tests = glob.glob(ROOT + "/.build/debug/*.xctest/Contents/MacOS/*")
        if tests: self.assertTrue(any(has(t, b"FakePresence") for t in tests))
        self.serve()
        r = self.run_client("approve", "00000000")
        self.assertEqual((r.returncode, r.stderr), (1, "refused sensitive actions are off, so there is nothing to approve\n"))
        self.assertIn("sensitive actions: off", self.run_client("doctor").stdout)
        # Switched on, an approval still needs a step that waits, and none does. Nothing here can raise a sheet.
        with open(self.dir + "/policy.txt", "w") as f: f.write("sensitive touchid\n")
        self.assertNotIn("sensitive actions: off", self.run_client("doctor").stdout)
        r = self.run_client("approve", "00000000")
        self.assertEqual(r.returncode, 1)
        self.assertRegex(r.stderr, "^(no_permission|screen_locked|not_found) ")

    def test_headless_is_one_line_and_a_code(self):
        def run(*args):
            r = self.run_client("--headless", *args)
            self.assertEqual((r.stderr, r.stdout.count("\n")), ("", 1), args)
            said = json.loads(r.stdout)
            self.assertEqual((said["exit"], said["ok"]), (r.returncode, r.returncode == 0), args)
            return said
        self.assertEqual(run("apps")["exit"], 6)            # no engine, and a bare binary starts none
        self.assertEqual(run("send", "--app", "x", "hi", "to", "y")["code"], "no_engine")
        self.serve()
        self.assertEqual(run("apps")["code"], "ok")
        self.assertEqual(run("act", "press")["exit"], 2)
        for verb in ["approve", "grant", "serve", "mcp", "nope"]: self.assertEqual(run(verb)["exit"], 2)
        self.assertEqual(run()["exit"], 2)
        sent = run("send", "--app", "no such app", "hi", "to", "y")
        self.assertEqual(sent["code"], "not_sent")
        self.assertIn(sent["why"], ["no_permission", "screen_locked", "not_found"])
        self.assertEqual(run("grants")["text"], "(no grants)")
        self.assertEqual(run("look", "--app", "x")["exit"], 2)
        self.assertEqual(run("stop")["text"], "stopped")

    def test_an_engine_that_goes_leaves_a_send_unknown(self):
        """The request was taken and no answer came, so it may have been done. Never `not_sent`, which would invite a second try."""
        server = socket.socket(socket.AF_UNIX)
        self.addCleanup(server.close)
        server.bind(self.dir + "/engine.sock")
        server.listen(1)
        def drop():
            for _ in range(2):
                c, _ = server.accept()
                c.recv(65536)
                c.close()
        t = threading.Thread(target=drop, daemon=True)
        t.start()
        r = self.run_client("--headless", "send", "--app", "x", "hi", "to", "y")
        self.assertEqual((r.returncode, json.loads(r.stdout)["code"]), (3, "unknown"))
        self.assertEqual(self.run_client("--headless", "see", "--app", "x").returncode, 6)
        t.join(5)

    def test_look_leaves_no_file_behind(self):
        """Without the permission or a window there is no image, and then no empty file either. A file that exists is never written over."""
        self.serve()
        out = self.dir + "/image"
        r = self.run_client("look", "--app", "no such app", "--out", out)
        self.assertEqual((r.returncode, r.stdout), (1, ""))
        self.assertFalse(os.path.exists(out))
        with open(out, "w") as f: f.write("mine")
        self.assertIn("File exists", self.run_client("look", "--app", "no such app", "--out", out).stderr)
        with open(out) as f: self.assertEqual(f.read(), "mine")
        self.assertIn("--out", self.run_client("look", "--app", "x").stderr)

    def test_help_needs_no_engine(self):
        for words in [["--help"], ["act", "--help"], ["see", "-h"]]:
            r = self.run_client(*words)
            self.assertEqual((r.returncode, r.stdout.startswith("quickhand apps")), (0, True), words)

    def test_doctor(self):
        with open(self.dir + "/policy.txt", "w") as f: f.write("allow org.example.ledger\n")
        self.serve()
        r = self.run_client("doctor")
        self.assertEqual(r.stderr, "")
        self.assertEqual(r.returncode, int("NOT granted" in r.stdout))
        self.assertIn("org.example.ledger", r.stdout)
        self.assertIn("started by another program", r.stdout)

    def test_open_directory_is_refused(self):
        os.chmod(self.dir, 0o755)
        self.assertIn("mode 0700", self.run_client("apps").stderr)
        self.assertIn("mode 0700", self.run_client("serve").stderr)
        os.chmod(self.dir, 0o700)

    def test_a_crash_leaves_no_block(self):
        self.serve().kill()
        self.engines[0].wait()
        self.assertTrue(os.path.exists(self.dir + "/engine.sock"))
        self.serve()
        self.assertEqual(self.run_client("apps").returncode, 0)

    def test_bad_peers_do_not_stop_the_engine(self):
        self.serve()
        silent = self.connect()
        junk = self.connect()
        junk.sendall(b"junk\n")
        self.assertIn(b"bad_request", junk.recv(1000))
        endless = self.connect()
        try:
            for _ in range(40): endless.sendall(b"x" * 65536)
        except OSError: pass
        # Clients that leave before the answer: writing to them must not end the engine.
        for _ in range(100):
            gone = self.connect()
            gone.sendall(b'{"client":"t","args":["nope"]}\n')
            gone.close()
        self.assertIsNone(self.engines[0].poll())
        replies = []
        threads = [threading.Thread(target=lambda: replies.append(self.ask(self.connect(), "apps")["ok"])) for _ in range(20)]
        for t in threads: t.start()
        for t in threads: t.join()
        self.assertEqual(replies, [True] * 20)
        silent.close()

    def test_the_bundle_starts_its_engine_through_the_launcher(self):
        binary = self.app + "/Contents/MacOS/quickhand"
        first = self.run_client("apps", binary=binary)
        self.assertEqual(first.returncode, 0, first.stderr)
        pids = subprocess.run(["lsof", "-t", self.dir + "/engine.lock"], capture_output=True, text=True).stdout.split()
        self.assertEqual(len(pids), 1)
        parent = subprocess.run(["ps", "-o", "ppid=", "-p", pids[0]], capture_output=True, text=True).stdout.strip()
        self.assertEqual(parent, "1")
        # No icon in the Dock and none in the menu bar: the system knows it as a background app.
        self.assertIn('"UIElement"', subprocess.run(["lsappinfo", "info", "-only", "ApplicationType", pids[0]], capture_output=True, text=True).stdout)
        report = self.run_client("doctor", binary=binary).stdout
        self.assertIn("started by the system", report)
        self.assertIn("signature: ", report)
        self.assertEqual(self.run_client("stop", binary=binary).stdout, "stopped\n")


if __name__ == "__main__":
    unittest.main()

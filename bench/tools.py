"""One adapter per tool and mode: how an agent would do each layer 1 operation in that tool's most economical form.

An adapter answers six operations: read, change (read again after one change), find, press, type, value.
A method returns a Reply. `aim` runs untimed before press, type and value, for tools whose refs die with the next read.
"""
import base64, json, os, re, socket, subprocess, tempfile, threading, time
from dataclasses import dataclass

limit = 10      # seconds one call may take, set by run.py
BUILD = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), ".build")


class TooSlow(Exception):
    def __init__(self): super().__init__(f"too slow: no answer in {limit} s")


@dataclass
class Reply:
    text: str
    bytes_in: int
    images: int = 0
    cpu_ms: float = 0      # one-shot processes only, daemons are sampled by the runner
    rss_kb: int = 0
    failed: bool = False
    image: bytes = None    # one that came inside the reply
    times: dict = None      # where the engine's time went, quickhand over a kept connection only


def run(argv, env, stdin="", request=None):
    """One process, measured with wait4. Output goes to a file, so a daemon that inherits it cannot block the read."""
    with tempfile.TemporaryFile() as out, tempfile.TemporaryFile() as inp:
        inp.write(stdin.encode())
        inp.seek(0)
        p = subprocess.Popen(argv, stdin=inp, stdout=out, stderr=subprocess.STDOUT, env=env)
        slow = threading.Event()
        timer = threading.Timer(limit, lambda: (slow.set(), p.kill()))
        timer.start()
        _, status, usage = os.wait4(p.pid, 0)
        timer.cancel()
        p.returncode = os.waitstatus_to_exitcode(status)
        if slow.is_set(): raise TooSlow
        out.seek(0)
        text = out.read().decode(errors="replace")
    sent = request if request is not None else " ".join(argv[1:]) + stdin
    return Reply(text, len(sent.encode()), cpu_ms=(usage.ru_utime + usage.ru_stime) * 1000,
                 rss_kb=usage.ru_maxrss // 1024, failed=p.returncode != 0)


class Mcp:
    """A minimal MCP client over stdio."""

    def __init__(self, argv, env):
        self.p = subprocess.Popen(argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, env=env)
        self.n = 0
        self.rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "bench", "version": "0"}})
        self.send({"method": "notifications/initialized"})

    def send(self, message):
        self.p.stdin.write((json.dumps({"jsonrpc": "2.0", **message}) + "\n").encode())
        self.p.stdin.flush()

    def rpc(self, method, params):
        self.n += 1
        slow = threading.Event()
        timer = threading.Timer(limit, lambda: (slow.set(), self.p.kill()))
        timer.start()
        try:
            self.send({"id": self.n, "method": method, "params": params})
            while line := self.p.stdout.readline():
                reply = json.loads(line)
                if reply.get("id") == self.n:
                    return reply
        finally:
            timer.cancel()
        if slow.is_set(): raise TooSlow
        raise RuntimeError("MCP server closed")

    def call(self, tool, **arguments):
        params = {"name": tool, "arguments": arguments}
        reply = self.rpc("tools/call", params)
        result = reply.get("result", {})
        content = result.get("content", [])
        text = "\n".join(c["text"] for c in content if c.get("type") == "text") or json.dumps(reply.get("error", ""))
        images = [c["data"] for c in content if c.get("type") == "image"]
        return Reply(text, len(json.dumps(params, separators=(",", ":"))), images=len(images), image=base64.b64decode(images[0]) if images else None,
                     failed="error" in reply or bool(result.get("isError")))

    def close(self):
        try: self.p.stdin.close()
        except BrokenPipeError: pass
        try:
            self.p.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.p.kill()
            self.p.wait()
        self.p.stdout.close()


class Tool:
    name = mode = binary = ""
    version_args = ["--version"]
    persistent = False      # has a process of its own to restart for the cold runs
    env = {}
    note = None             # what a reader of the results has to know about this run of the tool

    def __init__(self, tools_dir, home):
        self.bin = os.path.join(tools_dir, self.binary)
        os.makedirs(home, exist_ok=True)
        self.home = home
        # An empty home per tool, so no setting, cache or account of the person leaks into a run.
        # Some tools ask the system for the home directory and ignore HOME, so both are set.
        self.environment = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": home, "CFFIXED_USER_HOME": home, "TMPDIR": home + "/", "LANG": "en_US.UTF-8", **self.env}
        self.ref = None

    def cli(self, *args, stdin=""):
        return run([self.bin, *map(str, args)], self.environment, stdin)

    def version(self):
        return self.cli(*self.version_args).text.strip().splitlines()[0]

    def start(self, app, pid):
        self.app, self.pid = app, pid

    def stop(self): pass
    def pids(self): return []
    def aim(self, label): pass
    def change(self): return self.read()


class AgentDesktopCli(Tool):
    name, mode, binary = "agent-desktop", "cli", "agent-desktop/agent-desktop"
    version_args = ["version"]

    def read(self): return self.cli("snapshot", "-i", "--compact", "--app", self.app)
    # -i leaves out static text, and that is what changes here, so this read has to go without it.
    def change(self): return self.cli("snapshot", "--compact", "--app", self.app)
    def find(self, label): return self.cli("find", "--app", self.app, "--name", label, "--first")
    def aim(self, label): self.ref = first(r"@s\w+:e\d+", self.find(label).text)
    def press(self, label): return self.cli("click", self.ref)
    def type(self, label, text): return self.cli("type", self.ref, text)
    def value(self, label): return self.cli("get", self.ref, "--property", "value")


class AgentDesktopMcp(Tool):
    name, mode, binary, persistent = "agent-desktop", "mcp", "agent-desktop/agent-desktop", True
    version_args = ["version"]

    def start(self, app, pid):
        super().start(app, pid)
        self.mcp = Mcp([self.bin, "mcp"], self.environment)

    def stop(self): self.mcp.close()
    def pids(self): return [self.mcp.p.pid]
    def read(self): return self.mcp.call("desktop_snapshot", app=self.app, interactive_only=True, compact=True)
    def change(self): return self.mcp.call("desktop_snapshot", app=self.app, compact=True)
    def find(self, label): return self.mcp.call("desktop_find", app=self.app, name=label, first=True)
    def aim(self, label): self.ref = first(r"@s\w+:e\d+", self.find(label).text)
    def press(self, label): return self.mcp.call("desktop_click", ref_id=self.ref)
    def type(self, label, text): return self.mcp.call("desktop_type", ref_id=self.ref, text=text)
    def value(self, label): return self.mcp.call("desktop_get", ref_id=self.ref, property="value")


class CuaDriver(Tool):
    name, mode, binary, persistent = "cua-driver", "call", "cua-driver/cua-driver", True
    env = {"CUA_TELEMETRY_ENABLED": "false", "CUA_DRIVER_RS_TELEMETRY_ENABLED": "false", "CUA_DRIVER_RS_UPDATE_CHECK": "false",
           "CUA_DRIVER_FAST_PATH": "on"}
    screenshot = False

    def start(self, app, pid):
        super().start(app, pid)
        self.socket = os.path.join(self.home, "cua.sock")
        # Embedded: use the grant of this terminal and never prompt.
        self.daemon = subprocess.Popen([self.bin, "serve", "--embedded", "--no-permissions-gate", "--no-automation-prompts", "--no-overlay",
                                        "--socket", self.socket], env=self.environment, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        until(lambda: os.path.exists(self.socket), "cua-driver socket")
        self.connect()
        self.window = int(first(r'window_id"?\D+(\d+)', self.call("list_windows", pid=pid).text, 1))

    def connect(self): pass

    def stop(self):
        self.daemon.terminate()
        self.daemon.wait()
        if os.path.exists(self.socket): os.unlink(self.socket)

    def pids(self): return [self.daemon.pid]
    def call(self, tool, **arguments):
        return self.cli("call", "--socket", self.socket, tool, json.dumps(arguments, separators=(",", ":")))

    def state(self, **more):
        reply = self.call("get_window_state", pid=self.pid, window_id=self.window, include_screenshot=self.screenshot, **more)
        self.snapshot = first(r"\bs[0-9a-f]{8}\b", reply.text)
        return reply

    def read(self): return self.state()
    def change(self): return self.state(since="latest")
    def find(self, label): return self.state(query=label)
    def aim(self, label):
        row = first(r"\[(\d+)\][^\n]*" + re.escape(label), self.find(label).text, 1)
        self.ref = f"{self.snapshot}:{row}"
    def press(self, label): return self.call("click", element_token=self.ref)
    def type(self, label, text): return self.call("type_text", element_token=self.ref, text=text)
    def value(self, label): return self.find(label)


class CuaDriverMcp(CuaDriver):
    mode = "mcp"

    def connect(self): self.mcp = Mcp([self.bin, "mcp", "--legacy-mcp", "--embedded", "--socket", self.socket], self.environment)
    def stop(self):
        self.mcp.close()
        super().stop()
    def pids(self): return [self.daemon.pid, self.mcp.p.pid]
    def call(self, tool, **arguments): return self.mcp.call(tool, **arguments)


class CuaDriverDefault(CuaDriverMcp):
    mode, screenshot = "mcp, default with screenshot", True
    env = {k: v for k, v in CuaDriver.env.items() if k != "CUA_DRIVER_FAST_PATH"}


class Peekaboo(Tool):
    name, mode, binary, persistent = "peekaboo", "tree only, no --bridge-socket", "peekaboo/peekaboo-macos-arm64/peekaboo", True
    see = ["--tree", "--no-screenshot"]

    def start(self, app, pid):
        super().start(app, pid)
        self.socket = self.environment["PEEKABOO_DAEMON_SOCKET"] = os.path.join(self.home, "pb.sock")
        self.daemon = subprocess.Popen([self.bin, "daemon", "run", "--mode", "manual", "--bridge-socket", self.socket],
                                       env=self.environment, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        until(lambda: os.path.exists(self.socket), "peekaboo socket")
        # A client that finds the daemon wanting reads the tree in its own process instead, and only the log says so.
        # Asked about this process, which has no window, so the answer is quick and no app is read.
        host = first(r"Runtime host: (.*)", self.cli("see", "--tree", "--no-screenshot", "--verbose", "--pid", os.getpid()).text, 1)
        self.note = "answered by " + (host or "an unknown host")

    def stop(self):
        self.daemon.terminate()
        self.daemon.wait()
        # A client that turned this daemon down may have started another one on the same path.
        subprocess.run(["/usr/bin/pkill", "-f", re.escape(self.socket)])

    # shortcut: CPU and memory of a daemon the client started by itself are not counted.
    def pids(self): return [self.daemon.pid]
    # Not --bridge-socket: with it the client refuses outright when the daemon lacks anything it wants.
    def do(self, *args): return self.cli(*args, "--pid", self.pid)
    def read(self): return self.do("see", *self.see)
    # The tree cache lives 1.5 s, so a change needs a fresh read to be seen.
    def change(self): return self.do("see", *self.see, "--fresh")
    def find(self, label): return self.read()       # no search command: an agent reads the tree
    def press(self, label): return self.do("click", label)
    def type(self, label, text): return self.do("set-value", text, "--on", label)
    def value(self, label): return self.change()


class PeekabooDefault(Peekaboo):
    mode, see = "default with screenshot, no --bridge-socket", []


class Axcli(Tool):
    name, mode, binary = "axcli", "cli", "axcli/target/release/axcli"

    def do(self, *args): return self.cli("--pid", self.pid, *args)
    def read(self): return self.do("snapshot", "--simplify")
    def find(self, label): return self.do("snapshot", f'text~="{label}"', "--simplify")
    def press(self, label): return self.do("click", f'AXButton[title="{label}"]', "--strategy", "ax")
    def type(self, label, text): return self.do("input", f'AXTextField[desc="{label}"]', text)
    def value(self, label): return self.do("get", "value", f'AXTextField[desc="{label}"]')


class Axmd(Tool):
    name, mode, binary = "axmd", "cli", "axmd/axmd-v0.1.0-macos-universal/axmd"

    def version(self): return "0.1.0"               # it has no version flag, this is the release tag
    def read(self): return self.cli(self.pid, "--text")
    def change(self): return self.cli(self.pid, "--text", "--diff")
    def find(self, label): return self.cli(self.pid, "--text", "--grep", label)
    def aim(self, label): self.ref = first(r"(?m)^\s*(\d+) .*" + re.escape(label), self.cli(self.pid, "--grep", label).text, 1)
    def press(self, label): return self.cli(self.pid, "--press", self.ref)
    def type(self, label, text): return self.cli(self.pid, "--type", self.ref, text)
    def value(self, label): return self.find(label)


class Agentcursor(Tool):
    name, mode, binary = "agentcursor", "cli", "agentcursor/rust/target/release/agentcursor"
    env = {"AGENTCURSOR_CURSOR": "0"}

    def read(self): return self.cli("read", "--app", self.pid)
    def change(self): return self.cli("read", "--app", self.pid, "--changes")
    def find(self, label): return self.cli("read", "--app", self.pid, "--find", label)
    def press(self, label): return self.cli("click", "--app", self.pid, "--text", label)
    def type(self, label, text): return self.cli("type", "--app", self.pid, "--into", label, "--text", text, "--fast")
    def value(self, label): return self.find(label)


class ComputerHarness(Tool):
    name, mode, binary, persistent = "computer-harness", "daemon, no screenshot", "ch-venv/bin/computer-harness", True
    shot = False

    def __init__(self, tools_dir, home):
        super().__init__(tools_dir, home)
        self.environment.update(CH_RUNTIME_DIR=home, CH_TMP_DIR=home)

    def version(self): return "0.1.0"               # from pyproject.toml, it has no version flag
    def python(self, code): return self.cli(stdin=code)
    def start(self, app, pid):
        super().start(app, pid)
        self.python("1")                            # the first call starts the daemon
    def stop(self): self.cli("--restart")
    def pids(self):
        found = first(r'"pid": (\d+)', self.cli("--status").text, 1)
        return [int(found)] if found else []
    def read(self): return self.python(f'print(get_app_state({self.pid}, screenshot={self.shot})["text"])')
    def find(self, label): return self.read()
    def aim(self, label): self.ref = first(r"\[(\d+)\][^\n]*" + re.escape(label), self.read().text, 1)
    def press(self, label): return self.python(f"click({self.pid}, {self.ref})")
    def type(self, label, text): return self.python(f"set_value({self.pid}, {self.ref}, {text!r})")
    def value(self, label): return self.read()


class ComputerHarnessDefault(ComputerHarness):
    mode, shot = "daemon, default with screenshot", True


class QuickhandReader(Tool):
    name = "quickhand"

    def __init__(self, tools_dir, home):
        super().__init__(tools_dir, home)
        self.bin = os.path.join(BUILD, "Quickhand.app/Contents/MacOS/quickhand")
        self.environment["QUICKHAND_DIR"] = self.directory = os.path.join(home, "qh")

    def ask(self, *args): return self.cli(*args)
    def read(self): return self.ask("see", "--app", self.pid, "--all")
    def change(self): return self.ask("see", "--app", self.pid)
    def find(self, label): return self.ask("find", label, "--app", self.pid)


class Quickhand(QuickhandReader):
    """Our engine, started from this shell so that it uses the same grant as every other tool here."""
    mode, persistent = "cli", True

    def scope(self, bundles):
        """What the person at the Mac would write: the only apps the engine may operate."""
        os.makedirs(self.directory, mode=0o700, exist_ok=True)
        with open(os.path.join(self.directory, "policy.txt"), "w") as f: f.writelines(f"allow {b}\n" for b in bundles)

    def start(self, app, pid):
        super().start(app, pid)
        self.engine = subprocess.Popen([self.bin, "serve"], env=self.environment, stderr=subprocess.DEVNULL)
        until(lambda: self.cli("apps").text.startswith("app "), "quickhand engine")

    def stop(self):
        self.engine.terminate()
        self.engine.wait()

    def pids(self): return [self.engine.pid]
    def aim(self, label): self.ref = first(r"(?m)^(e\d+) (?:field|button) ", self.find(label).text, 1)
    # Unlike the others these wait for the app to come to rest and answer with what changed.
    def press(self, label): return self.ask("act", "press", self.ref)
    def type(self, label, text): return self.ask("act", "type", self.ref, text)
    def value(self, label): return self.ask("see", self.ref)


class QuickhandSocket(Quickhand):
    """One kept connection, which is what an MCP client will have."""
    mode = "kept connection"

    def start(self, app, pid):
        super().start(app, pid)
        self.connection = socket.socket(socket.AF_UNIX)
        self.connection.settimeout(limit)
        self.connection.connect(self.directory + "/engine.sock")
        self.replies = self.connection.makefile()

    def stop(self):
        self.replies.close()
        self.connection.close()
        super().stop()

    def ask(self, *args):
        args = [str(a) for a in args]
        self.connection.sendall(json.dumps({"client": "bench", "args": args, "times": True}).encode() + b"\n")
        try: reply = json.loads(self.replies.readline())
        except TimeoutError: raise TooSlow
        return Reply(reply["text"], len(" ".join(args).encode()), failed=not reply["ok"], times=reply.get("times"))


class QuickhandMcp(Quickhand):
    """What an agent uses: the MCP front, which passes each call on to the engine."""
    mode = "mcp"

    def start(self, app, pid):
        super().start(app, pid)
        self.mcp = Mcp([self.bin, "mcp"], self.environment)

    def stop(self):
        self.mcp.close()
        super().stop()

    def pids(self): return [self.engine.pid, self.mcp.p.pid]
    def read(self): return self.mcp.call("see", app=str(self.pid), all=True)
    def change(self): return self.mcp.call("see", app=str(self.pid))
    def find(self, label): return self.mcp.call("find", text=label, app=str(self.pid))
    def press(self, label): return self.mcp.call("act", steps=[["press", self.ref]])
    def type(self, label, text): return self.mcp.call("act", steps=[["type", self.ref, text]])
    def value(self, label): return self.mcp.call("see", ref=self.ref)


class QuickhandChanged(QuickhandSocket):
    """Asks only for what the app reported as changed. Off in the product until X2 has passed."""
    mode = "kept connection, changed-only, X2"
    env = {"QUICKHAND_CHANGED_ONLY": "1"}


class QuickhandOneshot(QuickhandReader):
    """The same reader in a fresh process per call, for falsifier X1."""
    mode, persistent = "one-shot reader, X1", False

    def __init__(self, tools_dir, home):
        super().__init__(tools_dir, home)
        self.bin = os.path.join(BUILD, "release/oneshot")

    def version(self): return "0.1.0"
    change = QuickhandReader.read


ALL = [Quickhand, QuickhandMcp, QuickhandSocket, QuickhandChanged, QuickhandOneshot, AgentDesktopCli, AgentDesktopMcp, CuaDriver, CuaDriverMcp, CuaDriverDefault, Peekaboo, PeekabooDefault,
       Axcli, Axmd, Agentcursor, ComputerHarness, ComputerHarnessDefault]


def first(pattern, text, group=0):
    found = re.search(pattern, text)
    return found.group(group) if found else None


def until(ready, what, seconds=10):
    end = time.monotonic() + seconds
    while not ready():
        if time.monotonic() > end: raise RuntimeError(f"timeout: {what}")
        time.sleep(0.005)

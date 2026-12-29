#!/usr/bin/env python3
"""The live check of actions, for a person at the Mac with a finger on the sensor.

Usage: hands.py [--parts chat,textedit,display,whatsapp] [--out RESULT.json]
  chat      our own chat window with invented people: text, file, grant, headless. Judged from the window's own log
  textedit  a new document in a temporary folder: type, paste an image, headless
  display   the same reads and a send to our own window with the display on, off, and locked. It switches the display off for a while
  whatsapp  ONLY the chat with yourself, which you open: text, image, headless with a grant. Never another chat

It uses a policy of its own in a temporary folder, so your own settings stay as they are and sending stays off there.
The result holds counts and engine words. Texts, names and whatever stands on the screen are taken out.
"""
import argparse, datetime, json, os, re, shutil, struct, subprocess, sys, tempfile, time, zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import run

ROOT = run.ROOT
APP = os.environ.get("QUICKHAND_APP", os.path.expanduser("~/Applications/Quickhand.app"))
TEXTEDIT, WHATSAPP = "com.apple.TextEdit", "net.whatsapp.WhatsApp"
SELF = "Ada Example (You)"


def bare(text):
    """Without anything between quotes, which is where the engine puts all text of other apps."""
    return re.sub(r'"(\\.|[^"\\])*"', '"..."', text)


def picture(path):
    """A small blue PNG that this script made, so no picture of anybody is needed."""
    def chunk(kind, data): return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    row = b"\0" + b"\x20\x60\xc0" * 160
    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 160, 90, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(row * 90)) + chunk(b"IEND", b""))
    return path


class Stop(Exception): pass


class Quickhand:
    def __init__(self, directory, scope):
        self.binary = APP + "/Contents/MacOS/quickhand"
        self.env = {**os.environ, "QUICKHAND_DIR": directory, "QUICKHAND_CLIENT": "hands"}
        with open(directory + "/policy.txt", "w") as f: f.write("".join(f"allow {b}\n" for b in scope) + "sensitive touchid\n")

    def person(self, *words):
        r = subprocess.run([self.binary, *words], env=self.env, capture_output=True, text=True, timeout=90)
        return r.returncode, (r.stdout + r.stderr).strip()

    def script(self, *words):
        r = subprocess.run([self.binary, "--headless", *words], env=self.env, capture_output=True, text=True, timeout=90)
        said = json.loads(r.stdout)
        if r.stderr or said["exit"] != r.returncode: raise Stop("a headless call wrote to stderr or gave another exit code than it said")
        return r.returncode, said["text"]


class Front:
    """bench/front: what a person would notice between two looks."""
    def __init__(self): self.p = subprocess.Popen([ROOT + "/.build/debug/front"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    def round(self):
        self.p.stdin.write("\n")
        self.p.stdin.flush()
        return json.loads(self.p.stdout.readline())
    def close(self):
        self.p.stdin.close()
        self.p.wait(5)


class Check:
    def __init__(self, q, front, ask=input): self.q, self.front, self.ask, self.rows, self.part = q, front, ask, [], ""

    def yes(self, question): return self.ask(question + " (y/n) ").strip().lower() == "y"

    def note(self, step, code, text, good, noticed=None, **more):
        noticed = noticed or self.front.round()
        row = {"part": self.part, "step": step, "good": bool(good), "exit": code, "said": bare(text).split("\n")[0][:200], **noticed, **more}
        self.rows.append(row)
        print(f"  {'ok  ' if good else 'BAD '} {step}: {row['said']}\n       front changes {row['front_changes']}, pointer moved {row['pointer_moved']}, clipboard the same {row['clipboard_same']}")
        return good

    def finger(self, *words):
        """Asks, lets the person approve, does it once. What the sheet itself does to the front is not counted."""
        code, text = self.q.person(*words)
        waits = re.search(r"needs_permission id=(\w+)", text)
        if not waits: return code, text, self.front.round()
        print("  >> Touch ID: read the sheet, then put your finger on the sensor.")
        code, text = self.q.person("approve", waits[1])
        time.sleep(1)
        self.front.round()
        if code: return code, text, self.front.round()
        code, text = self.q.person(*words)
        return code, text, self.front.round()

    def grant(self, *words):
        print("  >> Touch ID: read the sheet, then put your finger on the sensor.")
        code, text = self.q.person("grant", *words)
        time.sleep(1)
        self.front.round()
        if code: raise Stop("no grant: " + bare(text))

    # The parts

    def chat(self, fixture, tmp):
        sent = lambda: [(e["to"], e["text"], e["file"]) for e in fixture.events() if e["event"] == "sent"]
        app, image = str(fixture.pid), picture(tmp + "/blue.png")
        send = lambda text, *more: ["send", "--app", app, text, "to", SELF, *more]
        fixture.events()
        code, text, seen = self.finger(*send("first"))
        self.note("text with a finger", code, text, code == 0 and sent() == [(SELF, "first", "")], seen)
        code, text = self.q.person(*send("first again"))
        self.note("the next one waits for a finger again", code, text, code and "needs_permission" in text and not sent())
        code, text, seen = self.finger(*send("second", "--file", image))
        self.note("image with a finger", code, text, code == 0 and sent() == [(SELF, "second", "blue.png")], seen)
        code, text = self.q.script(*send("third"))
        self.note("headless without a grant", code, text, code == 4 and not sent())
        self.grant("to", SELF, "--app", app, "--minutes", "10", "--count", "2")
        code, text = self.q.script(*send("fourth"))
        self.note("headless with a grant", code, text, code == 0 and sent() == [(SELF, "fourth", "")])
        code, text = self.q.script(*send("fifth", "--file", image))
        self.note("a file does not fit this grant", code, text, code == 4 and not sent())
        # Another conversation is open now, so the grant fits nothing here.
        _, rows = self.q.person("find", "Ben Example", "--app", app, "--role", "row")
        self.q.person("act", "select", rows.split(" ")[0])
        code, text = self.q.script("send", "--app", app, "sixth", "to", "Ben Example")
        self.note("another recipient does not fit this grant", code, text, code == 4 and not sent())
        code, text = self.q.script(*send("seventh"))
        self.note("a closed conversation is not sent to", code, text, code == 1 and not sent())
        code, text = self.q.person("revoke")
        self.note("revoke", code, text, code == 0)

    def textedit(self, tmp):
        path = tmp + "/quickhand-test.rtf"
        with open(path, "w") as f: f.write(r"{\rtf1\ansi Quickhand test. Close this window without saving.}")
        subprocess.run(["open", "-g", "-a", "TextEdit", path], check=True)
        time.sleep(3)
        self.front.round()
        code, text = self.q.person("see", "--app", TEXTEDIT, "--window", "quickhand-test")
        field = re.search(r"(?m)^\s*(e\d+) field ", text)
        if not self.note("read", code, text, field): return
        ref = field[1]
        def holds(words): return words in self.q.person("see", ref, "--full")[1]
        code, text = self.q.person("act", "type", ref, " One line in the background.")
        self.note("type in the background", code, text, code == 0 and holds("One line in the background."))
        code, text = self.q.person("act", "type", ref, " With keys.", "--via", "event")
        self.note("type with key events in the background", code, text, code == 0 and holds("With keys."))
        code, text = self.q.script("act", "type", ref, " From a script.")
        self.note("headless", code, text, code == 0 and holds("From a script."))
        self.paste("image in the background", ["act", "attach", ref, picture(tmp + "/blue.png")])
        self.note("a person looked", 0, "", self.yes("Does the TextEdit window show a blue picture, once?"))
        print("  Close the TextEdit window without saving.")

    def paste(self, step, words):
        """In the background first. In front only when the person agrees, because they will see it."""
        code, text, seen = self.finger(*words)
        self.note(step, code, text, code == 0, seen)
        if code and "--foreground" in text and "unknown" not in text and self.yes("It did not take the image in the background. Try once more with the app in front?"):
            code, text, seen = self.finger(*words, "--foreground")
            self.note(step + ", in front", code, text, code == 0, seen)
        return code, text

    def display(self, fixture):
        app = str(fixture.pid)
        _, text = self.q.person("find", "Message", "--app", app, "--role", "field")
        ref = text.split(" ")[0]
        self.grant("to", SELF, "--app", app, "--minutes", "10", "--count", "3")
        def state():
            screen = re.search(r"(?m)^screen: (.*)$", self.q.person("doctor")[1])[1]
            return {"locked": screen.startswith("locked"), "display_off": screen.endswith("the display is off")}
        def measure(name):
            before, fixture_sent = state(), len([e for e in fixture.events() if e["event"] == "sent"])
            for step, words in [("read", ["see", "--app", app, "--all"]), ("write", ["act", "set", ref, name, "then", "set", ref, ""]), ("send", ["send", "--app", app, name, "to", SELF])]:
                code, text = self.q.script(*words)
                arrived = [e for e in fixture.events() if e["event"] == "sent"]
                # A measurement: it is good when the answer and the window's own log agree, whatever the answer is.
                self.note(f"{name}: {step}", code, text, step != "send" or bool(arrived) == (code == 0), **before, after=state())
        measure("display on")
        print("  The display goes off for up to a minute. Do not touch anything.")
        try:
            subprocess.run(["pmset", "displaysleepnow"], check=True)
            time.sleep(4)
            if state()["locked"]: self.note("display off without a lock", 0, "not measured: this Mac locks at once when the display goes off", True)
            else: measure("display off")
            for _ in range(20):
                if state()["locked"]: break
                time.sleep(1)
            if state()["locked"]: measure("locked")
            else: self.note("locked", 0, "not measured: this Mac did not lock within 20 seconds", True)
        finally: subprocess.run(["caffeinate", "-u", "-t", "2"])
        input("  Unlock the Mac if it is locked, then press Return. ")
        self.q.person("revoke")

    def whatsapp(self, tmp):
        print("  Open WhatsApp yourself, open the chat WITH YOURSELF (\"Message yourself\"), and leave its field empty.\n  Then come back to this terminal.")
        name = self.ask("  The name above that chat, exactly as written: ").strip()
        if self.ask("  This sends 3 messages to that chat. Type SELF if it is the chat with yourself: ").strip() != "SELF" or not name: raise Stop("not the chat with yourself, nothing was sent")
        code, text = self.q.person("see", "--app", WHATSAPP)
        # Marks for the writing direction, which the engine spells out and nobody can type.
        text = re.sub(r"\\u\{20[026][0-9a-f]\}", "", text)
        kinds = {}
        for kind in (k or "text or row" for k in re.findall(r"(?m)^\s*e\d+(?: (\w+))?", bare(text))): kinds[kind] = kinds.get(kind, 0) + 1
        if not self.note("read", code, "kinds of elements, no text", code == 0 and f'"{name}"' in text, kinds=kinds, name_shown=text.count(f'"{name}"')):
            raise Stop("that name is not shown in the window, so nothing was sent")
        stamp = datetime.datetime.now().strftime("%H%M%S")
        send = lambda text, *more: ["send", "--app", WHATSAPP, f"quickhand {text} {stamp}", "to", name, *more]
        def once(what): return self.note(f"{what}: a person looked", 0, "", self.yes(f"Does the chat with yourself show \"quickhand {what} {stamp}\" exactly once?"))
        def go(what, code, text, seen=None):
            self.note(what, code, text, code == 0, seen)
            # Never a second try of what may have been sent.
            if text.startswith("unknown"): once(what); raise Stop("an unknown send ends the check")
            return code == 0
        code, text, seen = self.finger(*send("text"))
        if not go("text", code, text, seen):
            if "called Send" not in text or not self.yes("Nothing was sent: no Send button came up. Try once more with real key events?"): raise Stop("the text was not sent")
            code, text, seen = self.finger(*send("text", "--via", "event"))
            if not go("text", code, text, seen): raise Stop("the text was not sent")
        once("text")
        code, text = self.paste("image", send("image", "--file", picture(tmp + "/blue.png")))
        if text.startswith("unknown"): once("image"); raise Stop("an unknown send ends the check")
        if code == 0: once("image")
        elif not self.yes("The image was not sent. Is the field empty and without an attachment now? Clear it if not, then answer y"): raise Stop("something is still attached")
        self.grant("to", name, "--app", WHATSAPP, "--minutes", "10", "--count", "1")
        code, text = self.q.script(*send("headless"))
        if go("headless", code, text): once("headless")
        code, text = self.q.script(*send("too many"))
        self.note("headless after the grant is used up", code, text, code == 4 if self.rows[-1]["good"] else code != 0)
        self.q.person("revoke")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--parts", default="chat,textedit")
    parser.add_argument("--out", default="hands.json")
    args = parser.parse_args()
    parts = args.parts.split(",")
    if odd := set(parts) - {"chat", "textedit", "display", "whatsapp"}: sys.exit(f"no such part: {', '.join(sorted(odd))}")
    if run.locked(): sys.exit("the screen is locked")
    if not os.path.exists(APP): sys.exit(f"{APP} is not there, run ./install.sh first")
    subprocess.run([ROOT + "/bench/fixtures/build.sh"], check=True, stdout=subprocess.DEVNULL)
    subprocess.run(["swift", "build", "--package-path", ROOT, "--product", "front"], check=True, stdout=subprocess.DEVNULL)
    tmp = tempfile.mkdtemp(prefix="qh", dir="/tmp")
    q = Quickhand(tmp, [run.BUNDLES["chat"], TEXTEDIT] + ([WHATSAPP] if "whatsapp" in parts else []))
    front, ended = Front(), None
    check = Check(q, front)
    try:
        code, text = q.person("doctor")
        if code or "NOT granted, needed for everything" in text: sys.exit(text)
        if "each one asks for a finger" not in text: sys.exit(text + "\nno finger can be asked for on this Mac")
        for part in parts:
            print(part)
            check.part = part
            fixture = run.open_fixture("chat", tmp) if part in ("chat", "display") else None
            try:
                front.round()
                getattr(check, part)(*([fixture] if fixture else []), *([] if part == "display" else [tmp]))
            finally:
                if fixture: fixture.close()
    except Stop as stop:
        ended = bare(str(stop))
        print("stopped: " + ended)
    finally:
        q.person("stop")
        front.close()
        quiet = [r for r in check.rows if "in front" not in r["step"] and "looked" not in r["step"]]
        result = {"macos": subprocess.run(["sw_vers", "-productVersion"], capture_output=True, text=True).stdout.strip(), "stopped": ended, "good": sum(r["good"] for r in check.rows), "steps": len(check.rows),
                  "front_changes": sum(r["front_changes"] for r in quiet), "pointer_moves": sum(r["pointer_moved"] for r in quiet), "rows": check.rows}
        with open(args.out, "w") as f: json.dump(result, f, indent=1)
        shutil.rmtree(tmp, ignore_errors=True)
        print(f"\n{result['good']} of {result['steps']} good, front changes {result['front_changes']}, pointer moves {result['pointer_moves']} (yours count too). Written: {args.out}")
    sys.exit(0 if not ended and result["good"] == result["steps"] else 1)


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Tokens of a window in our lines, in TOON and in compact JSON, with the same facts in each. Then the tokens of the tool list.

Usage: tokens.py [NAME=APP ...]        reads a window of a running app: a name, a bundle id or a pid
       tokens.py [NAME=@FILE ...]      a saved reply of `quickhand see --all`
       tokens.py --fixtures [...]      also our own form, list and web page, which it opens behind the window in use and closes
It only reads, and it prints numbers and no text of any window.
Tokens need tiktoken, which this repository does not depend on: uv run --with tiktoken bench/tokens.py
Without it the numbers are bytes.
The last line of a reply, with the counts and the time, is left out, because it would be the same in every format.
"""
import itertools, json, os, re, subprocess, sys, tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import run, tools

QUOTED = r'"(?:[^"\\]|\\.)*"(?:\.\.\.\(\d+ characters\))?'
LINE = re.compile(rf'( *)(e\d+)( \w+)?((?: {QUOTED})+)(?: =({QUOTED}|\S+))?(?:(?: (\d+) of)? (\d+) rows)?((?: [a-z]+)*)')


def unquote(text):
    """The text that was on the screen, and its whole length when it was cut."""
    body, cut = re.fullmatch(r'"(.*)"(?:\.\.\.\((\d+) characters\))?', text).groups()
    plain = re.sub(r'\\(u\{([0-9a-f]+)\}|.)', lambda m: chr(int(m[2], 16)) if m[2] else {"n": "\n", "r": "\r", "t": "\t"}.get(m[1], m[1]), body)
    return plain + (f"...({cut} characters)" if cut else "")


def parse(text):
    """The facts of each line. A line that is not understood ends the run, because the comparison would leave it out."""
    found = []
    for line in text.split("\n"):
        match = LINE.fullmatch(line)
        if not match: raise ValueError(f"line {len(found) + 1} is not understood")
        depth, ref, role, labels, value, shown, total, flags = match.groups()
        value = None if value is None else unquote(value) if value.startswith('"') else {"on": True, "off": False}.get(value) if value in ("on", "off") else value
        # What is directly inside the window of the first line has no space, and a line without a role is a row under its list, or a text.
        depth = len(depth) + bool(found)
        around = next((e for e in reversed(found) if e["depth"] < depth), None)
        role = role.strip() if role else "row" if around and around["role"] == "list" else "text"
        found.append({"depth": depth, "ref": ref, "role": role, "label": [unquote(t) for t in re.findall(QUOTED, labels)],
                      "value": value, "shown": total and int(shown or total), "total": total and int(total), "flags": flags.split()})
    return found


def as_json(elements):
    """Each element inside the one that holds it, and nothing that is empty."""
    top = []
    inside = [top]
    for e in elements:
        out = {"ref": e["ref"], "role": e["role"], "label": e["label"] if len(e["label"]) > 1 else e["label"][0]}
        if e["value"] is not None: out["value"] = e["value"]
        if e["total"] is not None: out |= {"shown": e["shown"], "total": e["total"]}
        out |= {flag: True for flag in e["flags"]}
        out["children"] = []
        del inside[e["depth"] + 1:]
        inside[-1].append(out)
        inside.append(out["children"])
    def tidy(items):
        for item in items:
            tidy(item["children"])
            if not item["children"]: del item["children"]
    tidy(top)
    return json.dumps(top, separators=(",", ":"), ensure_ascii=False)


def as_toon(elements, always):
    """One table of elements, and for rows with nothing but cells a table under the ref that holds them, which is where TOON is at its best.
    `always` puts quotes around every text of the screen (R12). TOON itself does that only where a text would be read as something else."""
    def cell(value, screen=True):
        if value is None: return ""
        if not isinstance(value, str): return json.dumps(value)
        plain = value and value == value.strip() and not re.search(r'[,:"\\\[\]{}\x00-\x1f]|^-|^(true|false|null|\d+(\.\d+)?)$', value)
        return value if plain and not (always and screen) else json.dumps(value, ensure_ascii=False)
    rows, rest, above = {}, [], []
    for i, e in enumerate(elements):
        del above[e["depth"]:]
        above.append(e["ref"])
        alone = i + 1 == len(elements) or elements[i + 1]["depth"] <= e["depth"]
        if e["role"] == "row" and alone and not e["flags"] and e["depth"]: rows.setdefault((above[-2], len(e["label"])), []).append(e)
        else: rest.append(e)
    # Columns that no element fills are left out.
    columns = {"ref": lambda e: cell(e["ref"], False), "depth": lambda e: str(e["depth"]), "role": lambda e: e["role"], "label": lambda e: cell(e["label"][0] if len(e["label"]) == 1 else " | ".join(e["label"])),
               "value": lambda e: cell(e["value"]), "rows": lambda e: "" if e["total"] is None else f"{e['shown']} of {e['total']}", "state": lambda e: " ".join(e["flags"])}
    used = {name: get for name, get in columns.items() if any(get(e) for e in rest)}
    out = [f"elements[{len(rest)}]{{{','.join(used)}}}:"] + ["  " + ",".join(get(e) for get in used.values()) for e in rest]
    for (parent, cells), some in rows.items():
        out.append(f"{parent}[{len(some)}]{{{','.join(['ref'] + [f'c{n + 1}' for n in range(cells)])}}}:")
        out += ["  " + ",".join([e["ref"]] + [cell(t) for t in e["label"]]) for e in some]
    return "\n".join(out)


def elements_of(reply):
    """The element lines alone: a reply may start with a note about other windows, and ends with the counts."""
    lines = reply.splitlines()
    return "\n".join(itertools.takewhile(lambda line: not line.startswith("("), itertools.dropwhile(lambda line: not LINE.fullmatch(line), lines)))


def formats(reply):
    lines = elements_of(reply)
    elements = parse(lines)
    return len(elements), {"our lines": lines, "TOON": as_toon(elements, False), "TOON, screen text quoted": as_toon(elements, True), "compact JSON": as_json(elements)}


def counter():
    try: import tiktoken
    except ImportError: return "bytes", lambda text: len(text.encode())
    return "tokens, tiktoken o200k_base", lambda text, encode=tiktoken.get_encoding("o200k_base").encode: len(encode(text, disallowed_special=()))


def tool_list(binary):
    ask = "".join(json.dumps({"jsonrpc": "2.0", "id": i, "method": m, "params": {}}) + "\n" for i, m in enumerate(["initialize", "tools/list"]))
    first, second = subprocess.run([binary, "mcp"], input=ask, capture_output=True, text=True, check=True).stdout.splitlines()
    return json.loads(first)["result"]["instructions"], json.loads(second)["result"]["tools"]


def main():
    words = sys.argv[1:]
    if any(w in ("-h", "--help") or "=" not in w and w != "--fixtures" for w in words): sys.exit(__doc__)
    subprocess.run([os.path.join(run.ROOT, "build.sh")], check=True, stdout=subprocess.DEVNULL)
    binary = os.path.join(tools.BUILD, "Quickhand.app/Contents/MacOS/quickhand")
    unit, count = counter()
    wanted = [w.split("=", 1) for w in words if w != "--fixtures"]
    replies = {}
    for name, what in wanted:
        if what.startswith("@"):
            with open(what[1:]) as f: replies[name] = f.read()
    live = [(name, what) for name, what in wanted if not what.startswith("@")]
    if live or "--fixtures" in words:
        for script in ["build.sh"] + ["browser.sh"] * ("--fixtures" in words): subprocess.run([os.path.join(run.ROOT, "bench/fixtures", script)], check=True, stdout=subprocess.DEVNULL)
        state = run.preflight()
        if not state["accessibility"]: sys.exit("not measured: no Accessibility grant for this terminal")
        if state["screen_locked"]: sys.exit("not measured: the screen is locked")
        with tempfile.TemporaryDirectory(prefix="qh") as tmp:
            opened, tool = [], tools.Quickhand("", tmp + "/home")
            try:
                if "--fixtures" in words:
                    for kind in ["form", "list", "browser"]: opened.append(run.open_fixture(kind, tmp))
                tool.start("", 0)
                for name, app in [(f.app, str(f.pid)) for f in opened] + live:
                    reply = tool.ask("see", "--app", app, "--all")
                    if reply.failed: sys.exit(f"{name}: no reading, the engine said {reply.text.split()[0]}")
                    replies[name] = reply.text
            finally:
                if hasattr(tool, "engine"): tool.stop()
                for fixture in opened: fixture.close()
    if replies:
        print(f"| Window, {unit} | Elements | Our lines | TOON | TOON, screen text quoted | Compact JSON |\n|---|---|---|---|---|---|---|")
        for name, reply in replies.items():
            n, texts = formats(reply)
            print(f"| {name} | {n} | " + " | ".join(str(count(t)) for t in texts.values()) + " |")
        print()
    said, listed = tool_list(binary)
    compact = lambda value: json.dumps(value, separators=(",", ":"), ensure_ascii=False)
    print(f"| Every session, {unit} | |\n|---|---|\n| instructions | {count(said)} |")
    for tool in listed: print(f"| {tool['name']} | {count(compact(tool))} |")
    print(f"| the tool list together | {count(compact(listed))} |")


if __name__ == "__main__":
    main()

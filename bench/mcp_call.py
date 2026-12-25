#!/usr/bin/env python3
"""Round-trip time of one MCP tool call that reads no UI, over stdio.

Usage: mcp_call.py OUT.json TOOL_NAME ARGS_JSON -- SERVER CMD...
Also prints the size of the tools/list reply, which an agent pays for in context.
"""
import json, os, subprocess, sys, time

def pct(xs, p):
    xs = sorted(xs)
    return xs[min(len(xs) - 1, int(round(p / 100 * (len(xs) - 1))))]

out, tool, args = sys.argv[1], sys.argv[2], json.loads(sys.argv[3])
cmd = sys.argv[sys.argv.index("--") + 1:]
p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
n = 0
def rpc(method, params=None, notify=False):
    global n
    msg = {"jsonrpc": "2.0", "method": method}
    if params is not None: msg["params"] = params
    if not notify:
        n += 1; msg["id"] = n
    p.stdin.write((json.dumps(msg) + "\n").encode()); p.stdin.flush()
    if notify: return None
    while True:
        line = p.stdout.readline()
        if not line: raise SystemExit("server closed")
        r = json.loads(line)
        if r.get("id") == n: return r
t = time.perf_counter_ns()
init = rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "bench", "version": "0"}})
init_ms = (time.perf_counter_ns() - t) / 1e6
rpc("notifications/initialized", {}, notify=True)
tools = rpc("tools/list", {})
tools_bytes = len(json.dumps(tools.get("result", {}), separators=(",", ":")))
names = [x["name"] for x in tools.get("result", {}).get("tools", [])]
ms, last = [], None
rounds = int(os.environ.get("ROUNDS", "40"))
for i in range(rounds + 3):
    t = time.perf_counter_ns()
    last = rpc("tools/call", {"name": tool, "arguments": args})
    if i >= 3: ms.append(round((time.perf_counter_ns() - t) / 1e6, 2))
p.stdin.close(); p.wait(timeout=10)
res = {"server": [os.path.basename(cmd[0])] + cmd[1:], "tool": tool, "initialize_ms": round(init_ms, 2), "tools_count": len(names),
       "tools_list_bytes": tools_bytes, "call_ms": ms, "p50_ms": pct(ms, 50), "p95_ms": pct(ms, 95),
       "last_reply_bytes": len(json.dumps(last, separators=(",", ":"))), "is_error": last.get("result", {}).get("isError")}
json.dump(res, open(out, "w"), indent=1)
print({k: v for k, v in res.items() if k != "call_ms"})
print("tools:", ", ".join(names)[:1500])

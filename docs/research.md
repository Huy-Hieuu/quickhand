# Research: macOS computer-use engines for agents

Date: 2026-12-25.
Machine for every number measured here: Apple M1 Pro, 16 GB, macOS 26.4.1.

## How to read this note

Every claim about a project comes from its source at the commit listed below, or from a run on this machine.
Nothing is taken from a README unless the line says so.
Speed and token claims made by the projects themselves are not repeated here, because none of them was verified.

Three kinds of evidence appear, and each line says which one it is.

- **Code**: read in the source, with the file named.
- **Measured**: run on this machine, with the command and the raw file.
- **Hint**: an earlier trial on another Mac, few runs, not reproduced here.

### What was not measured, and why

Reading another app's accessibility tree needs the Accessibility permission.
On this machine the permission was not granted to the terminal host when this note was written.
So no tree read, no action and no screenshot of any tool was timed here.
The comparison of tree reads in this note rests on code reading plus the earlier hints.
The benchmark in `spec.md` is the place where those numbers get produced properly.

What could be measured without the permission was measured: the cost of starting each tool, and the cost of one agent-desktop MCP call that reads no UI.

### Commits read

| Project | Commit | Commit date | License |
|---|---|---|---|
| lahfir/agent-desktop | 433a9ca362 | 2026-12-20 | Apache-2.0 |
| trycua/cua (`libs/cua-driver`) | e3120f6f1c | 2026-12-25 | MIT |
| openclaw/Peekaboo | 72063d3baf | 2026-12-24 | MIT |
| andelf/axcli | ce6ef8e65d | 2026-04-25 | MIT OR Apache-2.0 (`Cargo.toml`, no license file in the tree) |
| kumard3/agentcursor | 78998fea24 | 2026-11-09 | MIT |
| elix1er/axmd | dbb49cf058 | 2026-11-05 | MIT |
| huytieu/computer-harness | cea3a9459d | 2026-07-23 | MIT |
| lifan-builds/faster-mac-use | 2429267973 | 2026-12-25 | AGPL-3.0 |
| Orellius/axle | 79796d7295 | 2026-12-17 | AGPL-3.0-only |

The two AGPL projects were read for ideas only.
No code, text or structure of theirs is copied into this repository.

## Measured: the cost of starting a tool

A one-shot CLI pays a process start on every call.
The cheapest call of each tool (a version or help call that reads no UI) was timed, 40 rounds after 3 warm-up rounds, tools alternating inside each round.

Command: `python3 bench/startup.py out.json NAME=CMD ...`.
Raw file: `bench/results/2026-12-25-start-cost/startup.json`.

| Call | p50 ms | p95 ms |
|---|---|---|
| `/usr/bin/true` (floor of the harness) | 2.8 | 3.1 |
| `axmd --help` | 5.9 | 6.4 |
| `agentcursor --help` | 6.1 | 6.9 |
| `axcli --version` | 6.9 | 7.6 |
| `cua-driver --version` | 8.7 | 9.1 |
| `agent-desktop version` | 11.8 | 13.0 |
| `peekaboo --version` | 13.5 | 14.2 |
| 20 line Swift program that imports Cocoa and asks `AXIsProcessTrusted` | 27.6 | 43.3 |

What this shows.

- Starting a native binary costs 6 to 14 ms here.
  That is small next to the 420 to 620 ms the earlier hint saw for one agent-desktop snapshot.
  So process start alone does not explain slow one-shot reads.
- Loading AppKit and asking the permission service costs more than the process start itself (27.6 ms against about 6 ms).
  A process that stays alive pays this once.
- The assumption "a persistent process is faster because spawning is slow" is therefore mostly wrong on this machine.
  If a persistent process wins, it must win through kept element handles, a warm connection to the target app, and observers.
  That is a hypothesis the benchmark has to confirm (`spec.md`, falsifier X1).

## Measured: agent-desktop MCP mode

Command: `python3 bench/mcp_call.py out.json desktop_version '{}' -- agent-desktop mcp`.
Raw file: `bench/results/2026-12-25-start-cost/mcp_agent-desktop.json`.

| Quantity | Value |
|---|---|
| Tools in `tools/list` | 75 |
| Size of the `tools/list` reply | 43,979 bytes |
| `initialize` | 11.3 ms |
| One `tools/call` of `desktop_version`, p50 | 10.5 ms |
| Same, p95 | 11.3 ms |

The per-call time equals the process start time of the CLI.
The source explains it: `src/mcp/mod.rs` opens with "every call runs that command through the CLI", and `src/mcp/call.rs` builds a child `Command` from `current_exe()` for each call.
So the MCP mode of agent-desktop 1.4.1 is a wrapper that starts a new CLI process per tool call.
It keeps no element handles and no tree between calls.

The tool list is the second finding.
An agent that connects this server carries about 44 KB of tool definitions in its context before the first action.
The repository head adds a `--compact` flag that serves three grouped tools, but the released 1.4.1 binary rejects that flag, so it was not measured.

## Hints from the earlier trial

These come from a few read-only runs on another Mac, comparing a one-shot CLI with a warm process.
They are hints, not a benchmark.

| Case | Reader | Time | Output |
|---|---|---|---|
| Chat app window, 76 elements | agent-desktop 1.4.1 CLI, `snapshot -i --compact` | 420 to 620 ms | 13,441 bytes |
| Same window | Swift trial, warm process | 61 ms | 2,829 bytes |
| Same window | Swift trial, first run in a fresh process | 282 ms | same |
| One kept element, re-read | Swift trial | 0.3 to 1.1 ms | |
| Find one element from the root, one attribute per call | Swift trial | 234 to 242 ms, first time 4.6 s | |
| File manager window with long lists, 4,254 elements, full walk | Swift trial | 10.3 s | |
| Browser window, 126 elements seen | Swift trial | 39 ms | |
| Same browser window | agent-desktop CLI | 2.4 s | |

The browser pair is not a fair comparison: the trial probably did not see the web content tree that agent-desktop switched on.
agent-desktop also answered `AMBIGUOUS_TARGET` for apps with several windows.

The trial reader is in `bench/trial/read_window.swift`.
It does one `AXUIElementCopyMultipleAttributeValues` call per element.

Two traps were met while sending one message in a chat app.

1. Writing `AXValue` into the text field did not enable the Send button.
   The app only reacted to a real key event delivered to its process.
2. Writing `AXFocused` brought the app to the front, which is the interruption the engine must avoid.

Both become benchmark tasks in `spec.md`.

## Per project

### agent-desktop

Rust, Apache-2.0, version 1.4.1.
About 200,000 lines of Rust in the workspace, tests included, with a 400 line cap per file.
The macOS crate is about 48,000 lines.

**Architecture.**
A core crate holds the commands, the ref store, locators, waits and traces.
A platform crate per OS implements an adapter.
Three front ends share them: the CLI, the MCP server and a C library (`crates/ffi`, header `agent_desktop.h`, handle from `ad_adapter_create`).

**How it reads the tree.**
`crates/macos/src/tree/query/traversal.rs` walks with a deadline and a node budget.
Attributes of a node come from one batched call (`tree/properties/node_attribute_fetch.rs` calling `copy_multiple_attribute_values`), with single reads as a fallback for some values.
Children are read separately in `tree/query/child_read.rs`: a count, a paged read of a prefix, then a second count to confirm the first.
Each accessibility call is preceded by `AXUIElementSetMessagingTimeout` with a slice of at most 250 ms (`tree/properties/ax_ipc.rs`).
So one node costs one batched attribute call plus two to three child calls, where the trial reader spends one call in total.

**How it acts.**
An action goes through a chain of strategies in `crates/macos/src/actions/` (accessibility action, value write, menu paths, physical click, window click).
Background typing (`actions/background_keyboard.rs`) posts key events to the target process and checks before every chunk that the target element still holds the app's keyboard focus.
It verifies effects with "effect witness" and post state modules.

**What it keeps.**
Nothing in memory between calls, in CLI and MCP mode alike.
Each snapshot writes a ref map file to disk under a lock (`crates/core/src/refs/refs_store.rs`), up to 128 snapshots.
A ref such as `@s8f3k2p9:e8` holds a serialized element token (`axtok2:<pid>:<instance>:<hex>` in `tree/resolve/retained_token.rs`) plus identity evidence, and the next process decodes it.
Refs are documented as stale after the next UI change.
No `AXObserver` is used anywhere in the source.
Waiting for changes is done by taking a baseline and polling.

**Where the time goes.**
Not measured here for tree reads (permission).
From code: a new process per call, a fresh connection to the target app per call, three to four calls per node, a disk write per snapshot, and JSON with long field names.
The earlier hint of 420 to 620 ms for 76 elements fits that picture, since process start explains only about 12 ms of it.

**Best mode for the benchmark.**
CLI with `-i --compact` and `--since` for diffs, the `desktop_batch` tool for several steps in one call, and a small C program against the C library that keeps one adapter alive, which is the only mode that stays in one process.

**Ideas worth reusing.**
A deadline carried through every call, with a short slice per read so one slow app cannot eat the whole budget.
A longer slice for writes, because cutting a write short does not undo it.
Checking that the element still holds keyboard focus before each chunk of background typing.
The `disposition.retry` field that tells the agent whether repeating an action is safe.

### cua-driver (trycua/cua)

Rust, MIT, version 0.86.0.
The macOS platform crate is about 94,000 lines, and the driver workspace is several times that across platforms.

**Architecture.**
One binary is CLI, MCP server and daemon (`cua-driver serve`, `call`, `mcp`).
The daemon keeps state between calls.
It ships as an app bundle with its own identity (`com.trycua.driver`), and `crates/cua-driver/src/responsibility.rs` checks whether macOS treats the process as its own responsible process or attributes it to the shell that started it.
It also carries an update channel, telemetry, a policy engine, session recording, a cursor overlay, virtual displays and an optional visual perception extension.

**How it reads the tree.**
`platform-macos/src/ax/tree.rs` walks with one batched call per node (`ax/batch.rs`, whose header says a per-attribute walk "costs a dozen round trips per node").
Defaults: depth 25, 2,000 elements, a time budget.
It collapses layout containers and keeps only rows that carry content or actions.
For Chromium and Electron it writes `AXManualAccessibility`, falling back to `AXEnhancedUserInterface`, and waits for the web tree to appear (`ax/enablement.rs`).
The decision is cached per process lifetime (pid plus start time), because pids are reused.
A comment there records that Chrome reports the request as refused yet turns the tree on after two seconds without a further request.

**How it acts.**
Clicks and keys go to the target process through the private SkyLight call `SLEventPostToPid`, with the public `CGEventPostToPid` as fallback (`input/skylight.rs`).
The header explains why: the public call skips a system activity tickle, so Chromium and Catalyst targets do not accept those events as live input.
Text goes in through a write to `AXSelectedText`, one call that inserts at the cursor, with per-key events as the fallback for Chromium and terminals (`tools/type_text.rs`).
`key_focus_guard.rs` handles a subtle case: when a background app opens a menu, the system takes key focus away from the user's front window even though nothing was activated, and the guard gives it back through further private calls.

**What it keeps.**
Element indices belong to one snapshot: an action must name `element_token: "<snapshot_id>:N"` from the latest read of that window.
`events.rs` creates an `AXObserver` per app, but only for window lifecycle (created, destroyed, moved, resized, focus, menus).
It does not use notifications to update a kept tree.

**Where the time goes.**
Not measured here.
From code: `get_window_state` captures a screenshot alongside the tree by default and returns it as image content.
An optional fast path can skip the screenshot on re-reads, and it is off by default.
A screenshot per read is the largest token cost of the default mode, and it needs the Screen Recording permission.
`cua-driver list-tools` prints 41 tools.

**Best mode for the benchmark.**
Daemon running, `include_screenshot:false`, fast path on, calls through MCP or `cua-driver call`.

**Ideas worth reusing.**
`AXSelectedText` as the first choice for inserting text.
Enablement of web trees cached per process lifetime.
An action result that names the route used and whether the effect was seen, instead of a bare "ok".
The knowledge that opening a menu in a background app can take key focus from the user.

**What not to copy.**
The size.
Telemetry, updater, recording, overlay, virtual display and a policy language are each defensible, and together they are a product an order of magnitude larger than what the goal here needs.
The dependence on private system calls for the main input path is a maintenance risk on every macOS update.

### Peekaboo

Swift, MIT, version 4.11.1.
About 270,000 lines of Swift in `Core` and the CLI, plus five submodules.

**Architecture.**
A CLI, a menu bar app, an MCP server, a reusable daemon and a "Bridge" inside the app, each with its own socket (`docs/daemon.md`).
A command picks a host by a preference order, and a snapshot reference can only be used with the host that produced it.
It bundles its own AI agent and model provider layer.

**How it reads the tree.**
`peekaboo see` is built around a screenshot with detected elements laid over it.
Elements come from the accessibility tree through `AXTreeCollector.swift`, with batched attribute reads in `AXDescriptorReader.swift` and per-attribute fallback.
Elements smaller than 5 points are dropped.
An accessibility-only mode exists (`--tree --no-screenshot`).

**How it acts.**
Background clicks use accessibility actions.
Background keys use `SLEventPostToPid` loaded at run time, falling back to `CGEvent.postToPid` (`BackgroundInputDriver.swift`).
Its permission note lists a third grant, Event Synthesizing, for background keyboard delivery.

**What it keeps.**
The daemon keeps up to 16 trees for 1.5 seconds (`ElementDetectionCache.swift`, `docs/commands/see.md`).
An action invalidates the cache.
This is a time based cache, not an event based one: a UI change inside the 1.5 seconds that the tool did not cause is served stale.

**Where the time goes.**
Not measured here.
From code: screenshot capture and image handling on the default path, and host selection across three runtimes before a command runs.
Screen Recording is a required permission, not an optional one.

**Best mode for the benchmark.**
Daemon started, `see --tree --no-screenshot`, element ids from that snapshot.

**Ideas worth reusing.**
The explicit statement that the grant belongs to the host process, and a status command that says which host holds it.
The warning that a new signing identity makes macOS treat the binary as a new client, so grants are lost.

### axcli

Rust, MIT OR Apache-2.0, 6,185 lines.

**Architecture.**
A one-shot CLI with a Playwright style locator language: role, text and DOM class selectors, read from `AXDOMClassList` on web content.

**How it reads the tree.**
One `AXUIElementCopyAttributeValue` call per attribute per node (`src/accessibility.rs`).
No batching, no messaging timeout, no cache.

**How it acts.**
`AXPress` and value writes, or `CGEvent` input in `src/input.rs`.
Pointer events set a window location through the private `CGEventSetWindowLocation`.
Its own help text says the pointer path activates the app when the window is covered, and that some Electron apps activate themselves after receiving events.

**Where the time goes.**
Not measured here.
From code: several calls per node, and a full search from the root for every locator.
The earlier hint for exactly this pattern was 234 to 242 ms to find one element.

**Ideas worth reusing.**
A locator string is a ref that survives a restart of anything, because it describes the element instead of pointing at it.
The engine here uses that as the fallback when a kept handle dies.

### agentcursor

TypeScript and Rust, MIT.
Mostly a browser tool that moves a human-like cursor through an extension.
The desktop part is a 2,100 line Rust binary (`rust/src`).

**How it reads the tree.**
`rust/src/mac.rs` walks with batched attribute calls and a 1.5 s messaging timeout, clipped to the window rectangle.

**What it keeps.**
No daemon.
`rust/src/view.rs` writes a small state file per app so that separate calls agree on refs.
A ref `[dN]` is keyed by role, name and position rounded to 8 points.
A diff read compares the lines of the previous read with the new ones and prints only added and removed lines, counting moved and unchanged ones.

**Where the time goes.**
Every read is a full walk, and the diff is computed afterwards.
The diff saves tokens and no time.
A ref keyed by position breaks when the window scrolls or moves.

**Ideas worth reusing.**
The diff output shape: removed lines, added lines, then one summary line with counts.
Leaving the value out of the identity key, so typing into a field does not rename it.

### axmd

Swift, MIT, one file of 168 lines.

**How it works.**
One batched call per node, a 2 s messaging timeout, output as Markdown lines.
`--diff` compares with the previous output kept in a temp file.
`--press i` and `--type i text` act on the i-th line of a fresh walk.

**Where the time goes.**
A new process and a full walk per call.
An index from an earlier read can point at another element after any change, and nothing checks it.

**Ideas worth reusing.**
The proof that the useful core is small.
A reader, a formatter and a diff fit in under 200 lines, so most of the size of the larger projects is not in the reading.

### computer-harness

Python, MIT, 1,414 lines.

**Architecture.**
A Python daemon that holds the permissions, and a client that sends Python snippets to it.
Its stated model is the same as the Codex desktop tool: a window screenshot plus an indexed tree, then click by index or by coordinate.

**How it reads the tree.**
`computer_harness/engine.py` reads one attribute per call through the Python bridge, up to 400 elements, and takes a screenshot by default.

**How it acts.**
A background tier (`AXPress`, value writes, clicks through `CGEventPostToPid`) and a foreground tier (typing and keys through the system event tap).
Its skill file states a rule learned in the field: foreground calls took focus from the user during a recorded demo, so the foreground tier must be opt in.

**Where the time goes.**
Several bridged calls per node, and a screenshot per state read.
Typing is foreground only.

**Ideas worth reusing.**
Two named tiers with the disturbing one opt in.
The engine here keeps that split and measures it.

### faster-mac-use (AGPL-3.0, ideas only)

Python with a Swift helper of about 9,400 lines.
A Swift daemon listens on a Unix socket and a Python layer serves MCP.
One call can carry a batch of steps.
It uses batched reads, an observer, and events posted to a process.
Its code refuses to send keys to a window that is not the app's main window, with the reason that events posted to a process are routed to the main window.
It also carries browser control over a debugging protocol, an extension bridge, captcha solving, autofill and telemetry.

Ideas noted, to be implemented independently: several steps in one call, and the main-window limit of events posted to a process, which becomes a rule in the design here.

### axle (AGPL-3.0-only, ideas only)

Rust, about 54,000 lines.
The closest relative of the design here: a persistent agent process, a client CLI and an MCP server.
It registers an observer before an action and waits until no notification arrived for a quiet period, which it calls settle detection.
After an action it returns a diff of the tree instead of a new tree.
It classifies each step as confirmed, unverified or suspected no-op.
An index is re-resolved against a fresh walk through a fingerprint right before acting, and zero or several matches mean refusal.
Its header for that module records why: an index from an earlier walk once pressed Minimize on the wrong window.
It also carries screen streaming, incremental OCR, a ghost display, an overlay and a menu bar app.

Ideas noted, to be implemented independently: settle by quiet period on notifications, a diff as the answer to an action, three verification states, and refusal on ambiguous re-resolution.
Its notifications drive waiting, not an incrementally updated tree: reads still walk.

## Across the projects

| | Process model | Calls per node | Kept between calls | Notifications used for | Default read includes a screenshot | Refs |
|---|---|---|---|---|---|---|
| agent-desktop | new process per call, MCP included | 3 to 4 | files on disk | nothing | no | per snapshot, with element token |
| cua-driver | daemon | 1 | snapshot in memory | window lifecycle | yes | per snapshot index |
| Peekaboo | daemon or app | 1, with fallback | trees for 1.5 s | not for the tree | yes | per snapshot id |
| axcli | new process per call | one per attribute | nothing | nothing | no | locator strings |
| agentcursor | new process per call | 1 | state file | nothing | no | role, name, rounded position |
| axmd | new process per call | 1 | previous text | nothing | no | line index |
| computer-harness | Python daemon | one per attribute | last state | nothing | yes | per state index |
| faster-mac-use | daemon | 1 | in memory | not established | not established | uid |
| axle | daemon | 1 | in memory | settle after actions | no | index plus fingerprint |

"Not established" means the source was not read far enough to state it.

### Bottlenecks, in order of what the evidence supports

1. **Tokens on the default path.**
   cua-driver, Peekaboo and computer-harness return a screenshot with every state read by default.
   agent-desktop's tool list alone is 43,979 bytes (measured).
   The earlier hint saw 13,441 bytes against 2,829 for the same 76 elements.
2. **Full walk on every read.**
   No project read here updates a kept tree from notifications.
   The ones that diff do so after a full walk, which saves tokens and no time.
   A full walk of a long list took 10.3 s in the earlier hint, so a bounded, visible-only walk matters more than any other single choice.
3. **Round trips.**
   Most tools need a read after each action to learn what happened.
   Only axle answers an action with the change.
4. **Refs that die on the next change.**
   Per snapshot indices force a new read before the next action, which multiplies points 1 to 3.
5. **Calls per node.**
   One batched call per node is common knowledge by now.
   agent-desktop, axcli and computer-harness still spend more.
6. **Process start.**
   Measured at 6 to 14 ms, so it is the smallest of these.
   What a fresh process really loses is the warm connection and every kept handle.
7. **Size.**
   Five of the nine projects are between 47,000 and several hundred thousand lines.
   axmd shows that the reading core is about 200 lines.
   Size is where maintainability, the last goal on the list, is lost.

### Where the others are ahead

This list is what the design has to respect, not beat by assertion.

- cua-driver and Peekaboo have years of fixes for odd apps: terminals, Catalyst, menus that take key focus, windows on other Spaces.
  A new engine will meet each of those again.
- Their private SkyLight input path exists because the public one fails on some Chromium and Catalyst targets.
  The design here starts with public calls only, and the benchmark decides whether that holds (`spec.md`, falsifier X4).
- agent-desktop's handling of deadlines and of uncertain delivery is more careful than anything a first version here will have.
- All three run on more than one kind of host and are packaged, signed and documented.

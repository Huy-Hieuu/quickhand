# quickhand

**quickhand lets an AI agent read and operate Mac apps in the background, while you keep using your Mac.**

An agent that works on your Mac should not get in your way, and should not say "done" when nothing happened.
quickhand uses the names, values and buttons that macOS already offers to screen readers, so it needs neither your mouse nor a screenshot for every look.
After each step it checks the window and tells the agent what really changed.

<!-- PLACEHOLDER: replace docs/images/demo.svg with the recording of docs/demo.md before this is merged. -->
![Placeholder for the demo: an agent fills in an invoice form behind the terminal, and is refused when it tries to delete a line](docs/images/demo.svg)

**Measured so far:** a command gets its answer from the running engine in 6.9 ms (median of 60 runs, [raw data](bench/results/2026-12-25-client-start/startup.json)).
That is the overhead of quickhand alone, without reading a window.
The comparison with other tools on live windows [is not published yet](#results).

Status: early, version 0.1.0. Free to use under the MIT license.

## Start in 3 steps

You need an Apple silicon Mac with macOS 15 or later and Apple's command line tools (`xcode-select --install`).

**1. Build it**, in a folder of your own such as your home folder, and not under `/tmp`: macOS does not list an app from there in the Accessibility settings.

```
git clone https://github.com/Huy-Hieuu/quickhand.git && cd quickhand
./build.sh
```

**2. Give it permission.** `doctor` says what is missing and where to switch it on. It never opens a prompt.

```
.build/Quickhand.app/Contents/MacOS/quickhand doctor
```

If Quickhand does not show up in the Accessibility list after you add it, check that the app is not under `/tmp`.
A copy of `Quickhand.app` in `~/Applications` works too. Then use the path of that copy in every command and in step 3.

Then name the apps it may operate, one line per app. Without such a line it can read apps and operate none.

```
echo 'allow com.apple.TextEdit' >> "$HOME/Library/Application Support/quickhand/policy.txt"
```

**3. Connect your agent.** Add this to the settings of any MCP client, with the full path of your copy:

```json
{
  "mcpServers": {
    "quickhand": {
      "command": "/path/to/quickhand/.build/Quickhand.app/Contents/MacOS/quickhand",
      "args": ["mcp"]
    }
  }
}
```

No agent at hand? Open TextEdit and try it from the terminal:

```
.build/Quickhand.app/Contents/MacOS/quickhand see --app TextEdit
```

All commands are in [docs/usage.md](docs/usage.md).

## How it works

```mermaid
flowchart TB
    agent["AI agent"] -->|MCP| engine
    shell["Terminal or script"] -->|command line| engine
    subgraph engine["quickhand engine, one process on your Mac"]
        direction LR
        gate["1. Policy: is this allowed?"] --> act["2. Read or act"] --> check["3. Check what changed"]
    end
    engine <-->|macOS Accessibility| app["Mac app, in the background"]
    policy["policy.txt, written by you"] --> engine
    engine --> log["actions.jsonl, a log of every action"]
```

The agent sees a window as short lines, each with a name it can act on.
After an action it gets a verdict and only the lines that changed:

```
$ quickhand act set e8 "12.50"
step 1 ok via=ax
~ e8 field "Amount" ="12.50"
(1 changed, 0 added, 0 removed, 33 elements, 31 ms)
```

This example shows the format. Its time is not a benchmark.

There are five tools: `see` (read a window), `find` (look for an element), `act` (up to 16 steps in one call), `wait` (until something is true) and `look` (an image, when the text is not enough).

## What makes it safe

- **You choose the apps.** It operates only apps that you listed, and from the first one you list it reads only those, too. Password managers, Keychain and System Settings are always off limits.
- **Risky steps are refused.** Send, submit, delete, pay, password fields, Return and buttons without a label are refused, and no setting turns them on.
- **It does not guess.** If a button changed or disappeared, the step stops. It never moves on to a similar one, and it never repeats a step with an unclear result.
- **Every action is logged first.** No log entry, no action. Typed text is left out of the log.
- **Secrets stay hidden.** The value of a password field is never read, and the field is black in images.
- **It opens no network connection.** Your AI client does: what the agent reads goes to the model you connected.

Tests cover these rules, in [ActTests](Tests/EngineTests/ActTests.swift) and [LookTests](Tests/EngineTests/LookTests.swift).
They guard against an agent that is wrong or was misled by text on the screen.
They do not protect a Mac that already runs hostile software. The full reasoning is in [docs/design.md](docs/design.md), D12.

## Results

| What was measured | Median | 95th percentile | Runs | Raw data |
|---|---|---|---|---|
| Start the client, ask the engine, get a refusal | 6.9 ms | 9.1 ms | 60 | [startup.json](bench/results/2026-12-25-client-start/startup.json) |
| The same, for the list of running apps | 13.2 ms | 17.0 ms | 60 | [startup.json](bench/results/2026-12-25-client-start/startup.json) |
| **PLACEHOLDER: reading and acting on live windows, next to other tools** | pending | pending | pending | pending |

How it was measured: each command was timed from start to exit by [bench/startup.py](bench/startup.py), taking turns, after 3 warm-up rounds.
The file holds every single run, but not how busy the Mac was, so read these as a size and not as a record.

The live comparison will come from a Mac that nobody uses during the run, with every tool on the same test window, and success judged by the log of the test app and not by what a tool says.
Results where quickhand loses will be in it too.
You can run it yourself: [docs/benchmark.md](docs/benchmark.md).

## Limits

- Mac only, and built from source. There is no download yet.
- Sending, submitting, deleting and paying do not work yet, by design. Approval by Touch ID is written and switched off until it is proven on a real Mac.
- It cannot choose from a pop-up menu, drag and drop, or act in a window that offers no accessibility information.
- Some apps may ignore keys that are sent to them in the background. This is not measured yet.
- quickhand never brings an app to the front on purpose, but an app can come forward by itself. Then quickhand puts yours back and says so.
- Finding risky buttons by their label is a guard rail and not a proof: a button that sends and is called "Go" is not recognised.
- A rebuild loses the permission unless you [sign with your own certificate](docs/signing.md).

## Documentation

| Page | For |
|---|---|
| [Usage](docs/usage.md) | Every command, the policy file, the log |
| [Demo](docs/demo.md) | The script of the recording, to repeat it yourself |
| [Benchmark](docs/benchmark.md) | How to measure, and what each script does |
| [Design](docs/design.md) | Each decision with its reason, its cost and what would reverse it |
| [Specification](docs/spec.md) | Numbered requirements, targets, and results that would prove the design wrong |
| [Speed](docs/speed.md) | Where the time of a read goes |
| [Research](docs/research.md) | How nine similar projects work, from their source |
| [Signing](docs/signing.md) | How to keep the permission after a rebuild |

Working on the code: `./test.sh` runs every test and needs no permission.
The engine is plain Swift with no third party packages.

## License

MIT, see [LICENSE](LICENSE).

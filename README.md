# quickhand

A computer-use engine for AI agents on macOS.
It reads and operates apps through the accessibility tree, in the background, with short text replies instead of screenshots.

## Status

Early: it reads, and it can press, set, select, type, send keys, scroll and choose menu items, up to 16 steps per call, in the apps you allow.
Those actions are tested against stand-ins only, and have not run on a live window yet.
`./make-certificate.sh` once and then `./install.sh` put the app into `~/Applications`, so that the permission is given one time only.
`./build.sh` builds `.build/Quickhand.app`, and the `quickhand` binary inside it is both the engine and its command line client.
The engine needs the Accessibility permission, and a rebuild loses it unless you sign with a certificate of your own, see `docs/signing.md`.
`quickhand doctor` says what it has and what to switch on, and never opens a prompt.
`quickhand look --app TextEdit --out image.png` gives an image when the text is not enough. Password fields are black in it, and it needs the Screen Recording permission.
For an MCP client the command is `quickhand mcp`, with the tools `see`, `find`, `act`, `wait` and `look`.

```
quickhand see --app TextEdit
quickhand find "Save" --app TextEdit
quickhand act press e12
quickhand send e40 "On my way" to e12
quickhand act set e5 "12.50" expect e8 enabled then menu TextEdit "File" "Export as PDF..."
```

An action needs your permission per app: a line `allow com.apple.TextEdit` in `~/Library/Application Support/quickhand/policy.txt`.
Once that file has an `allow` line, only the listed apps can be read, too.
Sending, submitting, deleting, paying, unlabeled buttons, password fields, Return and unknown shortcuts are refused.
A line `sensitive touchid` in that file makes each of them wait for your finger instead: `quickhand approve ID` shows the Touch ID sheet with the exact step, and the approval is good for that step, once, within 5 minutes.
`quickhand send FIELD TEXT to RECIPIENT` sends one message and answers `sent`, `not_sent` or `unknown`, after reading the conversation. An unknown one is never sent again without your finger.
`send ... --file PATH` sends a file or an image with the text. It goes through the clipboard, which is put back afterwards.
To send while you are away, give leave ahead of time with one finger: `quickhand grant FIELD to RECIPIENT --minutes 60 --count 5`. It is for that recipient and for sending only, and `quickhand revoke` ends it.
Run `swift run -c release presence` once before you switch it on: it shows you that the sheet cannot be passed without a finger on your Mac.
This guards against a mistaken agent, not against hostile software running as you, see `docs/design.md`, D12.
Every action is logged in `actions.jsonl` next to that file, without typed text.

What exists today:

- `docs/research.md`: how nine existing projects work, read from their source, and what could be measured so far.
- `docs/design.md`: the architecture, each decision with its reason, its cost and what would reverse it.
- `docs/speed.md`: where the time of a read goes, and how close a read is to the least it can cost.
- `docs/headless.md`: how to call it from a script or launchd, the exit codes, and what works with a locked screen.
- `docs/signing.md`: how to keep the permission across rebuilds.
- `docs/spec.md`: the interface, the target numbers, the benchmark plan and the results that would prove the design wrong.
- `Sources/`: the engine and the client. `./test.sh` runs every test, with no permission needed.
- `bench/`: two small measurement scripts and their raw results.
- `bench/fixtures/`: our own test apps (a form, a 5,000 row list, a simulated user's window), each logging what really happened to it.
  `python3 bench/tests/test_fixtures.py` builds and checks them, with no permission needed.
- `bench/fixtures/web/`: the form once more as a web page in Electron, which ignores a value written from outside.
- `bench/fixtures/browser.sh`: a pinned test browser for the same page, with an empty profile.
- `bench/tasks.py`: scripted tasks that act on those windows, judged from their logs.
- `bench/compare.py` and `bench/idioms.py`: the same tasks done by every tool in its own best way, counting calls and bytes.
- `bench/hands.py`: the live check of sending, files, grants and headless, with a person who gives the finger. It counts every change of the front app.
- `bench/background.py`: whether the work gets done and the person is left alone while they type. It takes the keyboard while it runs.
- `bench/changes.py`: whether an app reports every change, which decides if a read may ask only for what changed. That is built and off.
- `bench/images.py`: the time and the bytes of an image of one window, for every tool that can give one.
- `bench/look.py`: whether secret fields are black in an image, and whether a covered window can be seen.
- `bench/run.py` and `bench/tools.py`: the benchmark harness and one adapter per compared tool, see "Run the read-only measurement".

No claim of speed or token savings is made yet.
Reading, the diff and find have worked on a live window, in a first run on a Mac that was busy with other work.
That run did not show the lead over the best other tool that the design aims for.
No numbers from it are published: public numbers come only from a quiet machine, and that run is still to be done.
Check X1 of `docs/spec.md`, whether the engine process pays for itself, is open for the same reason.

## Run the read-only measurement

It reads two windows of our own fixture apps and nothing else.
It never types, clicks or takes a screenshot.

You need an Apple silicon Mac with macOS 15 or later, the command line tools (`xcode-select --install`), and Python 3.9 or later.
The terminal app you use needs the Accessibility permission: System Settings, Privacy & Security, Accessibility.
Quit and reopen the terminal after giving it.
The screen has to be unlocked.
If it locks during the run, the harness waits and repeats what the lock touched.
For numbers worth keeping, close everything else and leave the Mac alone until it ends.

1. Get the source, as a clone or as a tarball.

```
git clone https://github.com/Huy-Hieuu/quickhand.git && cd quickhand
```

```
curl -L https://github.com/Huy-Hieuu/quickhand/archive/refs/heads/main.tar.gz | tar xz && cd quickhand-main
```

2. Build everything and check the permission.
   It has to print `"accessibility":true` and `"screen_locked":false`.

```
./build.sh && ./bench/fixtures/build.sh && .build/fixtures/QHForm.app/Contents/MacOS/QHForm preflight
```

3. Run quickhand only: through the CLI, over a kept connection, and as a fresh process per call.

```
python3 bench/run.py --name quickhand-read --read-only --tools quickhand
```

4. Get the other tools at pinned versions into `.build/tools`, then run all of them.
   Two of them are built from source and need `cargo`. Without it they are skipped and listed as not measured.

```
./bench/get_tools.sh
python3 bench/run.py --name all-read --read-only
```

For a first look, add `--reps 20 --warmup 3 --cold 3`.
The harness opens and closes the fixture windows by itself, behind the window you use.
To see them on their own: `open -g .build/fixtures/QHForm.app` and `open -g .build/fixtures/QHList.app`.

Results land in `bench/results/<date>-<name>/`: `summary.md` has the tables, `ops.jsonl` one line per repetition, and `meta.json` the versions and everything that was not measured.
The tools take turns within every repetition, so a busy moment hits all of them.
Compare numbers only within one run, never with numbers saved from another.
Rows are written as they happen, so a killed run keeps them.
A failed row carries the start of what the tool answered.
A call over 10 s is recorded as too slow and that operation is dropped for that tool (`--limit`).
A tool spends at most 60 s on one operation of one fixture and then keeps the repetitions it has (`--budget`).

## Aims

- Fast: a window read in tens of milliseconds from a warm engine.
- Light: one small process that does nothing while nothing happens.
- Frugal: a reply to an action carries what changed, so the agent needs fewer calls and fewer tokens.
- Quiet: no focus change, no pointer move, no lost keystroke for the person using the Mac.
- Safe: reading is free inside a stated scope; sending, deleting, buying and password fields are off, or need a finger on the sensor for each step; text on screen is data and never an instruction.
- Small: an engine one person can read.

## License

MIT, see `LICENSE`.

# Running the benchmark

Raw results that are published lie in `bench/results/`.
So far they hold start costs only.
Numbers for reading and acting come from a quiet Mac, and that run is still to be done.
What is measured and why is in [spec.md](spec.md), section 7.

## The read-only measurement

It reads two windows of our own test apps and nothing else.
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
The harness opens and closes the test windows by itself, behind the window you use.
To see them on their own: `open -g .build/fixtures/QHForm.app` and `open -g .build/fixtures/QHList.app`.

## Reading the results

Results land in `bench/results/<date>-<name>/`: `summary.md` has the tables, `ops.jsonl` one line per repetition, and `meta.json` the versions and everything that was not measured.
The tools take turns within every repetition, so a busy moment hits all of them.
Compare numbers only within one run, never with numbers saved from another.
Rows are written as they happen, so a killed run keeps them.
A failed row carries the start of what the tool answered.
A call over 10 s is recorded as too slow and that operation is dropped for that tool (`--limit`).
A tool spends at most 60 s on one operation of one test window and then keeps the repetitions it has (`--budget`).

## What is in `bench/`

- `run.py` and `tools.py`: the harness, and one adapter per compared tool.
- `fixtures/`: our own test apps (a form, a 5,000 row list, three similar windows, a simulated user's window), each logging what really happened to it.
  `python3 bench/tests/test_fixtures.py` builds and checks them, with no permission needed.
- `fixtures/web/`: the form once more as a web page in Electron, which ignores a value written from outside.
- `fixtures/browser.sh`: a pinned test browser for the same page, with an empty profile.
- `tasks.py`: scripted tasks that act on those windows, judged from their logs.
- `compare.py` and `idioms.py`: the same tasks done by every tool in its own best way, counting calls and bytes.
- `background.py`: whether the work gets done and the person is left alone while they type. It takes the keyboard while it runs.
- `changes.py`: whether an app reports every change, which decides if a read may ask only for what changed. That is built and off.
- `images.py`: the time and the bytes of an image of one window, for every tool that can give one.
- `look.py`: whether secret fields are black in an image, and whether a covered window can be seen.
- `startup.py` and `mcp_call.py`: the start cost of a tool and of one MCP call.
- `presence/`: the manual check of the Touch ID approval. It needs a person.

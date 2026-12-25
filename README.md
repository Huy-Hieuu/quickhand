# quickhand

A computer-use engine for AI agents on macOS.
It reads and operates apps through the accessibility tree, in the background, with short text replies instead of screenshots.

## Status

Early: it can read, it cannot act.
`./build.sh` builds `.build/Quickhand.app`, and the `quickhand` binary inside it is both the engine and its command line client.
The engine needs the Accessibility permission, and until the build has a stable signature a rebuild loses it.

```
quickhand see --app TextEdit
quickhand find "Save" --app TextEdit
```

What exists today:

- `docs/research.md`: how nine existing projects work, read from their source, and what could be measured so far.
- `docs/design.md`: the architecture, each decision with its reason, its cost and what would reverse it.
- `docs/spec.md`: the interface, the target numbers, the benchmark plan and the results that would prove the design wrong.
- `Sources/`: the engine and the client. `./test.sh` runs every test, with no permission needed.
- `bench/`: two small measurement scripts and their raw results.
- `bench/fixtures/`: our own test apps (a form, a 5,000 row list, a simulated user's window), each logging what really happened to it.
  `python3 bench/tests/test_fixtures.py` builds and checks them, with no permission needed.
- `bench/run.py` and `bench/tools.py`: the benchmark harness and one adapter per compared tool.
  It has not produced a comparison yet, because that needs the Accessibility permission.

No claim of speed or token savings is made yet.
Those claims wait for the benchmark described in `docs/spec.md`.

## Aims

- Fast: a window read in tens of milliseconds from a warm engine.
- Light: one small process that does nothing while nothing happens.
- Frugal: a reply to an action carries what changed, so the agent needs fewer calls and fewer tokens.
- Quiet: no focus change, no pointer move, no lost keystroke for the person using the Mac.
- Safe: reading is free inside a stated scope; sending, deleting, buying and password fields stay off until the system can prove that a person approved; text on screen is data and never an instruction.
- Small: an engine one person can read.

## License

MIT, see `LICENSE`.

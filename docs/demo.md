# Demo script

A recording of about 40 seconds, on our own test window with invented data.
It shows three things: an agent's commands fill in a form that is not in front, each step says what became of it, and a delete is refused.

Everything below runs in a folder of its own, so your policy and log are not touched.

## Before recording

1. Build the app and the test windows.

```
./build.sh && ./bench/fixtures/build.sh
```

2. Set up a clean engine that may operate only the test form, and open the form behind the terminal.
   Run this in the terminal that will be recorded.

```
export QUICKHAND_DIR=$(mktemp -d)
echo 'allow dev.quickhand.fixture.form' > "$QUICKHAND_DIR/policy.txt"
alias quickhand="$PWD/.build/Quickhand.app/Contents/MacOS/quickhand"
quickhand stop
open -g .build/fixtures/QHForm.app
quickhand doctor
```

   `stop` answers `no engine is running`, which is fine.
   `doctor` has to say `accessibility: granted`, `screen: unlocked` and `apps: only these may be read and operated: dev.quickhand.fixture.form`.

3. Place the windows.
   The form "Invoice 0042" opens at the lower left. Put the terminal on the right half, about 90 columns wide, text at 16 points or larger, and let it cover no part of the form.
   Click into the terminal once: it stays the active window for the whole recording.
4. Hide everything private: other windows, desktop icons, notifications (switch on Do Not Disturb), and the user and host name in the prompt (`PS1='$ '`).
5. Run `clear`, then start recording a region that holds the form and the terminal and nothing else.

## The recording

Type each command, or paste it. Do not touch the form.

| Time | Command | What appears |
|---|---|---|
| 0 to 8 s | `quickhand see --app QHForm` | The form as lines, from `e1 window "Invoice 0042"` down. `Customer` is `e4`, `Reference` is `e6`, the box `Paid` is `e13`, and `Passcode` shows `secure` and no value |
| 8 to 20 s | `quickhand act set e4 "Ada Example" then set e6 "R-17" then set e13 on` | In the form both fields fill and the box gets its tick, while the terminal stays active. In the terminal: `step 1 ok`, `step 2 ok`, `step 3 ok`, then the changed lines |
| 20 to 26 s | `quickhand find "Delete line" --app QHForm` | One line with the ref of the button, called `REF` below |
| 26 to 33 s | `quickhand act press REF` | `step 1 refused class=delete`, then `would press button "Delete line" in "Invoice 0042" ("QHForm"), and sensitive actions are off` |
| 33 to 40 s | `cut -c1-150 "$QUICKHAND_DIR/actions.jsonl"` | The log of the steps, without the typed text |

If `see` shows other refs than the ones in the table, use those it shows.
If a step answers anything else, stop and keep the output: the recording must show what really happens, so nothing is cut or staged.

## After recording

```
quickhand stop
pkill -x QHForm
```

Save it as `docs/images/demo.gif`, at most 1,200 pixels wide and 5 MB, playing at normal speed.
Then point the image line in `README.md` at it, write the alternative text without the word placeholder, and delete `docs/images/demo.svg`.

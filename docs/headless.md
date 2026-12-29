# Headless: from a script or launchd

```
quickhand --headless send --app Chatter "The build is green" to "Ada"
{"code":"sent","exit":0,"ok":true,"text":"sent the conversation with \"Ada\" shows it"}
```

`--headless` comes first, before the verb.
The answer is one line of JSON on stdout, stderr stays empty, and the exit code says what a script may do next.

| Exit | Meaning | What to do |
|---|---|---|
| 0 | done, or `sent` | go on |
| 1 | not done | read `text`, trying again is safe |
| 2 | not understood | fix the call |
| 3 | **it may have happened** | do not repeat it, a person has to look |
| 4 | a person has to do something first: a grant, a permission, a line in `policy.txt`, or take out a file that was attached and not sent | tell them |
| 5 | the screen is locked | try again later |
| 6 | no engine, and none could be started | look at `text` |

`code` is `ok`, `sent`, `not_sent`, `unknown`, an error code or the verdict of the last step.
`why` says why a message was not sent.
`done` is the number of steps of `act` that ended well, so after exit 1 or 4 with `done` above 0 the first steps did happen.

## What it never does

- It shows no window, no icon in the Dock or the menu bar, and no Touch ID sheet. `approve` and `grant` do not exist here.
- It does not bring an app to the front and does not move the pointer.
- It sends nothing without a grant. A person gives one before, with a finger:

```
quickhand grant to "Ada" --app Chatter --minutes 60 --count 5
```

Add `--files` when files may go too, and then `send ... --file /whole/path.png`.
The conversation has to be open in the app: `send --app` looks for the name above a message field and opens nothing.
A grant is in the memory of the engine, so a restart of the engine or of the Mac ends it.

## launchd

A launch agent of the logged-in user works. A launch daemon does not, because it has no access to the screen.
`~/Library/LaunchAgents/example.quickhand.report.plist`:

```
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>Label</key><string>example.quickhand.report</string>
<key>ProgramArguments</key><array>
  <string>/Users/ME/Applications/Quickhand.app/Contents/MacOS/quickhand</string>
  <string>--headless</string><string>send</string><string>--app</string><string>Chatter</string>
  <string>The build is green</string><string>to</string><string>Ada</string>
</array>
<key>StartCalendarInterval</key><dict><key>Hour</key><integer>18</integer><key>Minute</key><integer>0</integer></dict>
<key>StandardOutPath</key><string>/tmp/quickhand-report.jsonl</string>
</dict></plist>
```

Load it with `launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/example.quickhand.report.plist`.

## Display off and screen locked

Measured on macOS 26.4.1, Apple silicon, with the screen locked and the display off, from a launch agent and from a shell:

| | Screen locked, display off | Display off, not locked |
|---|---|---|
| Engine starts, answers, right exit codes | yes | not measured |
| List of apps, `doctor`, `grants` | yes | not measured |
| Read a window | **no**: macOS gives the app itself in place of its window, also to a program that asks about its own window | not measured |
| Act, send | **no**, refused with exit 5 before anything is touched | not measured |
| Approve, grant | **no**: the key for the finger cannot be made (error -25308) | not measured |

So a locked Mac sends nothing, grant or not.
Whether the screen locks when the display goes off is a setting: System Settings, Lock Screen, "Require password after screen saver begins or display is turned off".

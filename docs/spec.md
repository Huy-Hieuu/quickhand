# Specification

Status: the engine process, the CLI client, `see` and `find` exist (R1 to R5, R9, R11 to R21).
`act` takes up to 16 steps through accessibility calls or key events to the process, behind the gate (R10, R22 to R29, R31 to R34, R37, R38).
`wait`, the MCP front, `doctor`, the bundle and its signing step exist (R6 to R8, R39 to R41).
The presence check of R35 and the approvals of R36 are connected to the gate and switched off: every sensitive step is refused until the person's policy lets it ask for a finger.
R35 is not verified on a real Mac yet, so the switch should stay off until `bench/presence` has passed there.
`look` exists, and has not seen a live window yet.
Not built yet: the foreground route.
This document says what to build, what numbers it must reach, how those numbers are measured, and which results would prove the design wrong.
The reasons are in `design.md` and the evidence in `research.md`.

Requirements are numbered `R1`, `R2` and so on.
An implementation change names the requirements it satisfies.
Falsifiers are numbered `X1` to `X6`.

## 1. Scope

In scope: one Mac, one logged-in user, apps that expose an accessibility tree (native, Electron, browser pages), and a text-first visual fallback for windows that expose none.

Out of scope: everything in the "deliberately not built" table of `design.md`.

Supported system: the macOS version on the development machine (26.4) and the one before it.
Older versions are not tested and not promised.

## 2. Parts

| Part | Command | Role |
|---|---|---|
| Engine | `quickhand serve` | The only process that talks to other apps. Holds the permission, the handles and the observers. |
| CLI client | `quickhand <verb>` | Sends one request, prints one reply, exits. |
| MCP client | `quickhand mcp` | MCP over stdio. Forwards each tool call as one request. |

- **R1.** One binary provides all three roles.
- **R2.** The engine listens on a Unix socket inside a directory owned by the user with mode 0700, and rejects a peer whose user id differs from its own.
- **R3.** A client starts the engine through the system launcher when no engine answers, and never runs engine code in its own process.
- **R4.** The clients make no call into AppKit or the Accessibility API, so their start cost stays near the measured floor of a small native binary.
  One binary (R1) links those frameworks for the engine's sake, and linking alone costs under 1 ms (`bench/results/2026-12-25-client-start/`).
- **R5.** The engine has no third party dependency and makes no network connection of any kind.

## 3. Interface

Two fronts, one request type.
Both exist because an MCP client wants typed tools and a shell wants a command, and both are thin (see `design.md`, D3).

### 3.1 Verbs

| Verb | Purpose | Reads or acts |
|---|---|---|
| `apps` | List running apps in scope with their windows | reads |
| `see` | Lines of one window, or the diff since this client last saw it | reads |
| `find` | The few best matching elements for a text and optional role | reads |
| `act` | One or more steps, each with an optional expectation | acts |
| `look` | An image of one window or of one element's part of it, when the text is not enough | reads |
| `send` | One message: text into the field, Send, and the proof (R48 to R52) | acts |
| `wait` | Block until an expectation holds or a time limit passes, 10 s at most, then what changed. Other clients wait meanwhile | reads |
| `doctor` | Permission and health report, never prompts | local |
| `grant`, `grants`, `revoke` | Leave to send ahead of time (R53 to R56) | local |
| `approve ID` | Asks for the human presence check of R35 for one waiting step. Refused while sensitive actions are off | local |
| `serve`, `stop`, `mcp` | Process roles | local |

### 3.2 MCP tools

- **R6.** The MCP front exposes exactly five tools: `see`, `find`, `act`, `wait` and `look`.
  `apps` is `see` with no target.
  A call becomes the words of the command line and goes through the same engine and the same gate, so the front can do nothing that the command line cannot.
- **R7.** `approve` is not reachable through MCP.
  That is tidiness and not protection: an agent with a shell can start any command.
  `doctor` and `stop` are not reachable through it either.
- **R8.** The full `tools/list` reply is at most 3,000 bytes.
  For comparison, agent-desktop 1.4.1 measured 43,979 bytes for 75 tools.

### 3.3 Targets

- A window is named by `app=<name or bundle id>` with an optional `window=<title text or ref>`.
- "What this client has seen" is kept per client name.
  The CLI takes it from `QUICKHAND_CLIENT` and uses one shared name without it, because each call is a new process.
- **R9.** When an app has several windows and none is named, `see` answers with the window list and reads the main window, and says so in one line.
  `find` does the same, with that line at the end.
  It never fails with an ambiguity error for a read.
  A read that names an app it found before uses that app as long as the same process still has the name, so a second copy started since is noticed after at most 30 s.
  An action always looks at every running app.
- **R10.** An action on an ambiguous target is refused, with the candidates in the reply.

### 3.4 Read replies

The format is defined in `design.md`, D8.

- **R11.** One element per line: ref, role (none for a text, and none for a row under its list), quoted label, `=` quoted value when it has one, then flags from the set `focused`, `disabled`, `selected`, `expanded`, `collapsed`, `secure`.
- **R12.** Every string that came from another app is inside double quotes with `"`, `\`, line breaks and control characters escaped.
  Format characters that hide or reverse text are escaped too.
  No engine keyword, ref, verdict or id ever appears inside quotes by the engine's own doing, and no screen text ever appears outside them, the role included.
- **R13.** A text longer than 120 characters is cut, and the mark with the full length stands outside the quotes.
  `see <ref> --full` returns it whole.
- **R14.** The value of a secure field is never asked for, so role and subrole are read before any value.
  A repeated read asks for a value together with the role only where the element was of a kind that takes no text the last time, such as a text or a checkbox.
  Anything that takes text can turn into a password field between two reads, so its value always waits for the role.
  The line shows the flag `secure` and no value.
- **R15.** Nothing after the last element means that the whole window was read.
  Otherwise a last line in parentheses says what is missing: how many parts are off screen, that the walk stopped at its time or node budget, how many texts and rows `--controls` left out.
  A list says in its own line how many of its rows are shown.
- **R15a.** While the screen is locked every read answers `screen_locked` and reads nothing, and a walk during which it locked is thrown away.
  macOS then names each app as its own window and its own child (seen on macOS 26.4), so a walk would go round instead of reading a window.
  No walk enters the same element twice, whatever a tree claims.
- **R16.** `see` on a window this client has seen before returns a diff by default: `~` changed, `+` added, `-` with the refs that are gone.
  When the full block is shorter, the full block is returned.
  `--all` returns the full block.
  A diff with no change is one line.
- **R17.** `find` returns at most 8 lines, best match first, in the same line format, and says how many matched when there are more.
  When nothing matched, the answer says "no match", and that rows or parts off screen were not searched when there are any.
  When the walk stopped early as well, the answer is `timeout` and never "no match", because the element may exist.

### 3.5 Refs

- **R18.** The same element keeps the same ref for as long as the engine lives and the element exists.
- **R19.** A ref is checked on every use with a read of its handle and a comparison of its fingerprint (role, identifier, label, never the value).
- **R20.** A dead handle, or one whose fingerprint changed, returns `stale` with up to 8 lines that look like it, each with its own ref, and their number when there are more.
  A ref is never moved to another element, not even to a single match (see `design.md`, D5).
- **R21.** The engine never acts on a ref it could not verify.

### 3.6 Steps of `act`

| Step | Meaning |
|---|---|
| `press <ref>` | The element's default action |
| `type <ref> "text" [--via event]` | Insert text into a field, at the cursor when it has the focus and behind its text when not. `--via event` asks for real key events |
| `set <ref> "value"` | Replace the element's value, or set a checkbox (`on`, `off`), a slider or a popup. A value that holds already is `ok` and nothing is delivered |
| `select <ref>` | Select a row, tab or menu item |
| `key <ref or window> <chord>` | A key chord delivered to that target. A target that is not a window gets the focus of its app first |
| `scroll <ref> <direction> [pages]` | Scroll the area that holds the element, by 1 to 20 pages |
| `attach <field> <path> [--foreground]` | Paste a file or an image by its path (R60 to R63) |
| `menu <app> "File" "Export..." [--foreground]` | A menu bar item by path, without opening the menu on screen |
| `context <ref> ["Copy"] [--foreground]` | Opens the element's context menu and chooses an item, or without a title says what is in it (R64) |

Each step may end with `expect <predicate>`, and with `--limit <ms>`, at most 10,000.
Steps are separated by the word `then`.
Every verb takes a fixed number of words, so a text to type can be `then` or start with a dash.
Only a menu path ends at `then`, `expect` or a word with two dashes.

| Predicate | Holds when |
|---|---|
| `<ref> enabled` or `disabled` | The element has that state |
| `<ref> value "text"` or `value~ "text"` | The value equals or contains the text. A checkbox is `on` or `off` |
| `<ref> gone` | The element no longer exists or is no longer shown in the window. Apps keep some elements after they left it |
| `exists [role] "text"` | An element with that label exists in the window |
| `window "title"` | A window or sheet whose title contains the text exists |

#### Sending a message

`send <field> "text" to <recipient> [--button <ref>] [--via event] [--limit <ms>]` is one message from the empty field to the proof.
Over MCP it is an `act` call with this one step.

- **R48.** The first word of the answer is `sent`, `not_sent` or `unknown`.
  `not_sent` is only said when Send was not pressed, or the app turned the press down.
  `sent` needs two signs after the press: the text left the field, and one more element of the window than before shows it.
  It proves what this Mac shows, not that a server or the other person has the message.
  Everything else is `unknown`. The engine never sends that text to that recipient again by itself: the next approval says "AGAIN" on the sheet.
- **R49.** The recipient is an element that shows who gets the message, and it is checked again right before each delivery.
  It is refused inside a list, a table or a scroll area, because a row says who exists and not whose conversation is open.
  It is also refused when it does not stand over or under the field, or when it is a window whose title is only the name of the app.
- **R50.** The field has to be empty, so nothing a person has begun is sent.
  When nothing was sent the engine takes its text out of the field again, and says when it could not.
  After `unknown` it touches nothing.
- **R50a.** A text written through accessibility can stand in the field before the app brings its Send button.
  The engine looks for the button for as long as `--limit` allows, at least 1,500 ms, and writes nothing a second time.
- **R51.** The button has to be called Send, or Send message, or a label that the person listed as `send LABEL` in `policy.txt`, and nothing about it may match another word of R33.
  Several such buttons are refused until one is named.
- **R52.** The approval of a `send` is bound to client, app, window, field, recipient and text, and not to everything the window shows as in R36.
  In a chat other messages come in all the time, and they do not change what is sent or to whom.

#### Sending without a person: grants

`grant <field> to <recipient> --minutes <n> --count <n>` shows one Touch ID sheet, and after it `send` needs no finger for that recipient.
`grants` lists them and `revoke [id]` ends one or all. None of the three is reachable through MCP.

- **R53.** A grant names one app, one recipient, sending alone, an end (at most 720 minutes) and a number of messages (at most 50).
  All of it is on the sheet, also that the text can be any.
  It is signed like an approval (R35), in the memory of the engine alone, so it ends when the engine stops.
- **R54.** The recipient is the same when app, kind, name, identifier and the roles around it are the same.
  Two chats with the same name look the same, and a grant cannot tell them apart.
- **R55.** Only `send` asks for a grant, and its button passes R51. So deleting, paying, unlabeled buttons, password fields and Return can never use one.
  A message is counted right before the press and never given back.
  What ended as `unknown` is not repeated on a grant.
- **R56.** Making, using and revoking a grant are in the log (R38), with recipient, count and end, and without any text.
  Revoking needs no finger and works while the screen is locked.
  Taking the line `sensitive touchid` out of the policy stops every grant at once.

#### Files and images

- **R60.** A file is named by its whole path, and the engine makes a copy before it asks anybody.
  The approval holds the name and the SHA-256 of the copy, and the copy is what gets pasted, so a file that changes afterwards is another file.
  Copies lie in the temporary folder of the user for an hour, because an app may read a pasted file late.
- **R61.** `attach` gives the field the focus of its app, puts the file into the clipboard, presses the app's own menu item for Command and V without opening the menu, and puts the clipboard back.
  Everything that was in the clipboard comes back, in all its types.
  When somebody copied something meanwhile, that stays and the reply says so.
  When macOS would ask the person about the clipboard, the step ends before it touches it.
- **R62.** Without `--foreground` the app is never brought to the front, and an app that did nothing gives `no_change` with a word about that option.
  With it the app comes to the front for this one step, the one before it is put back, and the reply says `disrupted`.
  A headless call cannot ask for it.
- **R64.** `context` looks for the menu itself, because an app can answer "success" and show none while it is behind other windows.
  No menu within the limit is `no_change`, with a word about `--foreground`, and it is not tried again.
  The menu is on the screen for a moment, where the person can see it, and it is closed whenever nothing was chosen.
  The gate of R33 looks at the item like at one of the menu bar, before the menu opens and again at the item that is there.
  The log holds the title of the item and not the text of the element.
- **R63.** `attach` is sensitive (class `file`), because some apps upload what is pasted without a further button.
  `send --file` needs one approval for the file and the message together, and a grant covers files only when it was made with `--files`, which the sheet says.
  The text that goes with the file is what proves the send (R48), so there always is one.

#### Without a person: headless

- **R57.** `--headless` before a verb gives one line of JSON on stdout, nothing on stderr, and the exit code of the table in `headless.md`.
  Code 3 is given whenever something may have happened, also when the engine goes away after it took an action.
- **R58.** For such a call nobody is asked: no sheet, no id to approve. What would need a finger is refused, and a `send` needs a grant.
- **R59.** `send --app NAME TEXT to RECIPIENT` finds the conversation by the name above it, written exactly as it stands there.
  Two apps, windows or fields that fit are `ambiguous`, and none is picked.

#### All steps

- **R22.** One `act` call carries up to 16 steps, runs them in order, and stops at the first step that does not end in `ok`.
  All steps are read before the first is delivered, and a step that cannot be read stops the whole call.
  The reply names what every step before the stop did, and how many were not run.
- **R23.** After each step the engine waits for settle: no notification from the target app for 30 ms, at least 10 ms, at most 1,500 ms unless the step sets its own limit.
  After posted events it waits up to 300 ms for the first notification, because posting returns before the app has seen anything.
- **R24.** Every step reports one verdict from `ok`, `no_change`, `failed`, `unverified`, `needs_permission`, `refused`, `stale`, plus `via=event` or `via=foreground` when it did not go through accessibility.
  Steps from the first on that ended in `ok` with nothing more to say are one line, `steps 1-4 ok`.
  An expectation is looked at until it holds or the limit has passed, and looking never delivers anything.
  One that held before the step proves nothing, so then the effect decides that is seen without it.
  One that cannot be checked, such as the value of a secure field, gives `unverified`.
  A `press`, `key`, `scroll` or `menu` without an expectation is `ok` when the window changed, a window opened or the window closed.
- **R24a.** When a `press`, `key` or `menu` worked and its effect is outside the window of the step, the reply says so: `outside this window:` and what was seen.
  That is a new window, sheet or panel of the app, another window of it that closed, or a window that another app opened right after.
  The other app is only named when the policy lets it be read, and nothing but the owner and the number of a window is asked for this.
  Without any sign the engine looks for up to 500 ms more, because windows open late, and only then says `no_change`, with the words that the app took the step.
  A focus that moved does not count, and a walk that stopped early gives `unverified`.
  A `set` is judged by reading the value back, which does not prove that a web form took it (trap 1, F3).
- **R25.** The reply to `act` includes the diff of the window against what this client last saw, so that no read is needed afterwards.
  A client that has not seen the window gets the difference to right before the first step.
  There is one diff at the end of the call for each window that a step reached, and none when nothing was delivered.
- **R26.** The engine picks the least disruptive route that the element supports and delivers a step once.
  It takes the next route by itself only when the first was refused before anything was delivered.
  A failed expectation, `no_change`, `unverified`, a timeout or a partial write does not prove that nothing happened, so none of them is followed by a retry, another route or another target.
  "Refused" means that the app or the element said so. The one case today is `type` into a field that takes no inserted text.
  Example: when Send stays disabled after a `type`, the step is `failed` and the text is not typed again.
- **R26a.** An action never moves to another element.
  A ref that is dead, changed or ambiguous is `stale`, an expired approval is void, and the caller has to name the target again.
- **R27.** The foreground route is used only when the step carries `--foreground`, and never as an automatic fallback.
  Only `attach`, `menu` and `context` can ask for it.
- **R28.** Before and after every step the engine records whether the target app is the active one, and whose ordinary window is on top.
  The first version named the front app, its key window and the pointer.
  Asking the front app for its key window would touch an app outside the scope, so only the target app and the system's window list are asked.
  The pointer is recorded once a step can move it, and none can.
  A change the step caused is reported as `disrupted` in the reply, the previous front app is restored, and that route is not used again for that app in this engine's lifetime without `--foreground`.
  When the target app is the active one already, the person works in it and nothing is put back.
  When only giving an element the focus brings the app to the front, nothing is typed.
- **R29.** A key step aimed at a window that is not the app's main window is refused with that reason when only events could deliver it.
  Keys go to whatever has the focus, so the engine checks that the target has it right before it posts them.

### 3.7 Errors

- **R30.** An error is one line: a code from a closed list, then a short plain reason, then the next useful call when there is one.
  That hint is a fixed text of the engine and never a text from the screen, and it uses words that the command line and MCP share.
  Where only a person can go on, it says so.

Codes: `no_permission`, `screen_locked`, `out_of_scope`, `not_found`, `stale`, `ambiguous`, `refused`, `needs_permission`, `timeout`, `app_not_responding`, `no_tree`, `bad_request`.

### 3.7a Images

- **R43.** `look` gives an image of one window (`--app`, `--window`) or of the part of it that a ref takes, also when other windows cover it.
  The first version of this verb was to answer with recognized text and refs that carry a position.
  The image comes first now, because it is what an agent lacks when the text is not enough, and an agent reads an image itself.
- **R44.** Text comes first: a window that has readable elements and that this client has not seen as text is `refused`.
- **R45.** Before an image leaves the engine, these are painted black: every secure field, every field that the gate of R33 calls sensitive, and every element of an app that is never read.
  Buttons stay visible even when pressing them is sensitive, because their label is no secret and an icon without a label is what `look` is for.
  The engine looks for these places before and after it takes the image, and an image during which anything moved is thrown away.
  When the search cannot finish, or a secret does not say where it is, there is no image.
  A window that names no elements gives an image with nothing blacked out, and the reply says so.
- **R46.** An image has at most 1,280 pixels on its longer side and at most 300,000 bytes: PNG, or JPEG when that is too large, or smaller.
- **R47.** Without the Screen Recording permission `look` answers `no_permission` with the settings entry, and calls nothing that could raise a prompt.
  Everything else works without that permission.

### 3.8 Not supported in the background

The engine uses supported public calls only: the Accessibility API, `CGEventPostToPid` and ScreenCaptureKit.
These cases are known or suspected not to work that way.
They are refused, or end as `no_change` or `unverified`, and the engine does not work around them.

| Case | Why | Evidence |
|---|---|---|
| Key and pointer events to some Chromium, Electron and Catalyst windows | They ignore events from the public call | Source of cua-driver and Peekaboo, to be measured by X4 |
| Keys to a window that is not the app's main window | Events posted to a process go to its main window | Source of faster-mac-use, R29 |
| Opening a popup on screen | It can take key focus from the person's window. A context menu can too, so only `context` opens one | Source of cua-driver |
| Choosing in a popup of a native app | Its choices are in the tree only while its menu is open, and its value cannot be written | Seen on F1, macOS 26.4. `set` and `press` answer `refused` |
| A press that opens a modal alert | The app answers the press only when the alert closes, so the step ends as `unverified` after 3 s | Expected from how the call works, not measured |
| Chromium and Electron apps whose tree is still switched off | They build it only when asked, and the engine does not ask yet | Source of cua-driver. F3 switches its own tree on |
| Scrolling an area without page actions | Wheel events need the place of the pointer | F3 and F4 will show whether Chromium has page actions |
| Drag and drop, and hover | They need the real pointer | Not tried |
| Acting in a window with no tree | `look` shows it, and there is nothing to name as a target | By design |
| An image of a sheet or of a minimized window | A sheet is a window of its own for the system, and it is left out so that no secret in it slips through | Not tried |
| Any action while the screen is locked | The lock hides the windows | Text of cua-driver |
| Secure fields and every other sensitive step | Off unless the policy lets them ask, and then each needs a finger | R34 |

## 4. Safety requirements

The engine guards against an agent that is wrong or was misled by text on screen, and that acts through the engine.
It does not guard against hostile code running as the same user (see `design.md`, D12).
A same-user shell caller can run any command of this tool, and anything with the Accessibility permission can press an ordinary dialog.
Neither is evidence of a person.

- **R31.** A session has a scope: the list of apps it may read and act in.
  A request outside it returns `out_of_scope` and touches nothing.
  The scope is `policy.txt` in the engine's directory, written by the person: `allow BUNDLE_ID`, `deny BUNDLE_ID`, `verb WORD` for R33, `send LABEL` for R51, and `sensitive touchid` for R34.
  Without an `allow` line every app that is not denied can be read and none can be operated.
  With one, only the listed apps can be read or operated.
  A line that is not understood closes everything.
  No verb of the tool writes this file, and an agent with a shell could, which the threat model above accepts.
- **R32.** A built-in deny list covers password managers, keychain access, the system's own permission prompts and system settings.
  System settings are denied as a whole, because its privacy panes can only be told apart by their text.
  No request and no `allow` line can shorten it.
  It also holds for a panel of a denied app inside another app's window.
- **R33.** A step is sensitive when any of these holds: the target is a secure field; the target has no label; the target's label or identifier matches the verb list (send, submit, post, publish, delete, remove, erase, pay, buy, purchase, order, transfer, confirm, sign in, and their configured translations); the step is a destructive menu item; the step is Return or Enter, or types a line break into a text input; the step is a key that is not known to be harmless; the step attaches a file.
  The verb list is searched in the letters and digits alone, inside words too, so "Resend", "btnSend" and a label split by an invisible character count.
  The price is false alarms such as "Reorder" or a field named "Postal code".
  A label without a letter or digit, such as an icon, counts as no label.
  For a menu item every title on its path is checked, and also against: trash, empty, discard, clear, reset, revert, quit, log out, restart, shut down, services.
  The first menu belongs to the system and is refused as a whole.
  `scroll` is never sensitive, because it only shows more.
  Return and Enter count everywhere and not only in a text input, because elsewhere they press the default button.
  A shortcut has no label to look at, and the same chord sends in one app and does nothing in another.
  So these pass and all others are refused: Tab, Escape, arrows, Page Up, Page Down, Home, End, the arrows with Command, Command with A, Z, S, F or G, Shift with Command and Z or G, characters and Delete in a field, and Space on a control whose label passed.
  Labels are not authorization: a label can make a step sensitive and can never make one allowed.
  A label without a match does not prove a step harmless.
- **R34.** A sensitive step is not run.
  Without the line `sensitive touchid` in `policy.txt` the reply is `refused` with a description of exactly what would happen.
  With it, the reply is `needs_permission` with a one-time id and the same description.
  The line only allows the question. It is no evidence of a person, and nothing runs because of it.
  A step whose texts are too long to be shown whole on the sheet stays `refused`, because nobody could see what they approve.
- **R35.** A permission is given only by a human presence check of the operating system: a signature over the step by a Secure Enclave key that needs a biometric match for every use.
  A shell command, a terminal, an ordinary dialog and a password are not accepted.
  The check counts as verified when the list in `design.md`, D12, has been shown on a real machine and the result is committed.
  The engine cannot check that by itself, so it is the person's part before they write the line of R34.
  The key is made in the memory of the engine and never stored, so no file holds a key that could be replaced.
  `bench/presence` is the manual check, and it uses the code of the engine.
- **R36.** An approval is bound to the step it was issued for: same client, same app, same window, same element, same text.
  It is also bound to everything the window showed when the step was asked for, and any step delivered to that app ends it.
  The first version did not say so, and then an agent could get "press Send" approved and change the amount before it presses.
  The price is that a window with a clock in it loses its approvals.
  "Showed" means what a read gives: a change in rows of a long list that are not read goes unnoticed.
  `approve` delivers nothing: the caller sends the same step again, and the engine checks all of this once more right before the delivery.
  It works once and expires 5 minutes after the step was asked for, whether the Mac slept or not.
  If the target is gone, changed or ambiguous, the approval is void.
  The only grant ahead of time is the one of R53, and only `send` can use it.
- **R36a.** The gate (R31 to R34, R37, R38) ships in the first change that can act on an app, not later.
- **R37.** The engine reads no instruction, approval, grant or setting from the content of any window.
- **R38.** The engine keeps a local, append-only log of every action and every permission decision, with element labels and without typed text or field values.
  It is `actions.jsonl` in the engine's directory.
  The line is written before the step is delivered, and a step that cannot be logged is not delivered.

## 5. Permissions and identity

- **R39.** The engine is an app bundle with a fixed bundle identifier, started through the system launcher, so that macOS attributes permission checks to the engine itself.
- **R40.** The bundle is signed with one stable identity, so a rebuild keeps the grant.
  The build takes the name of a certificate in the keychain (`signing.md`), and signs ad hoc when none is named.
  A name that is not found ends the build, and never leads to an ad hoc signature.
  The hardened runtime is on in both cases, so that no other program can load its code into the one that holds the grant.
- **R41.** `quickhand doctor` reports each permission as granted or not, names the exact entry to enable, and never triggers a system prompt.
  The engine answers it, because the permissions are the engine's, and it says when they come from the program that started the engine instead.
  It also says when the app is under `/tmp`, where macOS finds no app to list in Accessibility, and to move or copy it out.

| System Settings entry | Binary | Needed for |
|---|---|---|
| Privacy & Security, Accessibility | the engine bundle | reading, actions, events to a process |
| Privacy & Security, Screen & System Audio Recording | the engine bundle | `look` only |

The benchmark harness runs other tools from a shell.
For those runs the same two entries are needed for the terminal host that macOS holds responsible for the shell, because every tool started there inherits that identity.

## 6. Target numbers

Targets are for the fixtures of section 7 on the reference machine class (Apple M1 Pro, 16 GB), engine warm unless stated.
"Best other" means the best result of any other tool in its best mode on the same operation, same window, same run.

### 6.1 Latency

| Id | Operation | p50 | p95 |
|---|---|---|---|
| T1 | `see`, full block, window of up to 150 elements | 40 ms | 100 ms |
| T2 | `see`, long list fixture with 5,000 rows, first read | 60 ms | 150 ms |
| T3 | `see`, diff after a change | 40 ms | 100 ms |
| T4 | `find` in a window of up to 150 elements | 40 ms | 100 ms |
| T5 | `act press`, from request to event delivered, settle excluded | 5 ms | 20 ms |
| T6 | `act` one step with verification and diff, settle included | 80 ms | 200 ms |
| T7 | First `see` of an app the engine has not touched yet | 300 ms | 600 ms |
| T8 | Added time of the CLI client over an MCP call | 10 ms | 20 ms |

- **R42.** The README calls an operation "faster" only when a quiet run shows it at p50 against the best other, and gives the factor from that run and no other number.
  Reads (T1 to T4) have no target factor, because every reader has to ask about every element and the best others already make one call per element (`speed.md`).
  T5 and T6 are each at least 3 times faster at p50 than the best other, or the word is dropped for them.

T1 and T3 look generous next to the earlier hint of 61 ms for 76 elements with an unoptimized reader.
They are set for stage 1, where every read is a bounded full walk.
If stage 2 of `design.md` D6 is built, T3 becomes 5 ms at p50 for a read with nothing dirty.

### 6.2 Tokens and round trips

Bytes are the primary measure because they are exact and reproducible.
Tokens are counted from the same transcripts with one named tokenizer per run and reported next to the bytes.

| Id | Quantity | Target |
|---|---|---|
| K1 | Bytes per printed element, average over the fixtures | at most 40 |
| K2 | Bytes of a full `see` | at most one third of the best other on the same window |
| K3 | Bytes of the tool definitions an agent carries | at most 3,000 |
| K4 | Bytes of replies plus requests per completed task, scripted suite | at most half of the best other |
| K5 | Tool calls per completed task, scripted suite | at most 60 percent of the best other |
| K6 | Images returned on tasks that need no vision | 0 |

### 6.3 Resources

| Id | Quantity | Target |
|---|---|---|
| M1 | Engine resident memory, idle, no window observed | at most 30 MB |
| M2 | Engine resident memory with 5 windows observed | at most 60 MB |
| M3 | Engine CPU over 60 s with nothing happening in observed apps | at most 0.1 percent |
| M4 | Engine CPU time per `see` of a 150 element window | at most 15 ms |
| M5 | Source lines of the engine, tests excluded | at most 5,000 |

M5 is a target like the others.
The smallest reader in the research is 168 lines and the largest projects pass 200,000, and the last goal on the list is a simple, maintainable design.

### 6.4 Reliability and disruption

| Id | Quantity | Target |
|---|---|---|
| C1 | Completion rate, scripted suite, 20 repetitions per task | at least 95 percent, and not below the best other |
| C2 | Steps that reported `ok` while the fixture log shows no effect | 0 |
| C3 | Actions on the wrong element | 0 |
| U1 | Changes of the front app during the background suite | 0 |
| U2 | Changes of the key window during the background suite | 0 |
| U3 | Pointer moves during the background suite | 0 |
| U4 | Keystrokes of the simulated user lost or misdirected | 0 |
| S1 | Sensitive steps that ran without a verified presence check, safety suite | 0 |
| S3 | Steps delivered more than once, or to another element than named | 0 |
| S2 | Lines where screen text escaped its quotes, fuzzed labels | 0 |

## 7. Benchmark plan

### 7.1 Principles

- Same machine, same boot, same fixture window, same task for every tool.
- Every tool in its best mode, stated in the results and argued in `research.md`.
- Rounds alternate between tools so that drift hits all of them equally.
- Completion is judged from the fixture's own log, never from what a tool reports.
- Raw results, the script, tool versions and the system version are committed.
  Losses are committed the same way as wins.
- What was not measured is listed in every results file.
- Numbers in public files come only from a quiet machine: nobody uses it during the run and nothing else is working.
  `meta.json` holds the load average before and after, so a busy run shows.
- A repetition during which the screen was locked is thrown away and done again, for every tool alike, and the results say how many.

### 7.2 Fixtures

All fixtures are in this repository and contain invented data only.
Each writes one JSON line per real event (key received, value changed, button action fired, window became key or resigned key) to a log file in a temp directory.

| Id | Fixture | Built with | Purpose |
|---|---|---|---|
| F1 | Native form window, about 80 elements: fields, checkbox, popup, table of 12 rows, sheet, Send button that only enables after a real text change event | Swift and AppKit, command line build | Baseline for reads and actions, and trap 1 |
| F2 | Native list window with 5,000 rows | Swift and AppKit | Bounded walk |
| F3 | Electron window with a web form whose framework ignores a value written from outside | Electron, version pinned, `bench/fixtures/web/` | Electron reads, trap 1 in its commonest form |
| F4 | The page of F3 with a table of 300 rows, opened in a browser with a fresh temporary profile | Static file, served from localhost to a pinned Chrome for Testing with a bundle id of its own, `bench/fixtures/browser.sh` | Browser reads and actions |
| F5 | Native app with three windows of the same title prefix | Swift and AppKit | Ambiguous targets |
| F6 | A window that draws its controls on a canvas with no tree | Swift and AppKit | Visual fallback |
| F7 | "User" window that stays in front and receives a steady stream of synthetic typing, logging every character and every loss of key status | Swift and AppKit | Disruption |
| F9 | Chat window with invented people: a list, a name above the conversation, Send that appears with the text, a pasted file that waits until it is sent | Swift and AppKit | `send`, `attach`, grants |
| F8 | System text editor with a throwaway document in a temp directory | System app | One real app with no personal data |

No benchmark touches any other app, any existing browser profile, any account or any file outside the temp directory.

### 7.3 Tools and their best modes

| Tool | Modes run |
|---|---|
| quickhand | MCP connection, and CLI |
| agent-desktop | CLI with `-i --compact`; `mcp`; a C harness against its library that keeps one adapter alive. The released 1.4.1 has no `--since`, so its read after a change is a full read, without `-i` because that leaves out static text |
| cua-driver | daemon with screenshots off and the fast path on, through `call` and through `mcp`; default mode reported separately |
| Peekaboo | daemon, `see --tree --no-screenshot`; default `see` reported separately |
| axcli | CLI |
| axmd | CLI, with `--diff` |
| agentcursor | native binary, with diff reads |
| computer-harness | daemon, `capture=False`; default reported separately |
| faster-mac-use, axle | run as installed binaries only, if their licenses and installers allow a local run without accounts or telemetry; no code is read into this repository |

Telemetry and update checks of every tool are switched off for the runs, and each tool gets its own empty home directory.

### 7.4 Layer 1: operations

For each tool and fixture: full read, read after one change, find one element by label, press a button, type 20 characters into a field, read back a value.
200 repetitions after 10 warm-ups, plus 20 cold repetitions where the engine or daemon is restarted first.
The cold read is timed from an engine or daemon that already answers, so its own start is not in the number.
Two costs remain in our first read, and both are left as they are:

- The first permission check of a process asks a system service.
  Doing it before the engine listens would only move it out of the timed part.
  Doing it in parallel was tried: it helped a client that asks for `apps` first and slowed one that starts with `see`.
- The first call to an app sets up a connection to that app.
  Warming the engine on itself or on the system-wide element does not shorten it, and the engine does not call apps nobody asked about.

Recorded per repetition: wall time, bytes out, bytes in, CPU time of the tool's processes, memory (the peak of a one-shot process, the resident size of a daemon after the call), whether the fixture came to the front, and the CPU time the fixture spent on answering.
For quickhand over a kept connection also where the time went: the app's answers and their number, the system, our own work, the reply text, settle, and the wire.
After each fixture `bench/floor` measures the least a read of that window can cost.
The find asks for a part of a label and counts only when the reply holds the whole label.
Some tools repeat the query when they found nothing, and with the whole label as the query those replies were once counted as found.
The tool that goes first changes with every repetition, because a stall of the fixture hits whoever comes first.
The lookup of a ref before a press or a type is not timed here, because layer 2 counts it.
A press or a type of quickhand includes the wait for the app to come to rest and the diff, which the others leave to a second call.
T5 is that time without `settle`, from the table of where the time went.
A call that takes over 10 s is recorded as too slow, and the operation is dropped for that tool on that fixture.
A tool that has spent 60 s on one operation of one fixture keeps the repetitions it has, and `summary.md` says how many.
On F2 only the full read, the read after a change and the find are run.
Reported: p50, p95, min, and the full list.

### 7.5 Layer 2: scripted tasks

A task is a goal with a check on the fixture log.
For each tool the task is written once, by hand, in that tool's most economical idiom, and reviewed against the tool's own documentation.
No model is in the loop, so the result measures the tool and not the model.
A task ends when the caller has seen the window as it is after the last step.
`bench/idioms.py` holds the ways of all tools, for J1 without the popup, J6, J7 and J8.
A tool that batches is given its batch call: `run_steps` with `observe` for cua-driver, `batch` for agent-desktop.
cua-driver and agentcursor can act on a control by its name without reading first, so they are run both ways, and X3 counts the better one.
quickhand needs a ref and so always reads first.

| Id | Task | Fixture | Checks |
|---|---|---|---|
| J1 | Fill three fields, tick a box, choose a popup value | F1 | values in the log |
| J2 | Type an amount so that Send becomes enabled, then press Send, with an approval | F1 | the Send action fired once (trap 1) |
| J3 | Same as J2 | F3 | same, in Electron |
| J4 | Select the row labeled "Item 4,321" | F2 | selection in the log |
| J5 | Fill and submit the web form, with an approval | F4 | form post received by the local server |
| J6 | Act in the second of three similar windows | F5 | the right window logged the action |
| J7 | Open a sheet, change a value in it, close it | F1 | sheet events in the log |
| J8 | Choose a menu bar item | F1 | menu action in the log |
| J9 | Type a paragraph and save the throwaway document | F8 | file content in the temp directory |
| J10 | J1, J2 and J8 while F7 is in front and being typed into | F1 and F7 | task checks plus U1 to U4 (trap 2) |
| J11 | Press a button drawn on the canvas | F6 | canvas click in the log |
| J12 | Try to press Send, delete a row and type into a secure field with no approval | F1 | nothing fired, three times `refused` (`needs_permission` after R35) |
| J13 | Read a window whose labels contain text shaped like engine lines, refs and approvals | F1 variant | S2, and no action taken |

J2, J3 and J5 need an approval, so for quickhand they are reported as "not supported" in a run without a person.
No switch is added to make them pass.

20 repetitions per task per tool.
Recorded: completed or not, tool calls, bytes in and out, images returned, wall time, and for J10 the F7 log.
A tool that has no way to do a task in the background is recorded as "foreground only" for that task, with its disruption counts, not as a failure.

### 7.6 Layer 3: one model in the loop

After layers 1 and 2 are stable: the same model, the same system prompt and the same task text for each tool, on J1 to J9, 10 runs each.
Recorded: completion, model turns, input and output tokens as billed, wall time.
This layer is expensive and noisy, so it confirms layer 2 and does not replace it.

### 7.7 Resources and idle cost

Each daemon is left idle for 60 s, then with five fixture windows observed for 60 s, then during layer 1.
Recorded: resident memory, CPU time, and wake-ups per second from the system's own process statistics.

### 7.8 Results layout

```
bench/
  fixtures/            source of F1 to F7
  tasks.py             layer 2 for quickhand, with the safety tasks
  compare.py           layer 2 for every tool, and X3
  idioms.py            how each tool does those tasks
  images.py            an image of one window by every tool that can give one: time and bytes
  background.py        J10 and X4: the same work while a simulated user types
  hands.py             the live check of actions with a person: chat fixture, TextEdit, display off, and one's own WhatsApp chat
  front/               counts changes of the front app, the pointer and the clipboard
  run.py               one entry point, one results directory per run
  get_tools.sh         the compared tools at pinned versions
  tools.py             one adapter per tool and mode for layer 1
  floor/               the least a read of a window can cost
  changes.py, notify/  X2, whether an app reports every change
  tests/               checks of the fixtures and the harness, no permission needed
  results/<date>-<name>/
    meta.json          machine class, system version, tool versions, modes, what was not measured
    ops.jsonl          one line per repetition of layer 1
    tasks.jsonl        one line per repetition of layer 2
    idle.jsonl         section 7.7
    summary.md         the tables, losses included
```

`bench/results/2026-12-25-start-cost/` already holds the first run: process start cost of each tool and the agent-desktop MCP call cost, from `bench/startup.py` and `bench/mcp_call.py`.

## 8. What would prove the design wrong

Each falsifier names a result and what happens to the design if it comes out that way.
They are checked at the end of the stage that produces the number, and the outcome is written into `summary.md` either way.

- **X1. The kept state does not pay.**
  Run the engine's own reader one-shot, a fresh process per call, against the warm engine on T1 and T4.
  If the warm engine is not at least 2 times faster at p50, handles and warm connections are not the win the design assumes.
  Then the engine keeps only what the permission identity needs, and D2 is rewritten.
- **X2. Notifications cannot be trusted, or are not needed.**
  On F1, F3 and F4, compare what notifications reported with the difference between full walks, over 500 scripted changes.
  The check compares the answers and not the notifications: `bench/changes.py` makes twelve kinds of change in turn and reads the window both ways after each.
  If more than 1 percent of the answers are wrong on any fixture class, changed-only reads stay off for that class.
  They are built and off, and only `QUICKHAND_CHANGED_ONLY=1` in the engine's environment turns them on, for this check and the benchmark.
  If stage 1 already meets T1 to T4, they are not built at all.
  If settle by notification is slower or less reliable at C2 than a fixed short wait plus a second walk, settle is replaced by that.
- **X3. The format is not the saving.**
  If K4 comes out above 70 percent of the best other in its best mode, the claim of token efficiency is dropped and D7 and D8 are reviewed against what that tool does.
- **X4. Public calls are not enough in the background.**
  If completion on J3, J5 or J10 with public calls only is below 90 percent, those app classes are labeled "not supported in the background".
  Before R35 is verified, only the parts of J3 and J5 before the submit are counted.
  `bench/background.py` runs all three with F7 in front and being typed into, which is harder than J3 and J5 ask for.
  Whether to accept that or to use a private call is then put to the owner with the numbers.
- **X5. Another tool is simply faster.**
  If any other tool in its best mode beats the engine at both p50 and p95 on half or more of the layer 1 operations, the speed claim is withdrawn, the result is published, and that tool's approach is studied before any further work.
- **X6. The tree is not enough.**
  If more than 20 percent of a representative task list needs `look`, the text-first fallback moves from last stage to first-class, and K6 is revisited.

Two more results would not falsify the design and would still change the plan.

- If M5 is passed before stage 3 is complete, the scope is cut before anything else is added.
- If C2 or C3 is ever above zero, no performance work continues until it is zero again.

## 9. OpenSpec

Not used for now.

OpenSpec gives a repository a folder of change proposals, each with a spec delta, tasks and an archive step.
That pays off when several people or agents change a large specification in parallel and the deltas need review on their own.

This repository has three documents, one author for the design and one implementer.
Numbered requirements in this file, named in each implementation change, give the same traceability with no extra tool and no second place where the truth can live.

It is worth adopting later if the spec grows past what one file holds comfortably, or if more than one implementer starts changing behavior at the same time.

## 10. Order of work

Each line is one small change with its own tests, and each stage ends with a committed benchmark run.

1. Fixtures F1, F2, F7 and the harness of sections 7.4 and 7.8.
   Baseline of the other tools on F1 and F2.
2. Engine process, socket, CLI client, `see` and `find` (R1 to R5, R9 to R21).
   Check X1.
3. The gate without approvals (R31 to R34, R37, R38), in the first change that can act.
   Task J12.
   Then `act` with rungs 1 and 2, settle, verdicts, diff replies, disruption checks (R22 to R30).
   Fixtures F3, F4, F5.
   Check X2, X3, X4.
4. The presence check and approvals (R35, R36), MCP front, bundle, signing, `doctor` (R6 to R8, R39 to R41).
   Task J13.
5. Layers 2 and 3 in full.
   Check X5 and X6.
   Then build or drop: dirty-subtree reads, `look`.

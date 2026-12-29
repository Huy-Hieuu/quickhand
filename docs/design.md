# Design

Status: the engine reads and acts in the background. What needs a person is off by default, see D12.
Evidence for every choice is in `research.md`.
Numbers the design must reach, and the results that would prove it wrong, are in `spec.md`.

## The goal in one paragraph

An agent on a Mac should be able to read an app window and act in it through the accessibility tree, in the background, with a reply that is short enough to cost few tokens and complete enough that no second call is needed.
It should do so without taking the user's focus, cursor or keystrokes.
It must stop and ask before sending, deleting, buying or typing a password.
The engine must stay small enough for one person to read.

## What the research changes

Four findings shape the design more than any preference.

1. Process start is cheap, 6 to 14 ms measured.
   A long-lived process is therefore justified by what it keeps, not by what it avoids.
2. No project read updates a kept tree from notifications.
   Diffs exist, but they follow a full walk, so they save tokens and no time.
3. The token cost of the others sits mostly in default screenshots, wide tool lists and verbose formats.
   That is cheap to avoid.
4. The reading core is small.
   A reader, a formatter and a diff fit in about 200 lines of Swift.
   Size in the other projects comes from features, hosts and special cases.

## Shape

```
 agent (MCP client)        agent or human (shell)
        |                          |
  quickhand mcp              quickhand <verb>
   stdio, thin                one-shot, thin
        \                          /
         \      Unix socket       /
          +---- one request, ----+
                one reply
                    |
            quickhand serve                     one process per user
   +-----------------------------------+
   |  policy gate   (what may run)     |
   |  observer      (what changed)     |
   |  tree cache    (handles, lines)   |
   |  reader        (bounded walk)     |
   |  actor         (least disruption) |
   |  verifier      (did it happen)    |
   +-----------------------------------+
                    |
     Accessibility API, events to one process,
     screen capture only for the visual fallback
```

One binary, three roles: `serve` is the engine, `mcp` and the plain verbs are clients that forward one request and print one reply.

## Decisions

Each decision names what was chosen, why, what it costs, and what would reverse it.

### D1. Swift, one package, system frameworks only

**Chosen.** Swift, built with the Swift package manager from the command line tools, no third party dependency.

**Why.** The accessibility, event, workspace, capture and text recognition interfaces are all C or Objective-C frameworks that Swift calls directly.
The Rust projects each carry about 2,000 lines of hand-written bindings for the same calls.
The earlier trial is already Swift.
The machine used here has only the command line tools, and `swiftc` built every probe in this repository without Xcode.

**Cost.** Mac only, by construction.
That matches the goal.

**Would reverse it.** A measured cost of the Swift runtime that the targets cannot absorb.
The start cost table shows a 20 line Swift program at 27.6 ms.
The first reading blamed loading AppKit, and a later measurement shows that linking it costs under 1 ms, so the cost is in the calls.
The thin clients must not call AppKit or the Accessibility API (see D3).

### D2. One long-lived engine process

**Chosen.** `quickhand serve` runs once per user session and holds all state.

**Why.** Four things only a long-lived process can have.

- Kept element handles.
  The earlier hint: 0.3 to 1.1 ms to re-read a kept element, against 234 ms to find it again from the root.
- A run loop for observers (D6).
- One stable identity for the permission grant (D11).
- A warm connection to the target app.
  The earlier hint: 282 ms for the first read in a fresh process, 61 ms for the same read once warm.

**Cost.** A daemon to start, stop and keep healthy.
A crash loses the kept state, which the ref design (D5) must survive.

**Would reverse it.** Falsifier X1 in `spec.md`: if the same engine run one-shot is not at least twice as slow at p50 on a warm target, the kept state is not earning its complexity for speed.
The identity reason would remain, and the daemon would shrink to a permission holder.

### D3. Thin clients over a Unix socket, with both a CLI and an MCP front

**Chosen.** A socket in the user's own directory, mode 0600, with a check that the peer has the same user id.
One request line in, one reply out.
`quickhand <verb>` and `quickhand mcp` are both clients of it.
The clients call Foundation only.

**Why both.** An MCP client gets typed tools without shell quoting.
A shell-driven agent and the benchmark harness get a command that needs no client library.
Both are a few hundred lines over the same request type, so offering both costs little.

**Why not an in-process MCP server.** It would make the MCP client's host the holder of the permission and would split state between two engines when CLI and MCP are used together.
Peekaboo's three runtimes and its rules for which one owns a snapshot show where that leads.

**Cost.** One extra hop, a few milliseconds per call for the CLI because of process start.
MCP calls pay no start.
Each opens a connection of its own: that costs next to nothing, and a kept one could turn out to be dead only after a step was sent.

### D4. A read is a bounded, visible-only walk with at most two calls per node

**Chosen.**

- One `AXUIElementCopyMultipleAttributeValues` call per node for role, subrole, title, description, identifier, enabled, focused, selected, expanded, position and size.
- A second call only where the role needs it: the value of a field, a checkbox or a text, or the children of a container.
  The first plan was one call for everything.
  It would have read the value of a secure field before knowing that the field is secure, and it would have fetched 5,000 row handles before knowing that the element is a table.
  The cost of the second call is not measured yet.
- A walk covers one window, not one app.
- Children whose frame lies outside the window or outside their scroll area are not entered.
  Tables, outlines and lists are read through their visible rows.
- Every walk has a time budget and a node budget, and says so in its last line when it stopped early.
- A messaging timeout is set once for the engine, as long as the time budget of a walk (3 s).
  It was 250 ms, and a busy app that stalled for a moment made reads and finds fail that other tools simply waited out.
  Set per app it would only hold for that one element and not for its windows and controls.
  Writes will set a longer one.

**Why.** The 10.3 s full walk of a long list in the earlier hint is the worst case found anywhere in the research.
A user sees a screenful, and an agent needs about the same.
Scrolling is an action the agent can take, after which the diff shows the new rows.

**Cost.** Content that is off screen is not found by a search until the agent scrolls or asks for a deeper read of one subtree.
The reply names how many rows or children were skipped so the agent knows there is more.

**Would reverse it.** Tasks failing in the benchmark because a target was off screen and the agent could not tell.

### D5. Refs are kept handles, checked on use, with a description as the fallback

**Chosen.** A ref is a short id such as `e12`.
The engine maps it to the kept element handle plus a fingerprint: role, identifier when present, and label.
The value is not part of the fingerprint, so typing into a field does not change its ref.
The same element gets the same ref on every read while the engine lives.
A ref is never reused for another element in the same window.

On every use the engine does one cheap read of the handle.

- The handle answers and the fingerprint still matches: act.
- The handle is dead, or it now describes something else: refuse with `stale`, and include the elements that look like it as lines, each with its own ref, so the agent can choose without another call.

The first plan moved the ref to a single matching element.
That was dropped.
A walk is bounded, so a second match can sit in the part that was not read, and one match on screen does not prove there is only one.
A read that moved a ref would also hand the guess to the next action without the agent seeing it.

**Why.** Per snapshot indices force a new read before every action and can hit the wrong element.
axle's source records a Minimize pressed on the wrong window that way.
A kept handle is the cheapest correct identity the system offers.
The candidates cover handles that die when a web view rebuilds its nodes.

**Cost.** Memory for kept handles, bounded per window and dropped when the window closes.
A web view that rebuilds its nodes shows them as removed and added, which makes that diff longer.
How often that happens is measured on F3 and F4.

### D6. Notifications drive waiting first, and tree updates only if measurement supports it

**Chosen, stage 1.** One observer per observed app.
Its notifications are used for two things.

- **Settle.** After an action the engine waits until no notification arrived for a short quiet period, with a hard cap, and only then verifies and replies.
- **Nothing happened.** A wait for a change sleeps on the run loop.
  No polling, no timers, no CPU use while idle.

A read in stage 1 is still a full bounded walk, compared in the engine with the kept lines.

**Chosen, stage 2, behind a measurement.** Notifications mark subtrees dirty: a value change marks the node, a layout or row count change marks the container, created and destroyed mark the parent.
A read then walks only dirty subtrees and reuses kept lines for the rest.
A read with nothing dirty costs no call to the app at all.

Built that way, and off until X2 has been measured, with these limits:

- Only texts, pictures, rows, cells and groups are taken from the last read.
  Controls are always asked, because an app reports nothing when a button becomes enabled.
  So are lists and what a scroll area holds, because scrolling may go unreported.
- Anything added, removed or moved, and any report about an element the last read did not see, means a full walk.
- Actions are never judged by such a read, and `see --all` is always a full walk.
- The guard checks the first three reads of a window and then every tenth.
  An app that disagrees once is read in full from then on.
- The engine listens on a thread of its own, so an app never waits for it to take a message.

**Why staged.** Notification coverage is the weak point.
Native AppKit apps post them reliably.
Chromium, Electron and Catalyst apps are known to miss or flood them.
A tree that trusts a missed notification returns a wrong answer quickly, which is worse than a right answer slowly.
So stage 2 ships only with a guard: per app, the engine compares the incremental result with a full walk on a sample of reads, and an app that ever disagrees is read by full walks for the rest of its life.

**Would reverse stage 2.** Falsifier X2: if a bounded full walk already meets the latency target on the fixtures, or if the guard trips on more than one app class, stage 2 is not built.

### D7. The reply to an action is what changed

**Chosen.** `act` runs the step, waits for settle, verifies, and answers with the verdict and the diff of the window since the agent's last view.
A separate read after an action is not needed in the normal case.
Several steps can travel in one call, and the engine stops at the first step whose expectation fails.

**Why.** Round trips to the model cost far more time and tokens than any call to the app.
One reply that carries both the verdict and the change removes the read that the other tools need after each action.

**Cost.** The engine has to track what each client has seen.
It keeps one "last shown" set of lines per window per client, which is small.

### D8. A compact line format, with screen text always quoted

**Chosen.** Plain text, one element per line, no JSON on the read path.

```
e1 window "Invoice 0042"
e2 button "Back"
e3 field "Customer" ="Ada Example"
e5 field "Amount" ="" focused
e6 checkbox "Paid" =off
e7 popup "Currency" ="EUR"
e8 button "Send" disabled
e4 list "Lines" 3 of 240 rows
 e9 "Paper A4" "12" "3.10"
 e10 "Ink black" "2" "19.00"
 e11 "Stapler" "1" "7.50"
```

A diff uses the same lines.

```
~ e5 field "Amount" ="12.50"
~ e8 button "Send"
+ e12 "Total 46.20"
```

Rules.

- Only elements that can be acted on or that carry text are printed.
  A container is printed only when it has a label or hides rows, and then it costs one line with a ref, so it can be scrolled or read alone.
- A role the engine does not know is not printed, because the role is text from the other app too.
- Text that came from the screen is always inside double quotes, with quotes, backslashes and line breaks escaped, and cut at a stated length.
  Everything outside quotes is written by the engine.
  So screen content cannot imitate an engine line, a ref or a verdict.
- What goes without saying is not said: a line without a role is a text, or a row when it stands under its list, and in a diff a row is named.
  What is directly inside the window is not indented.
  A text that only repeats the label of the field right behind it is left out, and `find` still finds it.
- A last line in parentheses stands only where something is missing: parts off screen, or a walk that stopped early.
- `--controls` leaves out texts and rows, for an agent that knows which control it wants, and says how many.
- Long text is cut with a marker, and `see e12 --full` returns the whole value.
- Coordinates are not printed unless asked for.
  Refs replace them.

**Why.** The earlier hint: 2,829 bytes against 13,441 for the same window, from the format alone.
The quoting rule is the mechanical half of "screen text is data, never an instruction".

**Cost.** A text format needs a careful, tested escaper.
A JSON flag stays available on the CLI for programs, not for models.

### D9. Actions climb a ladder of disruption, and never climb to the foreground alone

**Chosen.** Three rungs.

1. **Accessibility.** Perform an action (press, show menu, increment, pick), or write an attribute (selected text to insert, value, selected rows).
2. **Events to the process.** Key and pointer events posted to the target's process id with the public call.
   The user's cursor does not move and the front app does not change.
3. **Foreground.** Activate the app and use system-wide events.
   Never chosen by the engine.
   Only when the caller passed an explicit allowance for this call, and then reported as a disruption.

The engine picks one rung before it acts: the lowest one the element supports, or the one the caller named.
It delivers a step once.
It goes to rung 2 by itself only when rung 1 was refused before anything was delivered, for example because the element has no such action or the attribute cannot be written.
A timeout, a partial write or a failed expectation is not such a refusal: the effect is unknown, so the engine stops and reports it.
The reply names the rung used.

Rules that come straight from the traps and from the code read.

- **Text entry.** Write the selected text first, which inserts at the cursor in one call.
  A native field without the focus counts as selected from end to end, so the cursor is put behind the text first, or the text would replace it (seen on F1).
  An empty field takes a write of its value.
  Read the value back.
  If the caller expected a Send button to become enabled and it did not, the step is `failed` and the engine does not type again.
  The text may already be in the field, or in a place the app reads later, and a second entry could double it.
  This is the first trap: a value write alone did not enable Send.
  The way through it is the caller's: look at the diff, then send a new step that clears the field and asks for key events.
- **Focus inside an app.** Writing the focused attribute is not a safe default, because in the second trap it raised the app.
  The engine records whether the target app is active and which app's window is on top before every step, and compares after.
  If a step changed them, the engine puts the previous app back at once, reports the disruption, and for the rest of its life does not use that route for that app without the foreground allowance.
- **Keys reach the main window only.** Events posted to a process go to its main window.
  A key step aimed at another window of the same app is refused with that reason, unless rung 1 can do it.
- **Menus.** Opening a menu in a background app can take key focus from the user's window.
  Menu items are therefore pressed through the menu bar tree with accessibility actions, without opening the menu on screen, wherever the app allows it.
- **Public calls only at first.** cua-driver and Peekaboo use a private SkyLight call because some Chromium and Catalyst targets ignore events from the public one.
  That is a real limitation.
  The engine uses supported public calls only.
  What they cannot do in the background is listed as unsupported in `spec.md`, section 3.8, and is refused or reported, not worked around.

**Would reverse "public only".** Nothing automatic.
Falsifier X4 measures how much the limit costs, and the owner decides with the numbers.

### D10. Verification is part of every action

**Chosen.** Each step that was delivered ends in one of four verdicts.

- `ok`: the expectation held, or for a step without one, the natural effect was seen (the value reads back, the checkbox flipped, a window opened).
- `no_change`: the tree was readable and no change was seen.
  That is not proof that nothing happened: the effect can be late or off screen.
  One outside the window is looked for too, and is `ok` with the words `outside this window` (R24a in `spec.md`).
- `failed`: the expectation was checked and did not hold.
  The step may still have had a partial or another effect.
- `unverified`: the engine could not observe the effect, for example in a window with no tree.

An expectation is a small predicate the caller attaches to a step: an element exists or is gone, a value equals or contains a text, an element is enabled, a window with a title appeared.
The engine evaluates it after settle.
It never treats text on screen as a verdict.
After any verdict but `ok` the engine does nothing more on its own: no retry, no other rung, no other target.
The caller reads the diff and decides.

**Why.** A bare "ok" from an action that did nothing is the main source of wasted model turns.
Three of the projects read have arrived at the same idea in different words.

### D11. One signed identity, two permissions, asked once

**Chosen.** The engine ships as a small app bundle with a fixed bundle identifier and is started through the system launcher, so macOS treats it as its own responsible process.
The grant then belongs to the engine, not to whichever terminal or agent host started a client.
The bundle is signed with one stable identity so a rebuild keeps the grant.

What is needed.

| Permission | For | When |
|---|---|---|
| Accessibility | reading trees, performing actions, posting events to a process | always |
| Screen Recording | the visual fallback only | optional |

`quickhand doctor` reports both without triggering a prompt, names the exact entry to enable, and opens the right settings pane only when asked.

**Why this matters here.** On the machine used for this research, macOS holds the terminal host responsible for every tool started from the shell.
A tool that leaves it at that works in one terminal and fails in the next.
Peekaboo's notes record that a change of signing identity made macOS treat the binary as a new client.

**The signature.** An ad hoc signature changes with every build, and the grant follows the signature.
So the build takes the name of a certificate in the keychain, and a self-signed one is enough (`signing.md`).
Two different builds signed with one untrusted self-signed certificate had the same designated requirement: the bundle id and the hash of the certificate.
That the grant survives such a rebuild in System Settings follows from it and is still to be seen on a real machine.
A Developer ID, if one is available, is the better answer and needs no design change.
Whether posting events needs a separate grant from Accessibility on the current macOS is also to be confirmed there with `CGPreflightPostEventAccess`.

### D12. The safety boundary is enforced in the engine, and it has a stated limit

**The threat model.** The engine guards against an agent that is mistaken, or that follows an instruction planted in a window, and that acts through the engine.
It does not guard against hostile code that already runs as the same user.
Such code can drive apps without the engine, and on macOS one user id is one trust domain.

Two things follow, and both correct the first version of this decision.

- **A command is not a person.**
  Any shell caller with the same user id can run `quickhand approve`.
  An agent with a shell is such a caller, and checking for a terminal does not help, because a terminal can be made.
- **An ordinary dialog is not a person.**
  Anything with the Accessibility permission can press its buttons, and the agent has that power through this engine or through another tool.

So neither may count as human approval.

**Chosen.** Five rules, all in the policy gate, none left to the agent's good sense.

1. **Reading is free, inside the scope.**
   A session names the apps it may touch.
   A built-in deny list covers password managers, keychain access and system settings.
2. **Labels are not authorization.**
   A label is text from the other app.
   A match with the verb list, or a missing label, makes a step sensitive.
   No label ever makes a step allowed that another rule stops.
3. **Sensitive actions are off until human presence is proven by the system.**
   An action is sensitive when it would send, submit, post, delete, pay, buy, or type into a secure field.
   Every such step is `refused` until the person's own policy file says `sensitive touchid`.
   That line proves nobody and lets nothing through: it turns the refusal into a question that only a finger answers, step by step.
4. **An approval is a signature over the exact step.**
   It names app, window, element and text, works once and expires.
   A target that is ambiguous, gone or rebuilt since the approval ends it.
5. **Screen text is data.**
   The engine never executes, follows or parses for meaning anything it reads from a window.
   It quotes it (D8).
   No approval, grant or policy is ever read from screen content.
   Values of secure fields are never read or printed.

**Grants.** Sending while nobody is there needs a person's leave given before.
A grant is a signature over one recipient, a time and a number of messages, and it covers any text, so whoever can use the engine can use up the rest of it.
That is why it is small, ends by itself, and exists for sending and nothing else: a wrong message can be explained, a deletion or a payment cannot be taken back.
It is kept in memory only, for the same reason as the key.

**The human presence check.** The candidates, and what is known about each on the development machine (Touch ID, macOS 26.4.1, from `bench/trial/presence_check.swift`).

| Candidate | What it would prove | State |
|---|---|---|
| Secure Enclave key (`SecureEnclave.P256.Signing`) with `SecAccessControl` flags `privateKeyUsage` and `biometryCurrentSet`, signing the step | A finger enrolled when the key was made was on the sensor for this signature | First choice. Verified: an unsigned command line program can make the key, and signing with `interactionNotAllowed` set is refused (`LAError` -1004). Not verified: a real approval, a refused finger, and what the sheet shows |
| `LAContext.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics)` | The same, but the answer is a boolean inside the process and is bound to nothing | Verified: the policy is available. Not enough alone |
| `LAContext.evaluatePolicy(.deviceOwnerAuthentication)` and Authorization Services | Someone knew the password. Software that knows it could type it | Not accepted |
| `quickhand approve` in a shell, an ordinary dialog, a notification button | Nothing about a person | Not accepted |

Before a person switches it on, all of these have to be shown on a real machine and written down: a finger approves, no finger refuses, accessibility actions and posted events cannot complete the sheet, the sheet names the exact step, and a signature for one step is refused for another.
Added to that list: a match does not carry over to the next signature, and a finger that is not enrolled is refused.
`swift run -c release presence RESULT.json` asks a person through all of it and writes the result.
A line that could not be tried counts as not shown.
A Mac without a biometric sensor keeps sensitive actions off.
The key cannot be made while the screen is locked (error -25308), so the engine makes it when an approval is asked for and not when it starts.

**The limit of the proof.** Same-user code could replace the engine.
The key pair exists only in the memory of the running engine, so there is no stored public key to replace.
The check proves a person to the engine, not to a machine that is already lost.

**Cost.** Sending and submitting need a person at the Mac for every step, and the benchmark tasks that need them are reported as not supported.
The verb list will have false positives, which cost a refusal, and false negatives, which are the real risk: a button that sends and is called "Go" is not recognised.
It is a guard rail, not a proof, and the documentation must say so.

**Why in the engine.** A rule in a prompt is a request.
A rule in the gate is a boundary for everything that goes through the engine.

### D13. The visual fallback is text first

**Chosen.** Only when the text of a window is not enough, such as a canvas, a game, a remote desktop view or an icon without a label.

- `look` captures that one window, or the part of it that an element takes, scaled down and with secret fields painted black (R43 to R47).
- It is refused while the window can be read as text and the client has not done so.

**Changed.** The first version answered with recognized text and refs such as `o3`, and gave an image only on request.
The image is built first: the agent can read it by itself, and it also shows what recognition cannot say, such as a drawing or a color.
Recognized text and acting on a position are not built.

**Why text first.** A line of text costs tens of bytes where an image costs thousands of tokens.
The research shows the token cost of the other tools is dominated by images that were not needed.

**Limits.** An image can show what the tree does not name.
A secret that an app draws by itself, without a secure field, is not recognised and not blacked out.
The public calls lead from an element to its window only by app, place and title, so two equal windows at the same place are `ambiguous`.
macOS itself may ask the person now and then whether an app may go on recording the screen, and no app can prevent that.

**Stage.** Built last.
Falsifier X6 decides how much it matters.

## What a typical exchange looks like

The agent wants to fill an amount and send an invoice in a fixture app.

```
-> see app=Fixture
<- (the window block shown in D8, 11 lines)

-> act  type e5 "12.50" expect e8 enabled then
        press e8        expect window "Sent"
<- step 1 ok
   ~ e5 field "Amount" ="12.50"
   ~ e8 button "Send"
   step 2 refused class=send
   would press button "Send" in "Invoice 0042" (Fixture), and sensitive actions are off
```

Two calls, about 700 bytes of replies, and the send stopped at the gate.
Once the presence check of D12 is verified, the reply is `needs_permission` with an id.
A person runs `quickhand approve ID` and puts a finger on the sensor, and then the same step sent again completes it.

## What is deliberately not built

Each item is something another project ships.
Leaving it out is a decision, not an oversight.

| Not built | Why |
|---|---|
| A cursor overlay or visible agent pointer | Costs code and attention, adds nothing for the agent |
| A built-in model, agent loop or planner | The engine is a tool, the agent is the caller |
| A menu bar app | `doctor` and the system's own presence sheet cover the human side |
| Recording, replay, traces as a product feature | A debug log is enough until a need is shown |
| Telemetry and self-update | Nothing leaves the machine, and updates are a package manager's job |
| Windows and Linux | The goal names one machine |
| Browser control through a debugging protocol or an extension | Web pages are reached through the browser's accessibility tree first, and falsifier X4 decides whether that is enough |
| Captcha solving, stealth, human-like pointer paths | Out of scope and at odds with the safety goal |
| A virtual display to hide windows | Background actions make it unnecessary if they work, and X4 tests that |
| A policy language | A scope, a deny list and a verb list in a small config file are readable by anyone |
| A general cache with time limits | Kept state is invalidated by notifications or by a walk, never by a clock |
| OpenSpec | See `spec.md`: three documents and numbered requirements are enough at this size |

## Stages

Each stage ends with a benchmark run committed to the repository.

1. **Read.** Engine process, socket, CLI, bounded walk, line format, refs, diff after a full walk.
   Fixture apps.
   First comparison of reads against the other tools.
2. **Act.** The gate first: scope, deny list, sensitive steps refused, the log.
   In the same change or after it: rungs 1 and 2, settle by observer, verification, several steps per call, disruption checks.
   The two traps as tests.
3. **Presence.** The human presence check of D12, then approvals, MCP front, signed bundle and `doctor`.
4. **Decide.** With the numbers in hand, build or drop: dirty-subtree reads (X2) and the visual fallback (X6), and put the cost of public calls only (X4) to the owner.

## Risks

- **Notification quality in Chromium based apps.**
  Handled by keeping stage 1 correct without it and guarding stage 2.
- **Background input on apps that ignore public events.**
  Handled by naming the unsupported cases and measuring what they cost.
- **Handles that outlive their element.**
  Handled by the check on every use and by dropping all handles of a window when it closes.
- **The verb list giving false comfort.**
  Handled by making scope and deny list the primary control and by saying plainly what the list is.
- **Scope creep.**
  The not-built table is part of the design, and adding a row back needs a measured reason.

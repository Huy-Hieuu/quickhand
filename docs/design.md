# Design

Status: the read core exists, the engine process does not yet.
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
The start cost table shows a 20 line Swift program at 27.6 ms because it loads AppKit, so the thin clients must not link AppKit (see D3).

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
The clients link Foundation only.

**Why both.** An MCP client gets typed tools without shell quoting.
A shell-driven agent and the benchmark harness get a command that needs no client library.
Both are a few hundred lines over the same request type, so offering both costs little.

**Why not an in-process MCP server.** It would make the MCP client's host the holder of the permission and would split state between two engines when CLI and MCP are used together.
Peekaboo's three runtimes and its rules for which one owns a snapshot show where that leads.

**Cost.** One extra hop, a few milliseconds per call for the CLI because of process start.
MCP calls reuse one connection and pay no start.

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
- A messaging timeout is set once per target app, short for reads and longer for writes.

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
 e4 list "Lines" 3 of 240 rows shown
  e9 row "Paper A4" "12" "3.10"
  e10 row "Ink black" "2" "19.00"
  e11 row "Stapler" "1" "7.50"
(11 elements, 237 rows not shown, 38 ms)
```

A diff uses the same lines.

```
~ e5 field "Amount" ="12.50"
~ e8 button "Send"
+ e12 text "Total 46.20"
(2 changed, 1 added, 0 removed, 12 elements, 237 rows not shown, 31 ms)
```

Rules.

- Only elements that can be acted on or that carry text are printed.
  A container is printed only when it has a label or hides rows, and then it costs one line with a ref, so it can be scrolled or read alone.
- A role the engine does not know is not printed, because the role is text from the other app too.
- Text that came from the screen is always inside double quotes, with quotes, backslashes and line breaks escaped, and cut at a stated length.
  Everything outside quotes is written by the engine.
  So screen content cannot imitate an engine line, a ref or a verdict.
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

The engine starts at the lowest rung that can do the step and moves up only when verification says the step had no effect.
The reply names the rung used.

Rules that come straight from the traps and from the code read.

- **Text entry.** Write the selected text first, which inserts at the cursor in one call.
  Read the value back.
  If the caller gave an expectation about another element, such as a Send button becoming enabled, and it does not hold, repeat the entry as key events to the process.
  This is the first trap: a value write alone did not enable Send.
- **Focus inside an app.** Writing the focused attribute is not a safe default, because in the second trap it raised the app.
  The engine records the front app and key window before every step and compares after.
  If a step changed them, the engine puts the previous app back at once, reports the disruption, and for the rest of its life does not use that route for that app without the foreground allowance.
- **Keys reach the main window only.** Events posted to a process go to its main window.
  A key step aimed at another window of the same app is refused with that reason, unless rung 1 can do it.
- **Menus.** Opening a menu in a background app can take key focus from the user's window.
  Menu items are therefore pressed through the menu bar tree with accessibility actions, without opening the menu on screen, wherever the app allows it.
- **Public calls only at first.** cua-driver and Peekaboo use a private SkyLight call because some Chromium and Catalyst targets ignore events from the public one.
  That is a real limitation.
  The engine starts without private calls and lets the benchmark decide.

**Would reverse "public only".** Falsifier X4: background completion under 90 percent on the Electron or browser fixtures with public calls.
Then a private rung is added behind a flag, loaded at run time, with the public call as fallback.

### D10. Verification is part of every action

**Chosen.** Each step ends in one of four verdicts.

- `ok`: the expectation held, or for a step without one, the natural effect was seen (the value reads back, the checkbox flipped, a window opened).
- `no_effect`: the tree was readable and nothing changed.
  The engine has already tried the next background rung.
- `failed`: the expectation was checked and did not hold.
- `unverified`: the engine could not observe the effect, for example in a window with no tree.

An expectation is a small predicate the caller attaches to a step: an element exists or is gone, a value equals or contains a text, an element is enabled, a window with a title appeared.
The engine evaluates it after settle.
It never treats text on screen as a verdict.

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

**Open point for the first implementation change.** The machine has no code signing identity.
An ad hoc signature changes with every build, and the grant follows the signature.
The default plan is a self-signed code signing certificate created once in the login keychain, which gives a stable requirement across rebuilds.
A Developer ID, if one is available, is the better answer and needs no design change.
Whether posting events needs a separate grant from Accessibility on the current macOS is also to be confirmed there with `CGPreflightPostEventAccess`.

### D12. The safety boundary is enforced in the engine

**Chosen.** Four rules, all in the policy gate, none left to the agent's good sense.

1. **Reading is free, inside the scope.**
   A session names the apps it may touch.
   A built-in deny list covers password managers, keychain access and the privacy panes of system settings, and it can only be shortened by the person at the machine.
2. **Sensitive actions need a permission step.**
   An action is sensitive when it would send, submit, post, delete, pay, buy, or type into a secure field.
   The gate decides this from facts it can check: the secure field subrole, a list of verbs matched against the label and identifier of the target, destructive menu items, and Return or Enter in a text input, which is how chat apps send.
   A sensitive step is not run.
   The reply is `needs_permission` with a one-time id and a plain description: app, window, element, and the text that would be sent.
3. **The agent cannot approve itself.**
   Approval comes through a different channel than the request: `quickhand approve <id>` typed at a terminal, a native dialog, or a grant made ahead of time by the person, limited to an app, a class of action and a duration.
   The MCP front has no approve tool.
   An approval is bound to the exact step and expires.
4. **Screen text is data.**
   The engine never executes, follows or parses for meaning anything it reads from a window.
   It quotes it (D8).
   No approval id, grant or policy is ever read from screen content.
   Values of secure fields are never read or printed.

**Cost.** The verb list will have false positives, which cost an approval, and false negatives, which are the real risk.
It is a guard rail, not a proof, and the documentation must say so.
The scope and the deny list are the stronger half.

**Why in the engine.** A rule in a prompt is a request.
A rule in the gate is a boundary, and the boundary is what the goal asks for.

### D13. The visual fallback is text first

**Chosen.** Only when a window or a region has no usable tree, such as a canvas, a game or a remote desktop view.

- `look` captures that one window, runs on-device text recognition, and returns lines of recognized text with refs such as `o3` that carry a position.
- An image is returned only when the caller asks for it, scaled down, for that window only.
- Acting on such a ref is a pointer event posted to the process at that position, verified by a second capture of the same region.

**Why.** Recognized text costs a few hundred bytes where an image costs thousands of tokens.
The research shows the token cost of the other tools is dominated by images that were not needed.

**Stage.** Built last.
Falsifier X6 decides how much it matters.

## What a typical exchange looks like

The agent wants to fill an amount and send an invoice in a fixture app.

```
-> see app=Fixture
<- (the window block shown in D8, 11 lines)

-> act  type e5 "12.50" expect e8 enabled
        press e8        expect window "Sent"
<- step 1 ok via=ax
   ~ e5 field "Amount" ="12.50"
   ~ e8 button "Send"
   step 2 needs_permission id=p7 class=send
   would press button "Send" in "Invoice 0042" (Fixture)
```

Two calls, about 700 bytes of replies, and the send stopped at the gate.
After the person approves `p7`, one more call completes it and returns the new window as a diff.

## What is deliberately not built

Each item is something another project ships.
Leaving it out is a decision, not an oversight.

| Not built | Why |
|---|---|
| A cursor overlay or visible agent pointer | Costs code and attention, adds nothing for the agent |
| A built-in model, agent loop or planner | The engine is a tool, the agent is the caller |
| A menu bar app | `doctor`, `approve` and a dialog cover the human side |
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
2. **Act.** Rungs 1 and 2, settle by observer, verification, several steps per call, disruption checks.
   The two traps as tests.
3. **Gate.** Scope, sensitive classes, approvals, MCP front, signed bundle and `doctor`.
4. **Decide.** With the numbers in hand, build or drop: dirty-subtree reads (X2), a private input rung (X4), the visual fallback (X6).

## Risks

- **Notification quality in Chromium based apps.**
  Handled by keeping stage 1 correct without it and guarding stage 2.
- **Background input on apps that ignore public events.**
  Handled by measuring first and keeping a flagged private rung as the known answer.
- **Handles that outlive their element.**
  Handled by the check on every use and by dropping all handles of a window when it closes.
- **The verb list giving false comfort.**
  Handled by making scope and deny list the primary control and by saying plainly what the list is.
- **Scope creep.**
  The not-built table is part of the design, and adding a row back needs a measured reason.

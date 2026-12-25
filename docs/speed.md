# Where the time of a read goes, and whether 3 times faster is possible

Status: reasoned from the source and from exact counts.
The timings that settle it come from the harness on a quiet machine, and none are given here.

## What a read is made of

A read asks the app about one element after another.
Each question is a round trip: a message to the app, the app's main thread wakes up and computes the answer, and a message back.
The app answers one question at a time, whoever asks.

The form fixture F1 shows 32 lines, and to find them our reader visits 85 elements.
60 of the 85 are the 12 table rows with their cells and texts.
Counted by running our reader over the same window inside the fixture's process:

| Question | Round trips |
|---|---|
| Facts of an element: role, title, state, frame, in one batched call | 85 |
| Children of a container | 39 |
| Value of a text, field or checkbox | 38 |
| Row count of the table, label of the popup, windows of the app | about 4 |
| Together | about 166 |

On top come four questions to the system that do not depend on the window: the permission and the lock, each before and after, and the list of windows.

## The lower bound

A reader of this kind has to visit every element, because an element only tells what its children are and not what they say.
So it needs at least one round trip per element, 85 here, and we make almost two.

Folding the children into the first question would save the 39.
Folding in the value as well would reach 85, and R14 forbids it: the value of a password field would be asked for before the engine knows that it is one.

`bench/floor` measures the bound on the real window: the bare round trip, everything in one call per element, the same from four threads, and our own reader next to them.
The four threads show how much of a trip is waiting for messages, which can overlap, and how much is the app computing, which cannot.

## Is 3 times faster possible on this path?

**No, not for a full read, a find, or a diff after a full read.**

cua-driver and axmd already make one batched call per element (`research.md`).
They pay the same app the same price for the same answers, so a reader that visits every element can win only on what the others do besides that: more round trips, starting a process, longer replies.
That is a real lead and not a factor of 3 over the best of them.
A faster language or less code on our side cannot change it, because our own work is not where the time is.
The harness now prints that split, so this sentence can be checked.

**Another path could do it: not asking again.**
A read that asks only for what changed makes a handful of round trips and not 166.
That is stage 2 of `design.md`, D6: notifications mark what is out of date.
It is only safe if no change goes unreported, which X2 measures, and it helps a read after a change and a find.
The first read of a window stays at the bound.

## What can be claimed honestly

Proposed, and valid only once a quiet run confirms it:

> The fastest of the tools we measured at reading a window, reading what changed, and finding an element, by the factor in the results table, with a small reply.

Not "3 times faster", for no operation, until dirty reads exist and a quiet run shows it.
Where another tool gives a shorter reply or is faster, the table says so.

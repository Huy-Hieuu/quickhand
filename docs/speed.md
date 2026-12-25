# Where the time of a read goes, and how fast it can get

Status: reasoned from the source and from exact counts.
The timings that settle it come from the harness on a quiet machine, and none are given here.

## What a read is made of

A read asks the app about one element after another.
Each question is a round trip: a message to the app, the app's main thread wakes up and computes the answer, and a message back.
The app answers one question at a time, whoever asks.

The form fixture F1 shows 32 lines, and to find them our reader visits 85 elements.
60 of the 85 are the 12 table rows with their cells and texts.
Counted by running our reader over the same window inside the fixture's process:

| Question | Each on its own | First read | Every read after it |
|---|---|---|---|
| Facts of an element: role, title, state, frame, in one batched call | 85 | 85 | 85 |
| Children of a container | 39 | 3 | 1 |
| Value of a text, field or checkbox | 38 | 38 | 4 |
| Label of the popup | 1 | 1 | 1 |
| Together | 163 | 127 | 91 |

Three more come from reading the code and not from the count: the windows of the app, their check, and the row count of the table.

The first column is how the reader worked before.
Now it remembers what it had to ask an element for, and the next read asks for that in the same call as the facts.
On a first read only rows and cells are asked for their children at once, because they always have some.
The reply is the same in all three cases, and a test compares them.

What stays on its own: the values of the four plain text fields, because a field can turn into a password field between two reads (R14), and the rows of the table, because asking for its children would bring every row and not only the visible ones.

On top come questions to the system that do not depend on the window: the permission and the lock, each before and after, and which app is meant.
The last one was by far the dearest, because it listed every window of every app and named every app.
Now an app given by its pid, or by a name that was found before, is asked for by itself.
The permission, the lock and the scope are still checked on every read.

## The lower bound

A reader of this kind has to visit every element, because an element only tells what its children are and not what they say.
So it needs at least one round trip per element, 85 here, and a repeated read is now close to that.
Fewer calls are not the same share of time saved: the app still computes the same answers, and only the messages in between are gone.
How much that is on a real window is for the harness to say.

`bench/floor` measures the bound on the real window: the bare round trip, everything in one call per element, the same from four threads, and our own reader next to them.
The four threads show how much of a trip is waiting for messages, which can overlap, and how much is the app computing, which cannot.

## Why a full read cannot be several times faster than the best other tool

This holds for a find and for a diff after a full read as well.

cua-driver and axmd already make one batched call per element (`research.md`).
They pay the same app the same price for the same answers, so a reader that visits every element can win only on what the others do besides that: starting a process, longer replies.
That can be a real lead, and it is not a multiple of the best of them.
A faster language or less code on our side cannot change it if our own work is a small part of the time.
The harness prints that split, so it can be checked.

**Another path could: not asking again.**
That is stage 2 of `design.md`, D6: notifications mark what is out of date, and only that is asked again, together with every control.
On the form window that is 25 round trips instead of 91 when nothing was reported, counted the same way as above.
It is only safe if no change goes unreported, which X2 measures, so it is built and switched off.
It helps a read after a change and a find.
The first read of a window stays at the bound.

## What can be claimed honestly

Proposed, and valid only once a quiet run confirms it:

> The fastest of the tools we measured at reading a window, reading what changed, and finding an element, by the factor in the results table, with a small reply.

No target factor is named for a read (R42).
Where another tool gives a shorter reply or is faster, the table says so.

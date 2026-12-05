# Overlap credit that allows for computers' clocks being off

Owner's words: "handle this pls add a doc for it. so that i can continue later"; "ideally we should
consider the system/cloudflare server time". Status: plan, not built. The plan review against the
learnings is still to do.

**Decision: the Cloudflare server's clock is the one clock.** Every stored time is on it, so computers
are compared on the same clock, whatever each computer's own clock says.

## The problem
When two computers overlap, the minute goes to the one with the later input time (`merge.ts` `winner`).
Each computer stamps its pieces with its own wall clock. If the Mac runs 2 minutes fast, its input looks
2 minutes newer than it is: it wins overlaps it should lose, and its pieces sit 2 minutes off on the
day's timeline. Totals for the day are unchanged. Only who gets the overlap, and where pieces sit, move.

Today the server works out each upload's offset (`clock_offset_ms = time received − device_wall_at_send`,
`user-account.ts` `applyUpload`), stores it on the piece and the computer, and refuses the upload when it
is over 15 min (`MAX_CLOCK_OFFSET_MS`). Nothing else uses it.

## Step 1: measure first (may end the work)
Read `device.clock_offset_ms` and the spread of `interval.clock_offset_ms` per computer on the live account.
Computers that sync time (the default on Mac and GNOME) are usually within a second. If every computer
is within a few seconds, a fix changes nothing you can see: write that into `docs/README.md` (Merge)
and delete this plan.

## Step 2: the change, if offsets are large enough to matter
1. **Upload** (`applyUpload`): store each new piece on the server's clock: `start_ms`, `end_ms` and the
   kept input time each get `+ clock_offset_ms`. `start_wall_ms` and the day it belongs to follow.
   Duplicate check: compare against stored times after the shift.
2. **Merge, history, day page, cleanup:** no change. They read stored times, which are now on one clock.
3. **Small offsets are left alone:** the measured offset includes the upload's travel time (a fraction of a
   second, varying). Shifting by it would leave tiny gaps and overlaps between one computer's own pieces.
   Only shift when the offset is over a few seconds (the number is Added by me, below).
4. **Old rows:** raw pieces (today, yesterday) still hold `clock_offset_ms`, so they can be shifted by
   re-running the same step and rebuilding those days. Days already cleaned into runs no longer have it
   (the cleanup drops it), so they stay as they were. Decide: accept that, or shift runs by the computer's
   current offset (a guess for the past). Ask the owner before touching stored rows.

## Checks
- Unit: two computers overlapping, one 2 min fast: before the fix the fast one wins, after it the one
  with the truly later input wins.
- API test: an upload whose `device_wall_at_send` is 2 min ahead lands shifted; an offset under the
  threshold lands unshifted; resending the batch is still a no-op.
- Live: the day page of a day where two computers overlap looks right.

## Added by me
- Measure the live offsets first, and stop if they are all small.
- Shift only when the offset is over 5 s.
- Days already cleaned stay as they are.

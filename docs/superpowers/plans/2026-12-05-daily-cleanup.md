# Daily cleanup of recorded activity, and uploading only what is used

Owner's words: "do we still upload the same amount of data or a downsampled relevant version"; "ideally we
should do daily cleanup to reduce the blocks so that storage and query is reduced if we look at history";
"do this along this change" (the change: send and keep only the latest input time per piece).

## Facts this rests on (from the code and this computer's data)
- A piece (`interval` row) is one stretch in one app, at most 305 s (`MAX_DURATION_MS`). This computer: 114 pieces
  a day, ~2¼ min each, 46 KB, of which 37 KB is `input_marks_json` (a mark every 20 s).
- The server uses marks only through `latestInputMs` (the latest `input_ms`), and only in `creditFor`, where it
  decides which computer wins an overlap (`merge.ts` `winner`).
- History's list reads `rollup_day` (one row a day). Opening one day (`dayDetail`) and rebuilding a day
  (`rebuildDay`) read the raw pieces through `creditFor`. The day page shows per-computer raw time
  (`rawMs`, the overlap line in `public/js/day.js`), so per-computer raw time must survive the cleanup.

## Parts

1. **The app sends only the latest input time.** `macos/Sources/WorkholicApp/AppModel.swift` `upload`: send the
   one mark with the largest `input_ms` (an empty list stays empty). Local rows unchanged. Asked: "a downsampled
   relevant version".
2. **The server keeps only the latest input time** of a new piece: `input_marks_json` stores the one mark with
   the largest `input_ms`, whatever the app sent (older apps send the full list). Validation is unchanged.
3. **Daily cleanup.** New table `interval_run (device_id, app_key, start_ms, end_ms, input_ms)`, index on
   `start_ms`. A run is pieces of one computer and one app that touch or overlap, joined, with the latest input
   time. After each upload, the oldest raw day before yesterday (in the account's timezone) is cleaned, up to 7
   days per upload, until none is left (the first uploads after release work through the history):
   - take that day's raw pieces and runs (by start inside the day), join them per computer and app;
   - check: `creditDay` over the span they cover, with every other row that overlaps it, gives the same result
     (deep-equal `DayCredit`) before and after. If not, each piece becomes its own run, unjoined, which gives
     the same result by construction;
   - in one transaction: delete those raw pieces and old runs, insert the new runs. `rollup_day` is unchanged
     because the result is the same.
   A late upload for a cleaned day lands as raw pieces, the day is rebuilt as today, and the next cleanup folds
   them in. A piece sent twice after cleanup is counted once (one computer's own overlap counts once).
4. **Readers.** `creditFor` reads raw pieces as now plus runs with
   `start_ms > windowStart - RUN_REACH_MS AND start_ms < windowEnd AND end_ms > windowStart`, where a run
   starts and its pieces start inside one day, so it ends within 25 h + 305 s of its start
   (`RUN_REACH_MS = 25 h + MAX_DURATION_MS`). Every other reader and writer of `interval` (first/last day, the
   duplicate check, account or device deletion) is listed and given runs where it needs them.

## What changes for the owner
Nothing on screen. Totals, the day's timeline, per-app and per-computer times are the same, by the check in
part 3. Stored: no input lists (about 80% of the bytes), and somewhat fewer rows.

Dry run on this computer's real pieces: 114 pieces → 95 rows, 26 → 25; every day's result the same. Most
pieces end at a switch to another app (75 of 139 boundaries), and only touching pieces of the same app
join, so rows drop by about a sixth, not a third.

## Lost on purpose (the owner asked for the cleanup)
For days before yesterday: each piece's id, upload batch, app display name, clock offset and boot id, and the
input times other than the latest. None is read by anything today. There is no way back once a day is cleaned.

## Checks
- Unit (`test/merge.test.ts` or a new file): random pieces on 1–3 computers, cleaned, give a deep-equal
  `creditDay`; one computer's touching same-app pieces become one run; a crafted overlap where joining would
  change the winner falls back to unjoined runs. Seen failing first.
- `test/api.integration.mjs`: upload pieces dated three days ago on two computers, read that day's detail, upload
  again (cleanup runs), read it again: identical; a duplicate re-upload of a cleaned piece leaves it identical.
- After release: the owner's History and an old day's detail look the same; compare one old day's detail
  before and after the first cleanup.

## Review against the learnings
- data "A change to a stored table checks every reader, writer, fixture and constraint": part 4 lists them;
  `interval` keeps its schema, the new table is additive.
- live-systems "Delete what is dead; keep stored data": the owner asked to clean the stored pieces; what is lost
  is listed above for him to see before it runs.
- live-systems "Risky data changes: reversible, checked after each": not reversible; made safe by the
  same-result check per day, and checked after release on one old day.
- performance "A query reads about what it returns": the run query reads at most one extra day of runs (about
  30 rows); the cleanup's oldest-day lookup reads one row through the `start_wall_ms` index.
- performance "A fix is worth what his own use gains": History's list already reads one row a day; the gain is
  opening a day, rebuilding a day after each upload, and storage.

## Added by me
- Days before yesterday are cleaned; today and yesterday stay raw (late uploads, clocks behind).
- Up to 7 days per upload, so the first pass over the history is spread over uploads.

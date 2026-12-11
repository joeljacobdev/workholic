# Workholic: map of features and decisions

Workholic measures one person's attention time across their computers and holds it to a daily limit.
Three parts:

- **The app** (`macos/`): one Swift package that builds for the Mac (`Workholic`) and for Linux GNOME
  (`WorkholicLinux`). Shared rules are in `WorkholicCore` (no UI, unit tested), shared app logic in
  `WorkholicApp`. On Linux a GNOME Shell extension (`linux/extension/`) draws the screens.
- **The server** (`worker/src`): one Cloudflare Worker (`index.ts`) and one SQLite Durable Object per user
  (`user-account.ts`), plus a `Directory` object for usernames and passwords (`directory.ts`).
- **The site** (`worker/public`): one web page used in a browser, on the phone, and inside the Mac app.

Plus an operator CLI (`cli/workholic.mjs`).

## Capture on the Mac

Every 20 s the app samples idle time, the frontmost app, whether this session is on the console and
whether the display is awake (`Sampler.swift`). A sample counts as attention only if all hold and input
is under the idle threshold (`attending` in `CaptureLogic.swift`).

- Idle threshold 120 s, stored per account (`user.idle_threshold_ms`). A change applies to new samples only.
- The login window and screen saver never count (`deniedBundleIds`). A missing or odd bundle id is
  recorded as `unattributed`, never guessed.
- Time behind a break, pause or plan cover is not attention; the open piece is sealed when a cover appears.
- Only real input counts. Playing audio or video does not keep time counting: nothing on macOS or Linux
  says reliably that a picture is being watched.
- Idle comes from `CGEventSource` (no Accessibility permission needed).

## Capture on Linux (GNOME)

Same rules, same code. The app asks the GNOME Shell extension over D-Bus (`State()`, called every 20 s)
for idle time, lock, display on and the focused app (`LinuxSystem.swift`, `ShellBus.swift`).

- Without the extension nothing is known, so nothing counts: Wayland gives an ordinary program no
  focused-app or idle reading.
- The extension holds no rules: it reports state, draws what the app tells it (covers, dialogs,
  top-bar menu) and reports button presses. If the app stops calling for 90 s it takes its screens down.
- Calls: a running ALSA capture device or a process holding `/dev/video*`. Password: `unix_chkpwd`.
  Stay awake: `gnome-session-inhibit` (GNOME ignores systemd's idle hold). Shut down: `systemctl poweroff`.
  Sleep and wake: logind `PrepareForSleep`. No backlight dimming: the cover is already dark.
- Dashboard, breaks and settings open the web page in the default browser.

## Pieces: the local log and upload

Attention is stored as pieces: one stretch in one app on one computer (`LocalStore.swift`, local SQLite
`capture.db`, WAL, `synchronous=FULL`).

- **A piece lasts at most 300 s** (seal time); the server rejects more than 305 s (`MAX_DURATION_MS`).
  Short pieces bound what a crash can lose and keep the merge's input small.
- A piece grows by the sleep-excluding uptime clock, never by wall-clock difference, so a clock change
  cannot invent time. A gap over 20 s + 5 s slack, sleep, or a wall/uptime mismatch over 5 s ends it.
- **A hole is never backfilled.** Sleep, crash, lock, display off, idle, or the app not running are simply
  not recorded. At launch an unsealed piece is closed at what was saved.
- Switching apps closes the piece and starts the next where it ended, so time between samples goes to
  the app that was left.
- Each piece keeps its input times locally; **the upload sends only the latest one**, the only value the
  server uses.
- Upload every 5 min, up to 200 pieces per batch (`AppModel.upload`). A batch has an id; resending the same
  bytes is a no-op, different bytes under the same id are refused. Pieces already stored are skipped.
- A computer whose clock is more than 15 min off the server's is refused (`MAX_CLOCK_OFFSET_MS`), and
  the pieces of that batch are dropped locally, never sent later: their times cannot be trusted.

## Merge: credit across computers

The server alone merges (`merge.ts` `creditDay`). A day's credited time is the union of every computer's
pieces, so two computers at once never count double.

- **An overlap goes to the piece with the latest real input**, not to the one that started earlier and
  not to a fixed computer order: you looked back at a laptop that never went idle, so it should win
  from that moment. An exact tie goes to the larger device id.
- Times are each computer's own clock; the server's clock is not applied yet, so a computer whose clock
  is fast wins overlaps it should lose. Planned in `docs/plans/clock-differences.md`.
- One computer's own overlapping pieces count once.
- Per-computer raw time (before credit) is kept too; the day page shows it.
- After each upload every day the new pieces touch is rebuilt from all computers' stored rows into
  `rollup_day` (one row per day). **Totals are rebuilt, never adjusted by a difference**, so a late or
  repeated upload cannot drift them.
- Days are civil days in the account's timezone (`day.ts`). Changing the timezone rebuilds stored days.

## Daily cleanup of old days

After each upload the server folds old days into runs (`cleanOldDays` in `user-account.ts`, `cleanDay`
and `joinRuns` in `merge.ts`, table `interval_run`).

- **Today and yesterday stay raw**: late uploads and clocks running behind still land there.
- A run is one computer's touching or overlapping pieces of one app, joined, with the latest input time.
- **A day is folded only if its result is identical** (the whole credit, deep-equal) with the joined runs;
  otherwise each piece becomes its own run. So totals, timeline, per-app and per-computer times never change.
- Up to 7 days per upload, oldest first, so the first pass over a long history is spread out.
- A late upload into a folded day lands as raw pieces and is folded in on the next pass.
- Readers see raw pieces and runs together (`rowsOverlapping`). A run reaches at most 25 h + 305 s past
  its start, which bounds the query.
- **Lost on purpose for days before yesterday:** each piece's id, upload batch, app display name, clock
  offset and boot id, and every input time but the latest. Nothing reads them; there is no way back.

## History and the day page

- History (`public/js/history.js`) shows the last 14 days from `rollup_day`: one row per day, no raw reads.
- The day page (`public/js/day.js`, `GET /v1/days/{day}`) reads that day's pieces and runs and shows the
  credited timeline, per-app and per-computer time, and each computer's raw time next to its credit.
- Today is the same page.

## Daily limit

- One limit for the account, across all computers (`ceiling.ts`, table `budget_version`).
- **A limit change is a new version, never an edit**: it holds from now, including the rest of today;
  a finished day keeps the limit it ended with.
- The limit is a maximum, not a target. The app counts today as the larger of the server's last merge
  and its own local count, so it is not behind between uploads.

## Breaks and pause

Rules in `WorkholicCore/Reminder.swift` and `ScheduledBreaks.swift`; settings in `worker/src/breaks.ts`
and `public/js/breaks.js`.

- **There is no "start a session" button.** A session is the looking between breaks; one you must
  remember to start measures nothing on the days you forget.
- Kinds: every few minutes of looking (default every 15 min, 5 min break); past the daily limit (as it is
  crossed, then every N minutes, replacing the every-few-minutes break, and on even with breaks off);
  at a set clock time; by hand from the menu.
- Stepping away 5 min, the screen turning off, or sleep resets the count. A call (microphone or camera in
  use) holds every break until it ends.
- "5 more minutes" on every automatic kind; a hand-started break has only Skip.
- **Breaks are per computer, the day is per account**: a break on one computer does not stop another,
  and time there counts.
- Break screen (Mac, `BreakOverlay.swift`): black, stays on, display kept awake. Countdown and buttons fade
  after a few seconds (a countdown to watch defeats the purpose) and return for the last 3 minutes and on
  any input. The backlight dims while faded (`Backlight.swift`, the private DisplayServices behind the
  brightness keys; built-in and Apple displays only); the level is saved so a crash mid-break is undone.
  App switching, the Dock and Hide are blocked; Esc skips. Covers rebuild themselves on display or desktop
  changes, and the screen dims only while every display really shows a cover.
- **Pause**: keeps the computer awake while something runs (an agent), counts nothing, covers the screen.
  "Lock the Pause screen with this Mac's password" makes unpausing ask for the password in a field on the
  cover itself, checked with OpenDirectory. **Not the system password prompt**: it is another app's
  window and lets other apps come forward. The cost is no Touch ID. **Not the macOS lock screen**: it
  cannot show the cover and brings its own sleep timers. The lock only guards the keyboard; whoever can
  end the app another way (SSH) gets past it.
- **Pause buttons wait** (each Mac's setting, 30 s unless changed, 0–3600): Unpause and "Unpause for 5
  minutes" are greyed with the seconds left ("Unpause in 25 s") each time the Pause screen goes up, so there
  is a moment to stop and think. Only Pause, not the plan's cover or breaks; not on Linux yet.

## Your day: time blocks

One plan for all computers (`worker/src/plan.ts`, table `day_plan`; rules in
`WorkholicCore/AccountPlan.swift`; page `public/js/plan.js`).

- Time blocks are set for chosen dates (at most 12 blocks a date, 60 dates). A block is `[start, end]` in
  minutes past local midnight on each computer's own clock.
- **Each date stores what its blocks mean**: time off (the default) or time to work. The switch only
  decides what a new date gets, so flipping it changes no saved date.
- Time off: the day follows the daily limit, and inside a block the screen is covered. Work: only the
  blocks count, and outside them the screen is covered. A day without blocks follows the limit.
- Or "leave it alone" instead of covering. The cover is the pause screen with other words; "15 more
  minutes" needs no password; "Unlock" asks for the password and lasts until the block ends (time off)
  or the next block starts (work).
- Nothing is stored until Save. A save that would cover screens or shut computers down within the hour
  asks first.
- Older Macs that do not ask for time-off dates get work blocks worked out from them.

### Day editor (`public/js/day-editor.js`, rules in `public/js/block-edit.js`)

The whole day on one column; drag free time to make a block, drag a block to move it, grab near an edge
(from inside or just outside) to resize, tap to select; mouse and touch behave the same. Times snap to
15 minutes and can be set exactly from a list. Block rules are pure functions so tests run them in Node.

## Scheduled shutdown and shutdown from the web

Rules in `WorkholicCore/ScheduledShutdown.swift`, app side in `AppModel.checkScheduledShutdown`.

- One choice for every computer, or each its own: off, at a set time, or at the plan's end (past the limit
  plus a wait of 0–720 min; on a date of work, when its last block ends).
- **A date can carry its own shutdown time** (`shutdown_at` on the date, a red line in the day editor:
  Add shutdown, drag it, tap it for its exact time or Remove). That day every computer shuts down then,
  with its own script, in place of its usual shutdown. A date may hold only a shutdown, no blocks.
  Apps send `plan_dates=shutdown`; older ones do not get dates that have only a shutdown, as they
  would refuse the whole plan.
- An optional script name: the computer runs that script from its own commands folder (through the login shell, zsh on a Mac,
  30 s limit) and waits for the time it prints (`HH:MM` or ISO 8601 with a zone); the later time wins.
  **Only a name is stored, never code**: the account cannot send a computer something to run.
- **Never by surprise**: anything unclear (bad plan, failed script, unknown total) means no shutdown;
  it fires only if the app saw it "not yet due" earlier that day, so starting a computer late does not
  shut it down; a call holds it; a 60 s warning comes first; once warned the day is done.
- **The warning on a Mac is a black cover** (`ShutdownWarning.swift`, the pause screen with other words)
  on every display, above the break and pause covers: "Shutting down", the seconds left, Shut Down Now,
  and Keep working, which asks for the Mac password in the cover (a Mac with no password record does not
  ask). App switching, Force Quit, Hide, Quit and logging out are blocked while it is up; the screen is not
  dimmed. A break on the screen ends; the pause and plan covers step aside and come back on Keep working.
  Linux still shows its dialog with Cancel.
- Shut down now (`public/js/devices.js`, `worker/src/shutdown.ts`): one or several computers, all or none.
  The order waits on the server until the computer picks it up. **Only a login session can ask or
  cancel**, never a device token, so a token taken from one computer cannot shut down another. The
  computer acknowledges first and the server says go only once, so a restart cannot shut it down twice.
- Mac shuts down with the "shut down" Apple Event to loginwindow (the Apple menu's Shut Down without the
  dialog): apps with unsaved work can still stop it, and no admin rights are needed.

## Settings sync

- Break settings, the limit and the day plan live in the account; **the latest save wins**, nothing is merged.
- The page refetches the open tab every minute while visible (`SYNC_MS` in `core.js`).
- A computer gets settings with its order check (`GET /v1/devices/{id}/commands`): every minute when nobody
  is at it, every 5 min while someone is, and at once (at most every 15 s) when its menu or window opens
  or it wakes. The plan and break list are sent only when changed. The computer keeps the last plan it
  heard, the last daily limit and today's merged total, so it works offline and through a restart.
- **Logged out, the computer works on its own.** Log Out keeps the plan and limit, with this computer's own
  shutdown as the one for all; only other devices' time for today goes. On a Mac, Settings… then opens a
  window on the Mac (`LocalSettings.swift`): daily limit, shutdown (off, at a time, at the plan's end, with
  a script), Pause lock, Pause buttons wait, open at login, and Break settings…; nothing is stored until
  Save. The dashboard still asks for a login. Logging in fetches the account's plan, which replaces it.
- **No account needed**: the login box offers "Use on This Mac Only" ("This Computer" on Linux), which
  stays logged out and opens the Mac's own Settings. That choice, or Log Out, stops Linux asking to log in
  at every launch (`usesHereOnly`); logging in clears it.
- A computer marks itself seen at most every 5 min (`SEEN_EVERY_MS`), so the minute check is not a write
  each minute; the Devices page says "on now" within 7 min of that.

## Accounts, devices and login

- No signup: users are created with the CLI only. Passwords are PBKDF2-hashed in the `Directory` object;
  login is rate-limited (10 a minute).
- A web session lasts 30 days from last use, renewed at most once a day so a busy client does not write
  on every request.
- A computer enrolls with a login session and gets its own device token (stored hashed); uploads and order
  checks use it. Only computers (`macos`, `linux`) can enroll or upload (`isComputer`).
- On a computer the tokens are in a file readable only by the user, **not the keychain**: ad-hoc builds
  change signature on every rebuild and the keychain would then ask for the password.
- After a deploy each Durable Object restarts itself on first contact if it runs older code (`fresh.ts`):
  the computers ask every few minutes, so an object would otherwise stay on old code for days.

## The site and the phone

- One page serves the browser, the phone (Add to Home Screen) and the Mac app's window (`AppWindow.swift`,
  a WebKit view signed in with the Mac's session, with a "This Mac" panel only there), so the three
  cannot drift apart.
- **The phone is a viewer only; phone usage is absent.** iOS gives an app no way to read other apps'
  use, and a Home Screen web app cannot see beyond its own page.

## CLI

`npm run user -- create-user | set-limit | set-timezone | set-password` (`cli/workholic.mjs`) calls the
admin endpoints with the bootstrap token from the git-ignored `.env`. Passwords come from
`WORKHOLIC_PASSWORD`, never a flag, so they stay out of shell history. Setting a password signs out
every session.

## Build, install, release

- `make install`: on a Mac builds `Workholic.app` (ad-hoc signed, `macos/scripts/build-app.sh`) into
  `~/Applications` and opens it; on Linux builds `WorkholicLinux` with swiftly's Swift into
  `~/.local/bin/workholic`, installs and enables the GNOME extension and the systemd user service
  (`linux/workholic.service`). GNOME loads a new extension only at the next login.
- Every commit bumps `version.txt` (`.githooks/pre-commit`, turned on by `make hooks`); builds only read it,
  so the same commit always builds the same version.
- The server deploys with wrangler (`worker/`); the domain is managed outside this repo.
- Tests: `npm test` (worker unit and API tests), `swift test` in `macos/` (core rules).

## Rejected or not built

- **Crediting an overlap by who started first, or by a fixed computer order**: wrong as soon as you look
  back at the other screen.
- **Adding computers' times together**: totals could exceed clock time.
- **One row per 20 s sample**: storage grows many times over for no use; pieces are enough.
- **An iOS or Screen Time collector, or reading the phone's battery log**: not available to an app.
- **Counting audio or video playback**: no reliable "being watched" signal on macOS or Linux.
- **A browser extension for per-site time**: the browser counts as one app.
- **App buckets with their own limits**: one overall limit only.
- **A "start a session" button and an "after a session" break**: see Breaks.
- **The system password prompt or the macOS lock screen for the locked pause**: see Breaks and pause.
- **D1, KV, R2 or Cloudflare Access**: one Durable Object per user does the merge in one place; Access
  cannot be completed by a sleeping laptop.

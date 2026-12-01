# Time-off blocks, and Workholic on Linux

**Date:** 2026-11-30
**Asked for (owner's words):**
- "can you setup to run on linux and have this feature"
- "instead of planning the blocks we will be working can be plan the block which we will not work"
- "maybe keep this as a toggle in the setting but keep this as the default mode"
- "see how much can be reusable rather than building separate, less code is good"
- Answers to questions: Linux does **everything the Mac does**; the cover on GNOME Wayland is a **GNOME
  Shell extension**; build by **sharing the Swift code**; saved plans are **converted to time off**.

This PC: Ubuntu, GNOME Shell 50.1 on Wayland, no Swift yet, no sudo without a password.

---

## Part A: time-off blocks (server, web, Mac rules)

### A1. The plan gains what blocks mean
- **Changes:** `worker/src/plan.ts` `DayPlan` gets `blocks_are: "off" | "work"`. `DEFAULT_PLAN.blocks_are = "off"`.
  `readDayPlan` requires it to be one of the two (a plan without it is only read through the migration).
  `MAX_BLOCKS` goes from 8 to 12, because n work blocks become up to n+1 off blocks (server, web, Mac core).
- **Who asked:** "plan the block which we will not work", "toggle in the setting… default mode".
- **Rules in "off" (the owner's request; the details are mine, see Added by me):**
  - Every day follows the daily limit, block date or not (the limit, its wind-down reminder and the
    "after the limit" shutdown all hold every day).
  - During a time-off block, with "Cover the screen", the screen is covered. Outside blocks it is not.
  - "15 more minutes" works as now. "Unlock with password" unlocks until the current block ends.
  - Shutdown "plan_end" means after the limit plus its wait, every day.
- **Rules in "work":** unchanged.
- **Reads/writes:** the `day_plan` row's `plan_json`.

### A2. One-time conversion of the stored plan
- **Changes:** `migrateDayPlan` (already the one-time step run at account load in `user-account.ts`, which keeps
  the old JSON in `plan_json_before`) also converts a plan with no `blocks_are`: each date's work blocks are
  replaced by the gaps between them over 00:00–24:00, and `blocks_are` becomes "off". A date whose gaps are
  empty (worked all day) is dropped. The screen covers at exactly the same minutes as before; the day's budget
  becomes the daily limit instead of the total of the blocks.
- **Who asked:** the owner chose "Convert to time off".
- **Old rows touched:** the single `day_plan` row per account, re-written by the same migration that wrote the
  last shape change, with the previous JSON kept in `plan_json_before`. No read path re-interprets it.

### A3. Macs not yet updated
- **Changes:** `GET /v1/devices/:id/commands` takes `?plan_kinds=off`. A client that does not send it gets the
  plan with `dates` converted back to work blocks (the gaps of the off blocks) and no `blocks_are`; a
  converted date with more than 8 blocks makes the old Mac treat the plan as none (its own check), which is
  "limit only, no cover": safe.
- **Who asked:** existing code (`legacyShutdown` already does this for older Macs).
- **Reads:** the stored plan; writes nothing.

### A4. The web page
- **Changes:** `index.html` + `plan.js`: under "Time blocks", a switch row **"Blocks are time off"** (on by
  default). With it on: the row "Outside the blocks" reads **"During time off"**, the note under the limit reads
  "Every day follows the daily limit.", the day editor's empty text reads "No time off. This day follows the daily
  limit.", the warning "It is outside your blocks now…" reads "It is time off now, so your computers cover their
  screens…", the shutdown choice "After the blocks or the limit" reads "After the limit". `day.js`: today's total
  is measured against the limit in "off". `coversNow`, `shutdownMinute` follow A1.
  Turning the switch over does not rewrite the dates (they keep their times, their meaning flips).
- **Who asked:** "keep this as a toggle in the setting".
- **What reaches the screen:** the one switch and the re-worded labels above.

### A5. The word "Mac" on the page
- **Changes:** every user-visible "Mac/Macs" in `index.html` and `worker/public/js/*.js` that means "any of my
  computers" becomes "computer/computers" ("Shut down computers", "Counted across all your computers together").
  "This Mac" (the section only the Mac app shows) stays. The script folder note names both folders.
- **Who asked:** follows from "run on linux": a Linux PC shows in the same lists and schedules.

### A6. The server accepts Linux computers
- **Changes:** `enrollDevice`, the collector check in `user-account.ts` and `shutdown.ts` accept
  `platform` "linux" as well as "macos".
- **Reads/writes:** `device.platform` for new rows only.

## Part B: one Swift codebase for Mac and Linux

### B1. Split the package
- **Changes:** `macos/` is the Swift package for both (folder name kept, so `make install` and scripts stay).
  - `WorkholicCore` (exists, Foundation only): gains the "off" rules from A1 (`limitApplies`, `plannerCovers`,
    `unlockPass`, `planShutdownRule`, cover text helpers), with tests.
  - **New `WorkholicApp`** (shared): `AppModel`, `ApiClient`, `ApiOrigin`, `LocalStore`, `PlanStore`, `TokenStore`,
    `BreakPlan`, `runShutdownCommand`, the cover `Face`. `AppModel` stops naming AppKit: it talks to a `Platform`
    value holding the pieces below as protocols. Paths: `applicationSupportDirectory` is `~/.local/share` on Linux.
  - `Workholic` (macOS executable): today's AppKit classes, unchanged inside, each conforming to its protocol
    by a small extension; `main.swift` builds the Mac `Platform`.
  - **New `WorkholicLinux`** (Linux executable): the GNOME pieces (B2). `Package.swift` adds it and a `CSQLite`
    system library only `#if os(Linux)`; the Mac targets only `#if os(macOS)`.
- **Protocols (what `AppModel` uses today):** sample the machine; call in progress; check the login password;
  hold/release "stay awake"; shut down the system; dim/restore; the pause/plan cover; the break cover; the
  shutdown warning; the login prompt; the app window (open the dashboard); the breaks editor; sleep/wake events;
  open at login.
- **Who asked:** "see how much can be reusable… less code is good"; the owner chose sharing the Swift code.

### B2. The Linux pieces
| Piece | Linux way |
|---|---|
| Idle time, lock, display asleep, frontmost app | Asked from the GNOME Shell extension over D-Bus (it runs inside the shell and sees all four). |
| Call in progress | Microphone: an ALSA capture device RUNNING in `/proc/asound`. Camera: a process holding `/dev/video*`. |
| Password | `/usr/sbin/unix_chkpwd` with the password on stdin (the system helper for checking one's own password). |
| Stay awake | `systemd-inhibit --what=idle:sleep` held while paused or on a break. |
| Shut down | `systemctl poweroff`. |
| Dim | Skipped on Linux: the extension's cover is fully dark already. |
| Covers, break screen, shutdown warning, login prompt | Drawn by the extension from a small description the app sends (title, lines, fields, buttons, countdown); pressed buttons come back as a D-Bus signal. |
| Menu | The extension's top-bar menu shows the app's menu lines and items (Dashboard, Breaks, Settings, Log in/out, Lock Pause with password, Quit). |
| Dashboard, Breaks, Settings | Open the web page in the default browser (`xdg-open`), which already edits breaks and settings. |
| Sleep/wake | logind `PrepareForSleep` via `gdbus monitor`. |
| Open at login | A systemd user service, installed by `make install-linux`. |

D-Bus is spoken through the `gdbus` command (no new libraries).

### B3. The GNOME Shell extension
- **Changes:** new `linux/extension/` (`metadata.json`, `extension.js`, `stylesheet.css`), GNOME 50.
  Exposes `tech.joeljacob.Workholic.Shell` on the session bus: `State()`, `Show(json)`, `Hide(id)`,
  `SetMenu(json)`, signal `Pressed(id, button, fields)`. Draws a full-screen modal cover on every monitor
  (`Main.pushModal`, so keys go only to it) for the pause, plan and break covers.
- It holds no rules: what to show and when comes from the shared `AppModel`.

### B4. Build and install
- `Makefile`: `make install` (the existing command) on Linux builds `WorkholicLinux`, copies it to `~/.local/bin/workholic`, installs the
  extension into `~/.local/share/gnome-shell/extensions/` and enables it, installs and starts
  `~/.config/systemd/user/workholic.service`. Swift is installed with swiftly into the home folder (no sudo).
- The extension is only loaded by GNOME after the owner logs out and back in (Wayland cannot restart the shell).

## Part C: each date keeps what its blocks mean (added 2026-12-01)
- **Who asked:** "ideally the block should itself store - what the prev block are - time off or time on in case we
  swithc the setting we dont want to loose the data"; the owner chose "Per date" (each date stores it; the switch
  decides what new dates get; one date never mixes both).
- **Changes, server (`worker/src/plan.ts`):** a date is `{day, blocks_are, blocks}`. `readDates` requires
  `blocks_are` "off" or "work" on every date. The plan's own `blocks_are` stays: it is the switch, the kind a new
  date gets. Rules read the date's own kind: `legacyShutdown` ("plan_end" on a work date is its last block's end,
  otherwise the limit), `planForOldMacs` (time-off dates are flipped to their gaps, work dates sent as they are;
  both fields dropped).
- **Old rows:** the one stored plan per account. Its dates have no kind; they mean the plan's `blocks_are`, which is
  "off" for every account (the earlier conversion set it). `migrateDayPlan` writes the plan's value into each date
  that lacks one, and `migrateStoredPlan` runs it again when any stored date lacks `blocks_are`. Nothing is
  re-interpreted: each date keeps exactly the meaning it had. `plan_json_before` is left alone, so it keeps the plan
  from before time off; the fill is lossless, so nothing else needs keeping. `updated_at_ms` moves on so every
  computer fetches it.
- **Web (`plan.js`, `day-editor.js`):** a date's rules (covering now, the shutdown minute, today's total) use the
  date's kind. A new date takes the switch's value; editing a date keeps its kind; saving sends each date's kind.
  The day editor's summary line ("2h time off" / "2h planned") follows the date's kind, and says it when it
  differs from the switch. Flipping the switch changes no saved date.
- **Swift (`AccountPlan.swift`, `AppModel.swift`):** `DatedBlocks.blocksAre`, required like on the server;
  `blocksAreOn(plan, day:)`. The rules take the day's kind: `limitApplies(kind, blocks)`, `plannerCovers(plan,
  kind:, blocks:…)`, `unlockPass(kind, blocks…)`, `planShutdownRule(plan, kind:, blocks:…)`. The model's cover
  text, menu line and badge follow today's date.
- **Old Macs:** unchanged: they get the work-block view per date.
- **What reaches the screen:** nothing new on its own; after flipping the switch, already saved dates keep their
  label in the day editor.

## What reaches the owner's screen
- Web, Settings → Your day: the switch "Blocks are time off" and re-worded labels (A4), "computers" (A5).
- Linux: a Workholic item in the top bar with the same lines as the Mac menu; the covers and break screen
  drawn by the extension; the shutdown warning; a login prompt on first start.
- Mac (after `make install` there): the same switch's meaning, with "Time off until 18:00" on the cover.

## How it is checked
- `npm test` (+ new tests for the "off" rules, the conversion, the old-Mac plan) and `npm run typecheck`.
- `swift test` on Linux for `WorkholicCore` (+ new "off" tests) and the shared target builds.
- Local worker + Linux app against it: log in, see the top-bar menu, plan a time-off block a few minutes ahead,
  see the cover come and go, "15 more minutes", unlock with password.
- Deployed worker: the stored plan converted; the page at phone width.
- **Only the owner can check:** the Mac app (cannot be built on Linux): run `make install` on the Mac and see
  the cover during a time-off block.

## Status and work left (2026-11-30, 17:xx, all three runs stopped at the 5-hour usage limit)

Swift 6.4.3 is installed in `~/.local/share/swiftly/bin` (not on PATH by default). `WorkholicCore` builds on Linux.
The usage limit resets at 18:10 IST; the stopped runs can be resumed with a message instead of starting over.

### 1. Time-off blocks, server and web: about 85% done (uncommitted, on `main`)
Done: `blocks_are` with "off" by default, `gapsOf`, 12 blocks, the one-time conversion of the stored plan,
`planForOldMacs` for Macs not yet updated (`?plan_kinds=off`), Linux accepted for sign-in and shutdown, the
"Blocks are time off" switch with its changing labels, the day editor and today's total following the rules.
All 84 server tests pass (`npm --prefix worker test`).
Left:
- [x] The rest of the "Mac" → "computer" wording (what is left is the Mac app's own "This Mac" section).
- [x] `npm run typecheck`: the script now generates the types from `.dev.vars.example`, so it no longer needs a
      local `.dev.vars` to know the secret's name.
- [x] `npm run test:api` against a local worker: "api ok" (the run is slow to close its local server).
- [x] Settings → Your day at 390 px wide, logged in, switch on and off: fits, labels change.
- [x] Commit ("Your day: blocks are time off by default, with a switch for work blocks").
- [ ] Deploy, then read the account's stored plan back and check the conversion (old plan kept in `plan_json_before`).

### 2. GNOME Shell extension: about 70% done (uncommitted, worktree `agent-a156fdd768a3115cf`)
`linux/extension/`: `metadata.json`, `extension.js` (263 lines, D-Bus service), `surface.js` (235 lines, covers and
dialogs), `stylesheet.css`. It stopped in the middle of moving code from `extension.js` into `surface.js`.
Left:
- [x] Finish that move (the import in `extension.js`), syntax-check both files.
- [x] Every part of the D-Bus contract is there and was used in a headless GNOME Shell 50 on its own session
      bus (`dbus-run-session`, `GSETTINGS_BACKEND=keyfile`, `gnome-shell --headless --virtual-monitor 1280x800
      --unsafe-mode`): `State` answers, `SetMenu`, the time-off cover and the login dialog draw (screenshots
      looked at), typing and Enter send `Pressed('login','login',{"username":"ab",…})`, and after 90 s
      without calls the cover, menu and keyboard grab are gone.
- [x] Commit, merge into `main`.
- [ ] Not yet seen in the owner's own session: GNOME loads it only after a log out and in.

### 3. One Swift codebase for Mac and Linux: about 30% done (branch `linux-app-wip`, pushed; worktree `agent-a8bb32bd86ed20a92`)
The work so far is committed on the branch `linux-app-wip`, on top of `main`, and pushed. It is kept off `main`
because it does not build yet, and `make install` on the Mac builds from `main`.
Done: shared files moved into `Sources/WorkholicApp/` (AppModel, ApiClient, ApiOrigin, LocalStore, PlanStore,
TokenStore, BreakPlan, the shutdown script runner); `Platform.swift` with the protocols AppModel uses (system
hooks, break cover, pause cover, breaks editor, app window, dimming, staying awake, shutdown warning);
`Sources/CSQLite/` for SQLite on Linux; small edits to five Mac files.
Left:
- [ ] Finish taking the last AppKit uses out of `AppModel.swift` (3 left) behind the protocols.
- [ ] Mac side: each AppKit class conforms to its protocol; `main.swift` builds the Mac platform. Cannot be built
      here; list every Mac file changed for the owner.
- [ ] `Sources/WorkholicLinux/` (does not exist yet, so `swift build` fails now): the B2 table, talking to the
      extension through `gdbus`, `~/.config/workholic/` for files, children ended on quit.
- [ ] `linux/workholic.service` and `make install` choosing Linux (B4).
- [ ] `swift build` and `swift test` on Linux; run the binary once without the extension and stop it cleanly.
- [ ] Commit on `linux-app-wip`, merge into `main`, delete the branch, remove the worktree.

### 4. Time-off rules in the shared Swift rules: not started (waits for 3)
The failing Swift tests are on `main` in `macos/Tests/WorkholicTests/AccountPlanTests.swift`.
- [ ] `AccountPlan.blocksAre` (`blocks_are`, missing reads "off", default `.off`), 12 blocks, and the "off" rules:
      `limitApplies(plan, blocks)`, `plannerCovers`, `unlockPass(plan, blocks, day:, minute:)`, `planShutdownRule`.
- [ ] AppModel's cover text and menu line for time off ("Time off until 18:00").
- [ ] Ask the server with `?plan_kinds=off` from the Mac and Linux apps.
- [ ] `swift test` passes.

### 5. Finish
- [ ] `make install` on this PC; log out and in (owner); see the top-bar item, plan a time-off block a few minutes
      ahead, see the cover come and go, "15 more minutes", unlock with the password.
- [ ] Owner, on the Mac: `make install`, then see the cover during a time-off block.

## Review against the learnings (answers)
- **Make only what was asked / no new command:** no `install-linux`; `make install` picks the computer it runs on.
  The Linux dashboard opens in the default browser, not a window of its own (listed below under Added by me).
- **Rules and numbers come from the owner:** every rule I chose for "off" is under Added by me. Run against the
  real stored plan: the deployed conversion is read back from the account's row and shown to the owner.
- **Before a bulk rewrite, keep the old values:** `plan_json_before` keeps the plan as it was.
- **A change to a stored plan checks every reader and writer:** `worker/src/plan.ts`, `worker/src/user-account.ts`
  (load, save, commands), `worker/public/js/plan.js`, `day.js`, `day-editor.js`,
  `macos/Sources/WorkholicCore/AccountPlan.swift`, `PlanStore.swift`, `worker/test/plan.test.ts`, `day.test.ts`,
  `api.integration.mjs`. All are updated in Part A or B1.
- **Every step on main leaves the app usable:** A3 keeps not-yet-updated Macs correct, so the server can deploy
  before any Mac is updated.
- **A local app keeps its files in its own config folder:** Linux keeps tokens, database and the commands folder in
  `~/.config/workholic/`.
- **What a tool starts, it releases:** the stay-awake hold and the `gdbus monitor` listeners are child processes the
  Linux app ends on quit, and on start (what a crash left).
- **App writes logs:** the Linux app logs one line per action to stdout, which the user service sends to the journal.
- **Tests written by another agent, seen failing first:** a test-writer run writes the "off" tests before the code.
- **Test only what lasts:** no test for the one-time conversion; checked on the stored row instead.
- **Done is the outcome where it runs:** Linux is checked running in this GNOME session; the extension loads only
  after a log out and in, which only the owner can do here.
- Set aside: performance (later); UI look entries (no new screen beyond one switch; the covers copy the Mac's).
- **Each thing has one home:** the plan rules already live three times (server TypeScript, web JavaScript, Swift);
  merging them is too big for this change and is said in the report.

### Part C against the learnings
- **New rules apply to new writes:** the owner asked for the stored meaning to be kept, which is a correction of
  the rule. The old dates get the meaning they already had written into them; nothing is asked of him.
- **A change to a stored table checks every reader and writer:** writers: `readDayPlan` (save), `migrateDayPlan`.
  Readers: `legacyShutdown`, `planForOldMacs`, `withoutPastDates` (copies dates whole), `blocksOn`; `plan.js`
  (`workBlocksOn`, `coversNow`, `shutdownMinute`, `normalize`, the draft), `day-editor.js`, `day.js`;
  `AccountPlan.swift`, `AppModel.swift`, `PlanStore.swift` (stores the plan as sent); tests `plan.test.ts`,
  `api.integration.mjs`, `AccountPlanTests.swift`.
- **Keep the old values before a bulk rewrite:** `plan_json_before` keeps the plan from before time off; this
  fill only copies a value already in the row.
- **Every word is his word or plain English:** the editor uses the words already there ("time off", "planned").

## Added by me
- The Linux dashboard, Breaks and Settings open in the default browser instead of an app window.
- In "off", every day follows the daily limit (also on dates with time off).
- In "off", "Unlock with password" lasts until the current time-off block ends.
- In "off", the "after the limit" shutdown choice is the only plan-following one ("After the limit").
- Blocks per date raised from 8 to 12 (needed so the conversion fits).
- No dimming on Linux.

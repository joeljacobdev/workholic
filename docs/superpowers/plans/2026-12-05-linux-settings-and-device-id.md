# Linux settings that survive a restart, and a computer that lost its id gets it back

Asked: "can you find out what was th issue - seeing error bad device id", then "pls fix all the issues".

Cause: on Linux, Foundation's `UserDefaults` writes its file only when `synchronize()` is called, and
the app never calls it. `~/.config/workholic/settings.plist` was never written, so every start made a
new device id while `tokens.json` kept the device token of the id the computer enrolled with. The
server refuses an id that is not the token's device: `bad_device_id` on upload (422) and on the
commands check (403). The username, break sync marks, the shutdown-done day and the day plan's
local copy were lost on each restart the same way.

## Part A: settings are written to disk on Linux

- Changes: `LocalMachine.defaults` on Linux becomes a `UserDefaults` subclass whose `set(_:forKey:)`
  and `removeObject(forKey:)` call `synchronize()` after the change (`macos/Sources/WorkholicApp/Platform.swift`).
  Every typed setter goes through `set(_:forKey:)` in swift-corelibs-foundation, so the 20 call sites stay as they are.
- Who asked: "fix all the issues"; the cause above.
- Reads/writes: `~/.config/workholic/settings.plist` (or under `$XDG_CONFIG_HOME`). The Mac is untouched.
- Stored rows: none on the server. On this computer the file is created at the first save.
- Screen: nothing new.

## Part B: the server names the token's own device; the app takes that id back

- Changes, server: where a device token is used with another device's id (`upload` and `liveDevice` in
  `worker/src/user-account.ts`), the refusal also carries `device_id`, the token's own device.
  `commandResponse` in `worker/src/index.ts` passes the whole refusal like the upload response does.
- Changes, app: `ApiError.ownDeviceId(error)` reads that `device_id` from a `bad_device_id` refusal;
  the upload and the commands check save it as this computer's `deviceId` (`AppModel.swift`). The
  next check or upload then uses it.
- Who asked: "fix all the issues". Without it this computer needs a second sign-in, which enrolls a
  second "computer" that the web cannot remove, and it lists in the per-computer shutdown rows.
- What it reveals: only the id of the device the caller already holds the token for. No other device's id.
- Stored rows: none written by the server. Time captured since the restart is still queued on this
  computer and uploads under the recovered id; nothing is dropped.
- Screen: the "Not syncing" message goes at the next sync.

## Part C: the server's development packages

- Changes: `npm audit fix` in `worker/` (wrangler and its miniflare, undici, ws and sharp). These are
  the local dev server and deploy tool, not code that runs in the Worker.
- Who asked: "fix all the issues"; `npm audit` lists 5 high.
- Check: unit tests, the API test and the type check pass; `npm audit` shows none high.

## Review against the learnings

- Make only what was asked: one new response field, no new route, command or file besides this plan.
- Missing data is found by the system: Part B recovers the id without a step from him.
- Hardening never costs a login or a device: Part B keeps one entry per computer and no second sign-in.
- Never read a secret: the check reads no token file; it uses the app's log, the settings file's keys and the web.
- Test only what lasts: the API test gains the refusal naming the token's device (a lasting contract the app relies on). Part A gets no unit test: the corelibs saving rule is checked on the running app, restart included.
- A test written by another agent and seen to fail: set aside for Part A, whose failure was seen by a standalone run before any fix; the API assertion is seen failing against the old server before Part B's server change.
- Done is the outcome where it runs: deploy the Worker first (the app needs the field), then `make install` on this computer, see uploads accepted, restart the service and see the same id kept.
- Every step on main leaves the app usable: the server change is additive; older apps ignore the field.
- Set aside: performance entries (nothing here is about speed).

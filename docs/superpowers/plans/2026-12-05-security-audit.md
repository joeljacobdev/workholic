# Security audit: what was checked, and the fixes

Asked: "PLS DO A SECURITY AUDIT AND STRENTH IT", then "pls fix all the issues and the do the security audit".

## Checked and sound (no change)

- Web: strict content security policy (`'self'` only, no inline script), no HTML built from strings,
  frames refused, no referrer; the live site sends these and forces HTTPS (HSTS, http→https 301).
- Passwords: PBKDF2-SHA256 with a per-user salt, a dummy hash for unknown names, length 8 to 200.
  100,000 rounds is the most Cloudflare's WebCrypto allows, so more is not possible there.
- Login: 10 tries a minute per address. Not also per username: that would let anyone lock you out.
- Tokens: 32 random bytes, stored only as SHA-256; compared in constant time for the operator secret.
- Every account action checks its token in the account itself; changes need a web session, not a computer's token.
- Shutdown scripts: the web can only name a script already in the computer's own commands folder;
  the name is checked on the server and in the app, and passed as `$0`, never as shell text.
- On the computer: tokens in a 0600 file; the GNOME extension is on the session bus, the same
  boundary as that file (only your own programs).
- Kept on purpose: a new password signs out web sessions, not computers ("Device tokens stay, so collectors keep uploading").
- Server packages: `npm audit` had 5 high in the dev tools; fixed (see the Linux settings plan).

## Fixes

### S1: signing out in the app signs the computer out on the server
- Now: the app's sign-out only deletes its tokens locally. The session stays valid up to 30 days and
  the computer's token forever; nothing ever marks a computer signed out, though the web's Devices list
  already shows "signed out" computers.
- Change: `POST /v1/logout` with a computer's token marks that computer signed out (`device.revoked_at_ms`)
  and forgets the token in the directory. The app's sign-out sends both its session and its computer token
  to `/v1/logout` before deleting them (`AppModel.logout`, `ApiClient.logout`), without waiting on the answer.
- Rows: one `device` row per sign-out gets `revoked_at_ms`; signing in again clears it (enroll already does).
- Screen: the computer shows "signed out" in Devices, as the web already words it.

### S2: a signed-out computer's token reads nothing
- Now: stats, a day's detail, settings and breaks accept a computer's token without checking it is signed in
  (upload and the orders check already refuse it).
- Change: one `reader(token)` in the account for these four: a live session or a signed-in computer.

### S3: a computer's sign-in only replaces that account's own token
- Now: enrolling deletes directory tokens of that device id across every account.
- Change: the delete also matches the account (`user_id`).

## Database reads and writes

Asked: "do also pref optimisatin and ensure we dont waste the db read/write etc".

- D1, fixed: every upload recomputes the day with `end > day start AND start < day end`. The index
  leads with the start, so the scan read every interval stored before the day's end, the whole history,
  growing daily. The query now also bounds the start from below by the 305 s cap every stored interval
  has had since the first version (`MAX_DURATION_MS`). SQLite on 60 simulated days: the same 150 rows,
  about 40 times less work, flat from then on.
- Checked and fine: token lookups are by unique index; stats read the stored day totals, not raw intervals;
  each upload's duplicate check is by primary key.
- Not changed (a number for him to choose): each computer's orders check writes its last-seen time
  about once a minute, about 1,440 writes a day per computer. The Devices page counts "on now" for 7 minutes.

## Review against the learnings

- Audit checked against decisions and the running system: the password rule is kept as recorded; the
  live headers were read from the site; the round cap is the platform's.
- Hardening never costs a login: nothing here signs anyone out who did not sign out; per-username login limits left out for that reason.
- Never read a secret: no token or secret value was read; the operator secret's strength is not checkable without reading it.
- Tests: the API test asserts S1 and S2 (lasting rules), seen failing first.
- An audit he asks for ends in the fixes done, and a repeatable audit is a skill: the checks above are the steps; listed under "Added by me" rather than built.

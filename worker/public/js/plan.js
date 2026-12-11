// "Your day": the account's one plan for all its computers. Time blocks on chosen dates, which mean
// time off (the default) or time to work; days without blocks follow the daily limit, and in time off
// so do the days with them. Then how the day ends: one shutdown for every computer, or each one's own.
// Nothing is stored until Save is pressed, and a save that would shut computers down or cover their
// screens within the hour asks first.
import { $, AuthError, api, app, el, formatDuration, handleFailure, minuteOfDay, dayKeyIn, onSignOut, shiftDay, tellMac } from "./core.js";
import { DAY_MINUTES, blockText, hhmm, minutes, plannedMs } from "./block-edit.js";
import { initDayEditor, openDayEditor, refreshDayEditor } from "./day-editor.js";
import { openDialog } from "./dialog.js";

export { plannedMs };

const OFF = { shutdown: "off", at: null, delay_minutes: 0, command: null };
/** The past-the-limit pause until the account says otherwise. */
const DEFAULT_OVERTIME = { enabled: false, every_minutes: 25, message: "You have crossed your limit. Try to wind down the work.", minutes: 5, rest: true };
const MAX_DATES = 60;
const SCRIPT_NAME = /^[A-Za-z0-9_-][A-Za-z0-9._-]{0,99}$/;
/** A save that would shut down or cover this many minutes from now, or sooner, asks first. */
const SOON_MINUTES = 60;
const CHECK_IN = "within 5 minutes";
const SHUTDOWNS = [["off", "Off"], ["plan_end", "After the limit"], ["time", "At a set time"]];
/** Words that change with what the blocks mean: time off, or time to work. */
const WORDS = {
  off: {
    during: "During time off",
    limitNote: "Every day follows the daily limit.",
    outsideInfo: "The cover offers 15 more minutes, or unlocks until the block ends with the computer’s password or Touch ID.",
    planEnd: "After the limit",
    covering: "It is time off now, so your computers cover their screens",
  },
  work: {
    during: "Outside the blocks",
    limitNote: "Days without blocks follow the daily limit.",
    outsideInfo: "The cover offers 15 more minutes, or unlocks until the next block with the computer’s password or Touch ID.",
    planEnd: "After the blocks or the limit",
    covering: "It is outside your blocks now, so your computers cover their screens",
  },
};

const ERRORS = {
  bad_plan: "The plan did not pass the server's checks. Check the blocks, the times, and the script name.",
  too_many_dates: "Too many dates.",
  bad_limit: "Enter a limit between 0 and 24 hours.",
  bad_overtime: "The reminder needs a message, 1 to 180 minutes, and a gap of 1 to 240 minutes.",
};

/** The plan, limit, and past-the-limit pause as last stored. */
let saved = null;
/** The blocks as edited, by date. A date with no blocks is not in it; that day follows the daily limit. */
const draft = new Map();
let busy = false;
/** The account's computers, as the device list last fetched them, and the row each has under "each its own way". */
let macs = [];
const macRows = new Map();

onSignOut(() => {
  saved = null;
  draft.clear();
  macs = [];
  macRows.clear();
  $("plan-each").replaceChildren();
  $("plan-dates").replaceChildren();
  setStatus("");
});

/** The page's status line, and its copy in the day editor. */
function setStatus(text) {
  $("plan-status").textContent = text;
  $("day-editor-status").textContent = text;
}

// ---- The plan's rules, shared with Today ----

export const todayKey = () => dayKeyIn(app.settings.timezone);

/** The blocks of a block date, or none. */
export function blocksOn(plan, key) {
  return plan.dates.find((entry) => entry.day === key)?.blocks ?? [];
}

/** What a date's blocks mean: each saved date keeps its own; a date without blocks takes the switch. */
const kindOn = (plan, key) => plan.dates.find((entry) => entry.day === key)?.blocks_are ?? plan.blocks_are;

/** The blocks of time to work on a date, or none: only then do blocks replace the daily limit. A date of time off follows it. */
export function workBlocksOn(plan, key) {
  return kindOn(plan, key) === "work" ? blocksOn(plan, key) : [];
}

/** The plan as the server sent it with the settings; the server fills in its default until one is saved. */
export function currentPlan() {
  return app.settings.day_plan;
}

/** "Tue, 1 Dec" for a "YYYY-MM-DD" day, the same on every clock. */
const dateText = (key) => new Date(`${key}T12:00:00Z`).toLocaleDateString([], { weekday: "short", day: "numeric", month: "short", timeZone: "UTC" });

/** The plan's fields in the order `read` builds them, so the two compare as text. */
function normalize(p) {
  return {
    blocks_are: p.blocks_are, dates: p.dates, outside: p.outside, shutdown: p.shutdown, at: p.at, delay_minutes: p.delay_minutes, command: p.command,
    scope: p.scope, each: p.each,
  };
}

/** How one computer shuts down under the plan: the plan's own way, or its entry, or not at all. */
function shutdownOf(plan, deviceId) {
  if (plan.scope !== "each") return { shutdown: plan.shutdown, at: plan.at, delay_minutes: plan.delay_minutes, command: plan.command };
  return plan.each[deviceId] ?? OFF;
}

/**
 * When the plan shuts a computer down today, as a minute, or null (after the limit, which is no fixed
 * minute). A date's own shutdown comes first, for every computer, unless `ownOnly`.
 */
function shutdownMinute(plan, key, deviceId, ownOnly = false) {
  const dated = plan.dates.find((entry) => entry.day === key)?.shutdown_at;
  if (dated !== undefined && !ownOnly) return dated;
  const own = shutdownOf(plan, deviceId);
  if (own.shutdown === "time") return own.at;
  if (own.shutdown !== "plan_end") return null;
  const blocks = workBlocksOn(plan, key);
  return blocks.length ? Math.min(blocks[blocks.length - 1][1], DAY_MINUTES - 1) : null;
}

/**
 * With "Cover the screen", the screen is covered inside a block of time off, or outside the blocks
 * of a date of time to work. Other days follow the limit.
 */
function coversNow(plan, key) {
  const blocks = blocksOn(plan, key);
  if (plan.outside !== "pause" || blocks.length === 0) return false;
  const now = minuteOfDay();
  const inside = blocks.some(([start, end]) => start <= now && now < end);
  return kindOn(plan, key) === "off" ? inside : !inside;
}

// ---- The dates ----
// The day editor (day-editor.js) changes one date's blocks; the group shows one row per date.
// Each date keeps what its blocks mean, so flipping the switch changes only dates added after it.

const draftBlocks = (day) => draft.get(day)?.blocks ?? [];
const draftKind = (day) => draft.get(day)?.blocks_are ?? blocksAre();
/** The date's own shutdown, as a minute, or null. */
const draftShutdown = (day) => draft.get(day)?.shutdown_at ?? null;
/** "work" when the switch or any date has blocks of work, so lines about every day stay true. */
const anyWork = () => (blocksAre() === "work" || [...draft.values()].some((entry) => entry.blocks_are === "work") ? "work" : "off");

/** A date in the server's order of fields, so the draft and the saved plan compare as text; with neither blocks nor a shutdown it is not entered. */
function setDraftDate(day, blocks, shutdownAt) {
  if (blocks.length === 0 && shutdownAt === null) draft.delete(day);
  else draft.set(day, { blocks_are: draftKind(day), blocks, ...(shutdownAt === null ? {} : { shutdown_at: shutdownAt }) });
  showParts();
}

const setDraftBlocks = (day, blocks) => setDraftDate(day, blocks, draftShutdown(day));
const setDraftShutdown = (day, at) => setDraftDate(day, draftBlocks(day), at);

/** The edited dates, soonest first. */
const draftDates = () => [...draft.entries()].sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0)).map(([day, entry]) => ({ day, ...entry }));

/**
 * One row per date from today on: the date, then its blocks, named when they mean the other kind than
 * the switch. Pressing it opens the day editor on that date. Earlier dates stay in the plan unshown:
 * yesterday is still today on a computer whose clock is behind, and the server drops older ones on save.
 */
function renderDates() {
  const today = todayKey();
  $("plan-dates").replaceChildren(...draftDates().filter(({ day }) => day >= today).map(({ day, blocks_are, blocks, shutdown_at }) => {
    const row = el("button", "cell date-row");
    row.type = "button";
    const kind = blocks.length === 0 || blocks_are === blocksAre() ? "" : blocks_are === "off" ? "Time off: " : "Work: ";
    const parts = [kind + blocks.map(blockText).join(", "), shutdown_at === undefined ? "" : `Shut down ${hhmm(shutdown_at)}`].filter(Boolean);
    row.append(el("span", "cell-label", dateText(day)), el("span", "value", parts.join(" · ")));
    row.addEventListener("click", () => openDayEditor(day));
    return row;
  }));
}

/** A new date opens on today, or the next day without blocks, in the day editor. */
function addDate() {
  if (draft.size >= MAX_DATES) return;
  let day = todayKey();
  while (draft.has(day)) day = shiftDay(day, 1);
  openDayEditor(day);
}

/** The dates as the server stores them, soonest first, or a message saying what to fix. */
function readDates() {
  if (draft.size > MAX_DATES) return { ok: false, message: ERRORS.too_many_dates };
  return { ok: true, dates: draftDates() };
}

// ---- The form ----

/**
 * The plan as the server stores it, plus the limit and the past-the-limit pause, or a message saying
 * what to fix. A blank limit keeps the stored one.
 */
function read() {
  let limitMs = saved?.limitMs ?? null;
  if ($("limit-hours").value !== "" || $("limit-minutes").value !== "") {
    const hours = Number($("limit-hours").value || 0);
    const mins = Number($("limit-minutes").value || 0);
    if (!Number.isInteger(hours) || !Number.isInteger(mins) || hours < 0 || hours > 24 || mins < 0 || mins > 59 || hours * 60 + mins > DAY_MINUTES) {
      return { ok: false, message: "Enter whole hours (0–24) and minutes (0–59)." };
    }
    limitMs = (hours * 60 + mins) * 60_000;
  }
  const overtimeResult = readOvertime(saved?.overtime ?? DEFAULT_OVERTIME);
  if (!overtimeResult.ok) return overtimeResult;
  const overtime = overtimeResult.overtime;
  const datesResult = readDates();
  if (!datesResult.ok) return datesResult;
  const scope = $("plan-scope").value;
  let own = OFF;
  const each = {};
  if (scope === "all") {
    const result = readShutdown({ when: $("plan-shutdown"), at: $("plan-at"), delay: $("plan-delay"), command: $("plan-command") }, "");
    if (!result.ok) return result;
    own = result.shutdown;
  } else {
    // A computer with no row (signed out, or gone) keeps its entry, so an old entry alone does not read as an edit.
    const known = new Set(macs.map((mac) => mac.device_id));
    for (const [id, entry] of Object.entries(saved?.plan.each ?? {})) {
      if (!known.has(id)) each[id] = entry;
    }
    for (const mac of macs) {
      const row = macRows.get(mac.device_id);
      if (!row) continue;
      const result = readShutdown(row.fields, `${mac.display_name}: `);
      if (!result.ok) return result;
      if (result.shutdown.shutdown !== "off") each[mac.device_id] = result.shutdown;
    }
  }
  const plan = { blocks_are: blocksAre(), dates: datesResult.dates, outside: $("plan-outside").value, ...own, scope, each };
  return { ok: true, plan, limitMs, overtime };
}

/** What the blocks mean as the switch shows it now. */
const blocksAre = () => ($("plan-blocks-off").checked ? "off" : "work");

/** The past-the-limit pause from its controls. Turned off, it keeps what was stored, as the fields are hidden. */
function readOvertime(stored) {
  if (!$("overtime-enabled").checked) return { ok: true, overtime: { ...stored, enabled: false } };
  const every = Number($("overtime-every").value);
  const minutes = Number($("overtime-minutes").value);
  const message = $("overtime-message").value.trim();
  if (!Number.isInteger(every) || every < 1 || every > 240) return { ok: false, message: "Remind again every 1 to 240 whole minutes." };
  if (message === "") return { ok: false, message: "Enter what the reminder says." };
  if (!Number.isInteger(minutes) || minutes < 1 || minutes > 180) return { ok: false, message: "The reminder lasts 1 to 180 whole minutes." };
  return { ok: true, overtime: { enabled: true, every_minutes: every, message, minutes, rest: $("overtime-rest").checked } };
}

/** One shutdown's four fields from its controls, or a message saying what to fix, with `who` in front. */
function readShutdown(fields, who) {
  const shutdown = fields.when.value;
  let at = null;
  if (shutdown === "time") {
    at = minutes(fields.at.value, false);
    if (at === null) return { ok: false, message: `${who}Enter the time to shut down.` };
  }
  let delay = 0;
  if (shutdown === "plan_end") {
    delay = Number(fields.delay.value || 0);
    if (!Number.isInteger(delay) || delay < 0 || delay > 720) return { ok: false, message: `${who}Wait 0 to 720 whole minutes.` };
  }
  let command = null;
  if (shutdown !== "off") {
    command = fields.command.value.trim() || null;
    if (command !== null && (!SCRIPT_NAME.test(command) || command.includes(".."))) {
      return { ok: false, message: `${who}A script name is letters, digits, dots, dashes, or underscores, and not a path.` };
    }
  }
  return { ok: true, shutdown: { shutdown, at, delay_minutes: delay, command } };
}

/** Entries per Mac compare by device id, whatever order they came in. */
const keyOf = (plan, limitMs, overtime) => JSON.stringify([
  { ...plan, each: Object.fromEntries(Object.entries(plan.each ?? {}).sort()) },
  limitMs,
  overtimeKey(overtime),
]);
const overtimeKey = (o) => [o.enabled, o.every_minutes, o.message, o.minutes, o.rest];

function edited() {
  const result = read();
  return !result.ok || keyOf(result.plan, result.limitMs, result.overtime) !== keyOf(saved.plan, saved.limitMs, saved.overtime);
}

function fill() {
  const { plan, limitMs, overtime } = saved;
  $("overtime-enabled").checked = overtime.enabled;
  $("overtime-every").value = String(overtime.every_minutes);
  $("overtime-message").value = overtime.message;
  $("overtime-minutes").value = String(overtime.minutes);
  $("overtime-rest").checked = overtime.rest;
  if (limitMs != null) {
    const total = Math.round(limitMs / 60_000);
    $("limit-hours").value = String(Math.floor(total / 60));
    $("limit-minutes").value = String(total % 60);
  } else {
    $("limit-hours").value = $("limit-minutes").value = "";
  }
  draft.clear();
  for (const { day, blocks_are, blocks, shutdown_at } of plan.dates) {
    draft.set(day, { blocks_are, blocks, ...(shutdown_at === undefined ? {} : { shutdown_at }) });
  }
  $("plan-blocks-off").checked = plan.blocks_are !== "work";
  $("plan-outside").value = plan.outside;
  $("plan-scope").value = plan.scope;
  fillShutdown({ when: $("plan-shutdown"), at: $("plan-at"), delay: $("plan-delay"), command: $("plan-command") }, plan);
  for (const [id, row] of macRows) fillShutdown(row.fields, plan.each[id] ?? OFF);
}

function fillShutdown(fields, own) {
  setShutdownOptions(fields.when);
  fields.when.value = own.shutdown;
  fields.at.value = hhmm(own.at ?? 22 * 60);
  fields.delay.value = String(own.delay_minutes);
  fields.command.value = own.command ?? "";
}

// ---- One row per computer ----

/** The computers the rows are for, from the device list. Rows already there keep what is typed in them. */
export function setPlanDevices(info) {
  const thisMac = window.workholicMacState?.deviceId ?? null;
  // This Mac first, inside the app; the rest in enrollment order.
  macs = [...info].sort((a, b) => (b.device_id === thisMac) - (a.device_id === thisMac));
  const list = $("plan-each");
  const present = new Set();
  macs.forEach((mac, index) => {
    present.add(mac.device_id);
    let row = macRows.get(mac.device_id);
    if (!row) {
      row = macRow(mac.device_id);
      macRows.set(mac.device_id, row);
      fillShutdown(row.fields, saved?.plan.each[mac.device_id] ?? OFF);
    }
    row.name.textContent = mac.display_name;
    row.mine.hidden = mac.device_id !== thisMac;
    if (list.children[index] !== row.item) list.insertBefore(row.item, list.children[index] ?? null);
  });
  for (const [id, row] of macRows) {
    if (present.has(id)) continue;
    row.item.remove();
    macRows.delete(id);
  }
  showParts();
}

function macRow(deviceId) {
  const item = el("div", "cell stacked mac-shutdown");
  item.dataset.device = deviceId;
  const name = el("strong");
  const mine = el("small", "", "this Mac");
  mine.hidden = true;
  const label = el("span", "cell-label");
  label.append(name, mine);
  const when = el("select");
  when.setAttribute("aria-label", "When to shut down");
  const head = el("div", "cell-row");
  head.append(label, when);
  const at = el("input");
  at.type = "time";
  at.setAttribute("aria-label", "Shutdown time");
  const delay = el("input", "num-field");
  delay.type = "number";
  delay.min = "0";
  delay.max = "720";
  delay.step = "5";
  delay.inputMode = "numeric";
  delay.setAttribute("aria-label", "Minutes to wait");
  const delayFields = el("span", "fields");
  delayFields.append(delay, " min");
  const command = el("input", "text-field");
  command.type = "text";
  command.placeholder = "None";
  command.spellcheck = false;
  command.autocapitalize = "off";
  command.setAttribute("aria-label", "Script file name");
  const line = (text, control) => {
    const row = el("div", "cell-row");
    row.append(el("span", "", text), control);
    return row;
  };
  const rows = { at: line("Time", at), delay: line("Wait after the limit", delayFields), script: line("Script", command) };
  item.append(head, rows.at, rows.delay, rows.script);
  return { item, name, mine, rows, fields: { when, at, delay, command } };
}

/** The shutdown choices, filled in once per list. */
function setShutdownOptions(select) {
  if (select.options.length) return;
  select.replaceChildren(...SHUTDOWNS.map(([value, label]) => {
    const option = el("option", "", label);
    option.value = value;
    return option;
  }));
}

/** The choice that follows the day says what that is today, so the shutdown time is plain without a note. */
function labelPlanEnd(plan, key, select) {
  const option = [...select.options].find((entry) => entry.value === "plan_end");
  if (!option) return;
  const at = plan ? shutdownMinute({ ...plan, scope: "all", shutdown: "plan_end" }, key, undefined, true) : null;
  const label = WORDS[anyWork()].planEnd;
  option.textContent = at === null ? label : `${label} (${hhmm(at)})`;
}

function showParts() {
  const key = todayKey();
  $("plan-over-detail").hidden = !$("overtime-enabled").checked;
  const scope = $("plan-scope").value;
  $("plan-shared").hidden = scope !== "all";
  $("plan-each").hidden = scope !== "each";
  $("plan-each-empty").hidden = scope !== "each" || macs.length > 0;
  setShutdownOptions($("plan-shutdown"));
  const shutdown = $("plan-shutdown").value;
  $("plan-at-row").hidden = shutdown !== "time";
  $("plan-delay-row").hidden = shutdown !== "plan_end";
  $("plan-script-row").hidden = shutdown === "off";
  for (const row of macRows.values()) {
    setShutdownOptions(row.fields.when);
    const own = row.fields.when.value;
    row.rows.at.hidden = own !== "time";
    row.rows.delay.hidden = own !== "plan_end";
    row.rows.script.hidden = own === "off";
  }
  const words = WORDS[blocksAre()];
  $("plan-outside-label").textContent = words.during;
  $("plan-limit-note").textContent = WORDS[anyWork()].limitNote;
  $("info-outside").textContent = words.outsideInfo;
  $("info-overtime-end").textContent = WORDS[anyWork()].planEnd;
  renderDates();
  $("date-add").disabled = draft.size >= MAX_DATES;
  const result = read();
  labelPlanEnd(result.ok ? result.plan : null, key, $("plan-shutdown"));
  for (const row of macRows.values()) labelPlanEnd(result.ok ? result.plan : null, key, row.fields.when);
  // Only a problem with what is entered is spelled out; the form itself says what the plan does.
  // The day editor carries the same problem, Save and Discard as the page.
  const changed = saved !== null && edited();
  for (const [problem, saveButton, discard] of [["plan-problem", "plan-save", "plan-discard"], ["day-editor-plan-problem", "day-editor-save", "day-editor-discard"]]) {
    $(problem).textContent = result.ok ? "" : result.message;
    $(problem).hidden = result.ok;
    $(saveButton).disabled = busy || !changed;
    $(discard).hidden = !changed;
  }
  refreshDayEditor();
}

/** What saving would set off within the hour, in words. Empty when nothing soon. */
async function soonWarnings(plan, limitMs, key) {
  const warnings = [];
  // Under "each its own way", every computer is looked at by name; under "all", once for all of them.
  const who = plan.scope === "each" ? macs.map((mac) => ({ id: mac.device_id, name: mac.display_name })) : [{ id: undefined, name: "Your computers" }];
  const soon = new Map();
  for (const mac of who) {
    const at = shutdownMinute(plan, key, mac.id);
    if (at === null || at === shutdownMinute(saved.plan, key, mac.id)) continue;
    const until = at - minuteOfDay();
    if (until > 0 && until <= SOON_MINUTES) soon.set(at, [...(soon.get(at) ?? []), mac.name]);
  }
  for (const [at, names] of soon) {
    const verb = plan.scope === "each" && names.length === 1 ? "shuts" : "shut";
    warnings.push(`${names.join(", ")} ${verb} down today at ${hhmm(at)}, in ${formatDuration((at - minuteOfDay()) * 60_000)}. Each warns for 60 seconds first, and can be stopped then.`);
  }
  // After the limit applies on a day without blocks of work, which is every day in time off.
  const byLimit = (p, own) => own.shutdown === "plan_end" && workBlocksOn(p, key).length === 0;
  const afterLimit = limitMs === null ? [] : who.filter((mac) => {
    const own = shutdownOf(plan, mac.id);
    const before = shutdownOf(saved.plan, mac.id);
    return byLimit(plan, own) && (!byLimit(saved.plan, before) || saved.limitMs !== limitMs || before.delay_minutes !== own.delay_minutes);
  });
  if (afterLimit.length) {
    const detail = await api(`/v1/days/${key}`);
    if (detail.credited_ms >= limitMs) {
      const names = afterLimit.map((mac) => mac.name).join(", ");
      const delays = afterLimit.map((mac) => shutdownOf(plan, mac.id).delay_minutes);
      const delay = delays.every((value) => value === delays[0]) ? delays[0] : null;
      const when = delay === null ? "once each one's wait after crossing it is up" : delay > 0 ? `${formatDuration(delay * 60_000)} after crossing it` : CHECK_IN;
      const verb = plan.scope === "each" && afterLimit.length === 1 ? "shuts" : "shut";
      warnings.push(`Today's total, ${formatDuration(detail.credited_ms)}, is already past ${formatDuration(limitMs)}. ${names} ${verb} down ${when}, each with a 60-second warning.`);
    }
  }
  if (coversNow(plan, key) && !coversNow(saved.plan, key)) {
    warnings.push(`${WORDS[kindOn(plan, key)].covering} ${CHECK_IN}.`);
  }
  return warnings;
}

async function save(event) {
  event.preventDefault();
  const result = read();
  if (!result.ok) {
    setStatus(result.message);
    return;
  }
  const key = todayKey();
  busy = true;
  showParts();
  try {
    const warnings = await soonWarnings(result.plan, result.limitMs, key);
    if (warnings.length && !(await openDialog({ title: "Save this plan?", body: warnings, confirmLabel: "Save", danger: true }))) return;
    setStatus("Saving…");
    const body = { plan: result.plan, overtime: result.overtime };
    if (result.limitMs !== null) body.limit_ms = result.limitMs;
    const answer = await api("/v1/day-plan", { method: "PUT", body });
    app.settings.day_plan = answer.day_plan;
    app.settings.day_plan_updated_at_ms = answer.day_plan_updated_at_ms;
    app.settings.limit_ms = answer.limit_ms;
    app.settings.overtime = answer.overtime;
    saved = { plan: normalize(answer.day_plan), limitMs: answer.limit_ms, overtime: answer.overtime };
    fill();
    setStatus("Saved");
    tellMac("saved");
  } catch (error) {
    if (error instanceof AuthError) return handleFailure(error);
    setStatus(ERRORS[error.message] ?? `Could not save (${error.message}).`);
  } finally {
    busy = false;
    showParts();
  }
}

/** Brings the panel up to date without touching an edit in progress. */
export function renderPlan() {
  if (!app.settings || busy) return;
  const next = { plan: normalize(currentPlan()), limitMs: app.settings.limit_ms, overtime: app.settings.overtime ?? DEFAULT_OVERTIME };
  if (saved === null || !edited()) {
    saved = next;
    fill();
  } else if (keyOf(next.plan, next.limitMs, next.overtime) !== keyOf(saved.plan, saved.limitMs, saved.overtime)) {
    saved = next;
    setStatus("The plan was changed elsewhere. Saving replaces that with what is here.");
  }
  showParts();
}

function discard() {
  fill();
  setStatus("");
  showParts();
}

export function initPlan() {
  const form = $("plan-form");
  form.addEventListener("submit", save);
  form.addEventListener("input", showParts);
  form.addEventListener("change", showParts);
  $("date-add").addEventListener("click", addDate);
  $("plan-discard").addEventListener("click", discard);
  initDayEditor({
    blocksOn: draftBlocks, blocksAreOff: (day) => draftKind(day) === "off", setBlocks: setDraftBlocks,
    shutdownOn: draftShutdown, setShutdown: setDraftShutdown, todayKey, dateText, discard,
  });
}

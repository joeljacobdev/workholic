// The day editor: one date's time blocks on a calendar column, in a sidebar. Blocks are made, moved,
// resized and deleted on the column, or set exactly in the row under it. Nothing is stored here: each
// change goes into the page's plan (plan.js), and the page's Save stores it.
//
// The whole day fits the column, so mouse and touch work the same: drag free time to make a block, tap
// free time for a two-hour block, drag a block to move it, drag near its top or bottom (inside or just
// outside it) to resize it, tap it to select it and tap it again to let it go.
import { $, el, formatDuration, minuteOfDay, onSignOut, shiftDay } from "./core.js";
import { MAX_BLOCKS, DAY_MINUTES, STEP, blockText, create, endText, grabAt, hhmm, move, place, plannedMs, resize, setExact } from "./block-edit.js";

/** Below this the column stops shrinking and scrolls instead, as on a phone turned on its side. */
const MIN_HOUR_PX = 16;
/** How near an edge a press resizes it rather than drawing or moving. */
const EDGE_PX = { mouse: 12, touch: 22 };
/** How far a press moves before it is a drag. */
const DRAG_PX = 4;
/** A drag this close to the top or bottom of a scrolling column scrolls it. */
const SCROLL_EDGE_PX = 40;
/** "Add block": an hour after the last block, otherwise 09:00 (as the old block rows did). */
const FIRST_START = 9 * 60;
/** At this width the editor sits beside the settings; below it, over them. */
const WIDE = matchMedia("(min-width: 1100px)");

/** What plan.js gives the editor: the edited blocks of a date, how to change them, and whether blocks mean time off. */
let host = null;
let day = null;
/** The index of the selected block, or null. */
let selected = null;
/** The date's shutdown line is selected; never with a block. */
let shutdownSelected = false;
/** The press under way: a click, a tap or a drag. */
let press = null;
/** One element per block, reused so a drag never loses the element under the finger. */
const shown = [];
let hourPx = 48;

onSignOut(() => closeDayEditor());

const blocks = () => host.blocksOn(day);
const shutdownAt = () => host.shutdownOn(day);
/** A new shutdown: when the last block ends, or 22:00 (the plan's own default time) on a date without blocks. */
const SHUTDOWN_DEFAULT = 22 * 60;
const LAST_MINUTE = DAY_MINUTES - 1;

/** "3 hours", "1 hour 30 minutes", for screen readers. */
function lengthWords(total) {
  const hours = Math.floor(total / 60);
  const mins = total % 60;
  const part = (n, word) => (n ? `${n} ${word}${n === 1 ? "" : "s"}` : "");
  return [part(hours, "hour"), part(mins, "minute")].filter(Boolean).join(" ") || "0 minutes";
}

/** The minute under a point on the screen, within the day. */
function minuteAt(clientY) {
  const top = $("day-editor-day").getBoundingClientRect().top;
  return Math.min(Math.max(Math.round(((clientY - top) / hourPx) * 60), 0), DAY_MINUTES);
}

const px = (minute) => `${(minute / 60) * hourPx}px`;

/** A refusal takes the day's total line, so the column never changes size under a drag. */
function say(message) {
  $("day-editor-problem").textContent = message;
  $("day-editor-problem").hidden = !message;
  $("day-editor-summary").hidden = Boolean(message);
}

// ---- Drawing ----

/** The hour height that fits the whole day in the column's box. */
function fit() {
  const box = $("day-editor-scroll");
  const style = getComputedStyle(box);
  const room = box.clientHeight - parseFloat(style.paddingTop) - parseFloat(style.paddingBottom);
  hourPx = Math.max(MIN_HOUR_PX, room / 24);
  $("day-editor-day").style.setProperty("--hour", `${hourPx}px`);
  for (const line of $("day-editor-hours").children) line.style.top = px(Number(line.dataset.hour) * 60);
}

/** The times every step through the day, plus `value` when it is off the steps. */
function timeOptions(select, from, to, value) {
  const minutes = [];
  for (let minute = from; minute <= to; minute += STEP) minutes.push(minute);
  if (!minutes.includes(value)) minutes.push(value);
  minutes.sort((a, b) => a - b);
  const key = minutes.join();
  if (select.dataset.options !== key) {
    select.replaceChildren(...minutes.map((minute) => {
      const option = el("option", "", endText(minute));
      option.value = String(minute);
      return option;
    }));
    select.dataset.options = key;
  }
  select.value = String(value);
}

function blockNode() {
  const node = el("button", "day-block");
  node.type = "button";
  const time = el("span", "day-block-time");
  const length = el("span", "day-block-length");
  node.append(time, length);
  return { node, time, length };
}

function render() {
  if (!host || !$("day-editor").open) return;
  const list = blocks();
  if (selected !== null && selected >= list.length) selected = null;
  const label = host.dateText(day);
  $("day-editor-date").value = day;
  $("day-editor-day").setAttribute("aria-label", `Blocks on ${label}`);
  const off = host.blocksAreOff(day);
  const at = shutdownAt();
  const summary = list.length
    ? `${formatDuration(plannedMs(list))} ${off ? "time off" : "planned"}.`
    : off ? "No time off. This day follows the daily limit." : "No blocks. This day follows the daily limit.";
  $("day-editor-summary").textContent = at === null ? summary : `${summary} Every computer shuts down at ${hhmm(at)}.`;

  // The shutdown line, over the blocks so it can always be grabbed.
  const line = $("day-editor-shutdown");
  line.hidden = at === null;
  if (at !== null) {
    line.style.top = px(at);
    line.firstElementChild.textContent = `Shut down ${hhmm(at)}`;
    line.classList.toggle("selected", shutdownSelected);
    line.setAttribute("aria-label", `Shut down at ${hhmm(at)}`);
    line.setAttribute("aria-pressed", String(shutdownSelected));
  } else {
    shutdownSelected = false;
  }

  const layer = $("day-editor-blocks");
  while (shown.length < list.length) {
    const part = blockNode();
    shown.push(part);
    layer.append(part.node);
  }
  while (shown.length > list.length) shown.pop().node.remove();
  list.forEach(([start, end], index) => {
    const { node, time, length } = shown[index];
    const tall = ((end - start) / 60) * hourPx;
    node.dataset.index = String(index);
    node.style.top = px(start);
    node.style.height = px(end - start);
    time.textContent = blockText([start, end]);
    length.textContent = formatDuration((end - start) * 60_000);
    length.hidden = tall < 34;
    node.classList.toggle("short", tall < 20);
    node.classList.toggle("selected", index === selected);
    node.setAttribute("aria-label", `${hhmm(start)} to ${endText(end)}, ${lengthWords(end - start)}`);
    node.setAttribute("aria-pressed", String(index === selected));
  });

  // The current time, on today only.
  const now = $("day-editor-now");
  now.hidden = day !== host.todayKey();
  if (!now.hidden) now.style.top = px(minuteOfDay());

  // The drag's times, beside the block being dragged. The shutdown line carries its own time.
  const tag = $("day-editor-drag");
  const dragged = press?.kind && press.kind !== "shutdown" && selected !== null ? list[selected] : null;
  tag.hidden = !dragged;
  if (dragged) {
    tag.textContent = blockText(dragged);
    tag.style.top = px(dragged[0]);
  }

  $("day-editor-edit").hidden = selected === null;
  $("day-editor-shutdown-edit").hidden = !shutdownSelected;
  $("day-editor-idle").hidden = selected !== null || shutdownSelected;
  if (selected !== null) {
    const [start, end] = list[selected];
    timeOptions($("day-editor-start"), 0, DAY_MINUTES - STEP, start);
    timeOptions($("day-editor-end"), STEP, DAY_MINUTES, end);
  }
  if (shutdownSelected) timeOptions($("day-editor-shutdown-at"), 0, LAST_MINUTE, at);
  $("day-editor-add").disabled = list.length >= MAX_BLOCKS;
  $("day-editor-shutdown-add").hidden = at !== null;
  $("day-editor-remove").hidden = list.length === 0 && at === null;
}

function scrollToStart() {
  const list = blocks();
  $("day-editor-scroll").scrollTop = list.length ? Math.max(0, (list[0][0] / 60) * hourPx - 24) : 0;
}

// ---- Changes ----

/** Puts a result into the plan, or says why not. Returns the new blocks, or null. */
function apply(result) {
  if (!result.ok) {
    say(result.message);
    return null;
  }
  say("");
  host.setBlocks(day, result.blocks);
  return result.blocks;
}

/** The index of the block in `after` that `before` did not have. */
const newIndex = (before, after) => after.findIndex(([start, end]) => !before.some(([s, e]) => s === start && e === end));

function select(index) {
  selected = index;
  shutdownSelected = false;
  say("");
  render();
}

/** Selects the shutdown line, or lets it go, so its time and Remove show under the column. */
function selectShutdown(on) {
  selected = null;
  shutdownSelected = on;
  say("");
  render();
}

function addShutdown() {
  const list = blocks();
  host.setShutdown(day, list.length ? Math.min(list[list.length - 1][1], LAST_MINUTE) : SHUTDOWN_DEFAULT);
  selectShutdown(true);
  $("day-editor-shutdown-at").focus();
}

function deleteShutdown() {
  shutdownSelected = false;
  host.setShutdown(day, null);
  render();
  $("day-editor-day").focus();
}

/** The line dragged to `minute`, on the step, within the day. */
function moveShutdown(minute) {
  host.setShutdown(day, Math.min(Math.max(Math.round(minute / STEP) * STEP, 0), LAST_MINUTE));
}

function addBlock() {
  const list = blocks();
  const last = list.length ? list[list.length - 1][1] : null;
  const start = last === null ? FIRST_START : Math.min(last + 60, DAY_MINUTES - 60);
  const next = apply(place(list, start));
  if (!next) return;
  select(newIndex(list, next));
  $("day-editor-start").focus();
}

function deleteSelected() {
  if (selected === null) return;
  const list = blocks();
  const index = selected;
  selected = null;
  say("");
  host.setBlocks(day, list.filter((_, i) => i !== index));
  render();
  $("day-editor-day").focus();
}

/** The times picked in the edit row. */
function picked() {
  if (selected === null) return;
  const start = Number($("day-editor-start").value);
  const end = Number($("day-editor-end").value);
  const next = apply(setExact(blocks(), selected, start, end));
  if (next) selected = next.findIndex(([s, e]) => s === start && e === end);
  render();
}

// ---- Pointer ----

/** What a press at this point takes: a block's edge, a block to move, or free time. */
function grabbed(clientY, touch) {
  const reach = ((touch ? EDGE_PX.touch : EDGE_PX.mouse) / hourPx) * 60;
  return grabAt(blocks(), ((clientY - $("day-editor-day").getBoundingClientRect().top) / hourPx) * 60, reach);
}

function onDown(event) {
  if (press || event.button !== 0) return;
  if (event.target.closest(".day-shutdown")) {
    press = { id: event.pointerId, x: event.clientX, y: event.clientY, lastY: event.clientY, shutdown: true, index: null, kind: null, frame: 0 };
    $("day-editor-day").setPointerCapture(event.pointerId);
    return;
  }
  const list = blocks();
  const grab = grabbed(event.clientY, event.pointerType === "touch");
  const minute = minuteAt(event.clientY);
  const index = grab?.index ?? null;
  press = {
    id: event.pointerId, x: event.clientX, y: event.clientY, lastY: event.clientY,
    origin: list, index, edge: grab?.edge ?? null,
    anchor: minute, grab: index === null ? 0 : minute - list[index][0], kind: null, frame: 0,
  };
  $("day-editor-day").setPointerCapture(event.pointerId);
}

function begin(kind) {
  press.kind = kind;
  if (kind === "shutdown") {
    selected = null;
    shutdownSelected = true;
  }
  if (press.index !== null) selected = press.index;
  drag();
  // Only a column taller than its box scrolls; then a drag near its top or bottom scrolls it.
  const scroll = () => {
    if (!press) return;
    const box = $("day-editor-scroll").getBoundingClientRect();
    const over = press.lastY < box.top + SCROLL_EDGE_PX ? press.lastY - (box.top + SCROLL_EDGE_PX)
      : press.lastY > box.bottom - SCROLL_EDGE_PX ? press.lastY - (box.bottom - SCROLL_EDGE_PX) : 0;
    if (over) {
      const before = $("day-editor-scroll").scrollTop;
      $("day-editor-scroll").scrollTop += Math.round(over / 3);
      if ($("day-editor-scroll").scrollTop !== before) drag();
    }
    press.frame = requestAnimationFrame(scroll);
  };
  press.frame = requestAnimationFrame(scroll);
}

/** The press's change, worked out from the blocks as they were when it began. */
function drag() {
  const minute = minuteAt(press.lastY);
  if (press.kind === "shutdown") {
    moveShutdown(minute);
    render();
    return;
  }
  const { origin, index } = press;
  const result = press.kind === "move" ? move(origin, index, minute - press.grab)
    : press.kind === "resize" ? resize(origin, index, press.edge, minute)
    : create(origin, press.anchor, minute);
  const next = apply(result);
  if (next && press.kind === "create") selected = newIndex(origin, next);
  render();
}

function onMove(event) {
  if (!press) {
    if (event.pointerType === "mouse") $("day-editor-day").classList.toggle("near-edge", Boolean(grabbed(event.clientY, false)?.edge));
    return;
  }
  if (event.pointerId !== press.id) return;
  press.lastY = event.clientY;
  if (press.kind === null) {
    if (Math.hypot(event.clientX - press.x, event.clientY - press.y) <= DRAG_PX) return;
    begin(press.shutdown ? "shutdown" : press.index === null ? "create" : press.edge ? "resize" : "move");
    return;
  }
  drag();
}

function finish() {
  cancelAnimationFrame(press.frame);
  press = null;
}

function onUp(event) {
  if (!press || event.pointerId !== press.id) return;
  const { kind, index, origin, anchor, shutdown } = press;
  finish();
  // A tap on the shutdown line selects it, or lets it go.
  if (kind === null && shutdown) return selectShutdown(!shutdownSelected);
  if (kind === null) {
    // A click or a tap: select the block, let go of it, or put a two-hour block on free time.
    if (index !== null) return select(index === selected ? null : index);
    const next = apply(place(origin, anchor));
    if (next) select(newIndex(origin, next));
    return;
  }
  render();
}

function onCancel(event) {
  if (!press || event.pointerId !== press.id) return;
  finish();
  render();
}

// ---- Opening and closing ----

function show() {
  const dialog = $("day-editor");
  // Beside the settings on a wide window, so both stay usable; over them otherwise.
  if (WIDE.matches) dialog.show();
  else dialog.showModal();
  document.body.classList.toggle("day-open", WIDE.matches);
}

export function openDayEditor(key) {
  day = key;
  selected = null;
  shutdownSelected = false;
  say("");
  if (!$("day-editor").open) show();
  fit();
  render();
  scrollToStart();
}

function goTo(key) {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(key)) return;
  openDayEditor(key);
}

export function closeDayEditor() {
  if ($("day-editor").open) $("day-editor").close();
}

/** Draws the editor again from the plan, after anything changed it. */
export function refreshDayEditor() {
  if (press?.kind) return;
  render();
}

export function initDayEditor(options) {
  host = options;
  const dialog = $("day-editor");
  const column = $("day-editor-day");
  const hours = $("day-editor-hours");
  for (let hour = 0; hour <= 24; hour++) {
    const line = el("div", "day-hour");
    line.dataset.hour = String(hour);
    line.append(el("span", "", `${String(hour).padStart(2, "0")}:00`));
    hours.append(line);
  }
  column.addEventListener("pointerdown", onDown);
  column.addEventListener("pointermove", onMove);
  column.addEventListener("pointerup", onUp);
  column.addEventListener("pointercancel", onCancel);
  column.addEventListener("pointerleave", () => column.classList.remove("near-edge"));
  column.addEventListener("contextmenu", (event) => event.preventDefault());
  // Keyboard: Enter selects a block and goes to its times; Delete or Backspace deletes it.
  column.addEventListener("click", (event) => {
    if (event.detail === 0 && event.target.closest(".day-shutdown")) {
      selectShutdown(true);
      $("day-editor-shutdown-at").focus();
      return;
    }
    const node = event.target.closest(".day-block");
    if (!node || event.detail !== 0) return;
    select(Number(node.dataset.index));
    $("day-editor-start").focus();
  });
  column.addEventListener("keydown", (event) => {
    if (event.target.closest(".day-shutdown") && (event.key === "Delete" || event.key === "Backspace")) {
      event.preventDefault();
      deleteShutdown();
      return;
    }
    const node = event.target.closest(".day-block");
    if (!node || (event.key !== "Delete" && event.key !== "Backspace")) return;
    event.preventDefault();
    selected = Number(node.dataset.index);
    deleteSelected();
  });
  $("day-editor-start").addEventListener("change", picked);
  $("day-editor-end").addEventListener("change", picked);
  $("day-editor-delete").addEventListener("click", deleteSelected);
  $("day-editor-add").addEventListener("click", addBlock);
  $("day-editor-shutdown-add").addEventListener("click", addShutdown);
  $("day-editor-shutdown-delete").addEventListener("click", deleteShutdown);
  $("day-editor-shutdown-at").addEventListener("change", () => {
    host.setShutdown(day, Number($("day-editor-shutdown-at").value));
    render();
  });
  $("day-editor-remove").addEventListener("click", () => {
    selected = null;
    shutdownSelected = false;
    say("");
    host.setShutdown(day, null);
    host.setBlocks(day, []);
  });
  $("day-editor-prev").addEventListener("click", () => goTo(shiftDay(day, -1)));
  $("day-editor-next").addEventListener("click", () => goTo(shiftDay(day, 1)));
  $("day-editor-date").addEventListener("change", () => goTo($("day-editor-date").value));
  $("day-editor-close").addEventListener("click", closeDayEditor);
  $("day-editor-discard").addEventListener("click", () => host.discard());
  // Opened beside the page there is no backdrop, so Esc is handled here.
  dialog.addEventListener("keydown", (event) => {
    if (event.key === "Escape" && !dialog.matches(":modal")) {
      event.preventDefault();
      closeDayEditor();
    }
  });
  dialog.addEventListener("close", () => {
    document.body.classList.remove("day-open");
    if (press) finish();
    selected = null;
    shutdownSelected = false;
  });
  // The window, or the rows under the column (a problem line, Discard), changing its room.
  new ResizeObserver(() => {
    if (!dialog.open || press?.kind) return;
    fit();
    render();
  }).observe($("day-editor-scroll"));
  // The window crossing the wide width while open: the editor moves beside or over the page.
  WIDE.addEventListener("change", () => {
    if (!dialog.open) return;
    const keep = selected;
    dialog.close();
    show();
    selected = keep;
    fit();
    render();
  });
}

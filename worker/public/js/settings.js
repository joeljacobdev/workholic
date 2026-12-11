// The account facts and, inside the Mac app, the "This Mac" panel.
import { $, app, formatDuration, macBridge, tellMac } from "./core.js";
import { renderPlan } from "./plan.js";

export function renderAccount() {
  $("set-username").textContent = app.settings.username;
  $("set-timezone").textContent = app.settings.timezone;
  $("set-idle").textContent = formatDuration(app.settings.idle_threshold_ms);
  renderPlan();
}

// ---- Inside the Mac app ----
// There the "This Mac" panel holds the settings that live on that Mac, and logging out logs the Mac out.

function renderMac(state) {
  if (!macBridge || !state) return;
  $("mac-panel").hidden = false;
  $("mac-login").checked = Boolean(state.openAtLogin);
  $("mac-login-note").hidden = !state.openAtLoginNeedsApproval;
  $("mac-lock").checked = Boolean(state.pauseLocks);
  // Not while it is being typed in: the Mac's answer would undo the digits typed so far.
  if (document.activeElement !== $("mac-wait")) $("mac-wait").value = state.pauseWait ?? 30;
  $("mac-version").textContent = state.version ?? "";
  $("mac-version-row").hidden = !state.version;
}

export function initSettings() {
  if (!macBridge) return;
  window.workholicMac = { update: renderMac };
  $("logout").textContent = "Log Out of This Mac";
  $("mac-login").addEventListener("change", (event) => tellMac("openAtLogin", event.target.checked));
  $("mac-lock").addEventListener("change", (event) => tellMac("pauseLocks", event.target.checked));
  // Stored when the field is left or Return is pressed; an empty or out-of-range value is put back.
  $("mac-wait").addEventListener("change", (event) => {
    const seconds = Number(event.target.value);
    if (event.target.value === "" || !Number.isInteger(seconds) || seconds < 0 || seconds > 3600) {
      event.target.value = window.workholicMacState?.pauseWait ?? 30;
      return;
    }
    if (window.workholicMacState) window.workholicMacState.pauseWait = seconds;
    tellMac("pauseWait", seconds);
  });
  renderMac(window.workholicMacState);
}

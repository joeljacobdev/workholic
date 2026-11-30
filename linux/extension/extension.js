// Workholic's hands inside GNOME Shell. It holds no rules: the Workholic app decides what to show and
// when; this extension reports the desktop's state, draws what it is told and reports button presses.
//
// D-Bus contract (session bus; every argument is a string of JSON so `gdbus call` can send it):
//   name tech.joeljacob.Workholic.Shell, object /tech/joeljacob/Workholic/Shell, same interface name.
//
//   State() -> s     {"idle_ms": int, "locked": bool, "display_on": bool,
//                     "app_id": string|null, "app_name": string|null}
//   Show(s spec)     {"id": string, "kind": "cover"|"dialog", "title": string, "lines": [string],
//                     "since_ms": int|null, "elapsed_label": string|null, "countdown_ms": int|null,
//                     "fields": [{"id", "label", "secret": bool}], "buttons": [{"id", "label", "default": bool}],
//                     "error": string|null}
//                    A cover is dark and full screen on every monitor; a dialog is a box on the primary monitor.
//                    Both take the keyboard and pointer until hidden. since_ms is a Unix time in ms: the
//                    clock reads "<elapsed_label> 12:34" counting up from it. countdown_ms is the time left
//                    when Show is called: the clock reads "4:59" counting down. Show with an id already
//                    shown updates it in place; typed text is kept while the fields stay the same.
//                    Enter presses the default button, Escape the button with id "cancel".
//   Hide(s id)
//   SetMenu(s menu)  {"label": string|null, "fraction": number|null, "lines": [string],
//                     "items": [{"id", "label", "checked": bool|null, "enabled": bool, "items": [...]|null}],
//                     "separators_before": [item id]|null}
//                    The top-bar item (gauge icon of today's fraction + label) appears on the first SetMenu.
//                    lines are greyed rows at the top; nested items make a submenu; checked != null
//                    makes a check item.
//   signal Pressed(s source_id, s button_id, s fields_json)
//                    A cover or dialog button (source = its id, fields = {field id: text}), or a menu
//                    item (source "menu", fields "{}").
//
// If no method is called for 90 seconds (the app calls State() every 20 s), every cover, dialog and the
// top-bar item are removed, so a dead app never leaves the screen covered. While the screen is locked
// they are hidden and let go of the keyboard; they come back on unlock.

import Cairo from 'cairo';
import Clutter from 'gi://Clutter';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import Shell from 'gi://Shell';
import St from 'gi://St';

import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import * as PanelMenu from 'resource:///org/gnome/shell/ui/panelMenu.js';
import * as PopupMenu from 'resource:///org/gnome/shell/ui/popupMenu.js';

import {Surface} from './surface.js';

const BUS_NAME = 'tech.joeljacob.Workholic.Shell';
const OBJECT_PATH = '/tech/joeljacob/Workholic/Shell';
const SILENCE_SECONDS = 90;

const INTERFACE = `<node><interface name="${BUS_NAME}">
  <method name="State"><arg type="s" direction="out" name="state"/></method>
  <method name="Show"><arg type="s" direction="in" name="spec"/></method>
  <method name="Hide"><arg type="s" direction="in" name="id"/></method>
  <method name="SetMenu"><arg type="s" direction="in" name="menu"/></method>
  <signal name="Pressed">
    <arg type="s" name="source_id"/><arg type="s" name="button_id"/><arg type="s" name="fields_json"/>
  </signal>
</interface></node>`;

export default class WorkholicExtension extends Extension {
    enable() {
        this._surfaces = new Map();
        this._indicator = null;
        this._menuJson = null;
        this._silence = 0;
        this._dbus = Gio.DBusExportedObject.wrapJSObject(INTERFACE, this);
        this._dbus.export(Gio.DBus.session, OBJECT_PATH);
        this._nameId = Gio.bus_own_name_on_connection(Gio.DBus.session, BUS_NAME,
            Gio.BusNameOwnerFlags.NONE, null, null);

        // The display's power-save mode is only published on Mutter's D-Bus interface.
        this._cancellable = new Gio.Cancellable();
        this._displayConfig = null;
        Gio.DBusProxy.new_for_bus(Gio.BusType.SESSION, Gio.DBusProxyFlags.DO_NOT_AUTO_START, null,
            'org.gnome.Mutter.DisplayConfig', '/org/gnome/Mutter/DisplayConfig',
            'org.gnome.Mutter.DisplayConfig', this._cancellable, (_source, result) => {
                try {
                    this._displayConfig = Gio.DBusProxy.new_for_bus_finish(result);
                } catch (e) {
                    if (!e.matches(Gio.IOErrorEnum, Gio.IOErrorEnum.CANCELLED))
                        console.warn(`Workholic: no display power state: ${e.message}`);
                }
            });

        Main.sessionMode.connectObject('updated', () => this._syncLock(), this);
        Main.layoutManager.connectObject('monitors-changed',
            () => this._surfaces.forEach(surface => surface.redraw()), this);
    }

    disable() {
        Main.sessionMode.disconnectObject(this);
        Main.layoutManager.disconnectObject(this);
        this._cancellable.cancel();
        this._displayConfig = null;
        if (this._silence)
            GLib.source_remove(this._silence);
        this._silence = 0;
        this._removeAll();
        Gio.bus_unown_name(this._nameId);
        this._dbus.unexport();
        this._dbus = null;
    }

    // D-Bus methods, called by the Workholic app.

    State() {
        this._heard();
        const app = Shell.WindowTracker.get_default().focus_app;
        const powerSave = this._displayConfig?.get_cached_property('PowerSaveMode')?.unpack();
        return JSON.stringify({
            idle_ms: global.backend.get_core_idle_monitor().get_idletime(),
            locked: Main.screenShield?.locked ?? false,
            display_on: powerSave == null || powerSave === 0,
            app_id: app?.get_id() ?? null,
            app_name: app?.get_name() ?? null,
        });
    }

    Show(json) {
        this._heard();
        const spec = JSON.parse(json);
        if (typeof spec.id !== 'string')
            throw new Error('Show needs a spec with a string "id"');
        const shown = this._surfaces.get(spec.id);
        if (shown)
            shown.update(spec);
        else
            this._surfaces.set(spec.id, new Surface(spec, this._emitPressed.bind(this), !this._locked()));
    }

    Hide(id) {
        this._heard();
        this._surfaces.get(id)?.destroy();
        this._surfaces.delete(id);
    }

    SetMenu(json) {
        this._heard();
        if (json === this._menuJson)
            return;
        const menu = JSON.parse(json);
        this._menuJson = json;
        if (!this._indicator)
            this._addIndicator();
        this._label.text = menu.label ?? '';
        this._label.visible = Boolean(menu.label);
        this._fraction = menu.fraction ?? null;
        this._gauge.queue_repaint();

        const popup = this._indicator.menu;
        popup.removeAll();
        // Not reactive: the theme greys them as information rows.
        for (const line of menu.lines ?? [])
            popup.addMenuItem(new PopupMenu.PopupMenuItem(line, {reactive: false, can_focus: false}));
        if (menu.lines?.length && menu.items?.length)
            popup.addMenuItem(new PopupMenu.PopupSeparatorMenuItem());
        this._addItems(popup, menu.items ?? [], new Set(menu.separators_before ?? []));
    }

    // The rest.

    _emitPressed(source, button, fields) {
        this._dbus?.emit_signal('Pressed', new GLib.Variant('(sss)', [source, button, fields]));
    }

    /** Restarts the 90 s wait after which a silent app's covers and menu are removed. */
    _heard() {
        if (this._silence)
            GLib.source_remove(this._silence);
        this._silence = GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT, SILENCE_SECONDS, () => {
            this._silence = 0;
            console.log('Workholic: the app has been silent for 90 s; removing its covers and menu');
            this._removeAll();
            return GLib.SOURCE_REMOVE;
        });
    }

    _removeAll() {
        this._surfaces.forEach(surface => surface.destroy());
        this._surfaces.clear();
        this._indicator?.destroy();
        this._indicator = null;
        this._menuJson = null;
    }

    _locked() {
        return Main.sessionMode.isLocked;
    }

    _syncLock() {
        const locked = this._locked();
        this._surfaces.forEach(surface => surface.setActive(!locked));
        if (this._indicator) {
            this._indicator.menu.close();
            this._indicator.container.visible = !locked;
        }
    }

    _addIndicator() {
        this._indicator = new PanelMenu.Button(0.0, 'Workholic', false);
        const box = new St.BoxLayout({style_class: 'panel-status-menu-box'});
        this._gauge = new St.DrawingArea({style_class: 'workholic-gauge', y_align: Clutter.ActorAlign.CENTER});
        this._gauge.connect('repaint', area => this._drawGauge(area));
        this._label = new St.Label({style_class: 'workholic-label', y_align: Clutter.ActorAlign.CENTER});
        box.add_child(this._gauge);
        box.add_child(this._label);
        this._indicator.add_child(box);
        Main.panel.addToStatusArea('workholic', this._indicator);
        this._indicator.container.visible = !this._locked();
    }

    /** The Mac menu-bar gauge: a faint ring, an arc for today's share of the budget, a center dot. */
    _drawGauge(area) {
        const cr = area.get_context();
        const [width, height] = area.get_surface_size();
        const unit = Math.min(width, height) / 18;
        const [x, y] = [width / 2, height / 2];
        const color = area.get_theme_node().get_foreground_color();
        cr.setSourceColor(color);
        cr.setLineWidth(2.2 * unit);

        cr.pushGroup();
        cr.arc(x, y, 6.5 * unit, 0, 2 * Math.PI);
        cr.stroke();
        cr.popGroupToSource();
        cr.paintWithAlpha(0.3);

        cr.setSourceColor(color);
        const sweep = Math.min(Math.max(this._fraction ?? 0.7, 0), 1);
        if (sweep > 0.005) {
            cr.setLineCap(sweep >= 1 ? Cairo.LineCap.BUTT : Cairo.LineCap.ROUND);
            cr.arc(x, y, 6.5 * unit, -Math.PI / 2, -Math.PI / 2 + 2 * Math.PI * sweep);
            cr.stroke();
        }
        cr.arc(x, y, 1.6 * unit, 0, 2 * Math.PI);
        cr.fill();
        cr.$dispose();
    }

    _addItems(menu, items, separatorsBefore) {
        // Where some items can be checked, the others keep the check's space so the labels line up.
        const unchecked = items.some(info => info.checked != null) ? PopupMenu.Ornament.NONE : null;
        for (const info of items) {
            if (separatorsBefore.has(info.id))
                menu.addMenuItem(new PopupMenu.PopupSeparatorMenuItem());
            let item;
            if (info.items) {
                item = new PopupMenu.PopupSubMenuMenuItem(info.label);
                this._addItems(item.menu, info.items, separatorsBefore);
            } else {
                item = new PopupMenu.PopupMenuItem(info.label);
                const ornament = info.checked ? PopupMenu.Ornament.CHECK : unchecked;
                if (ornament != null)
                    item.setOrnament(ornament);
                item.connect('activate', () => this._emitPressed('menu', info.id, '{}'));
            }
            item.setSensitive(info.enabled !== false);
            menu.addMenuItem(item);
        }
    }
}

// One cover or dialog, drawn from the spec Workholic last sent for its id (see the contract at the top
// of extension.js). It decides nothing: it draws, ticks its clock and reports which button was pressed.

import Clutter from 'gi://Clutter';
import GLib from 'gi://GLib';
import Shell from 'gi://Shell';
import St from 'gi://St';

import * as Main from 'resource:///org/gnome/shell/ui/main.js';

const ENTER_KEYS = [Clutter.KEY_Return, Clutter.KEY_KP_Enter, Clutter.KEY_ISO_Enter];

/** 754 s -> "12:34", 4000 s -> "1:06:40". */
function clock(seconds) {
    const s = Math.max(0, seconds);
    const pad = n => String(n).padStart(2, '0');
    const h = Math.floor(s / 3600), m = Math.floor(s % 3600 / 60);
    return h ? `${h}:${pad(m)}:${pad(s % 60)}` : `${m}:${pad(s % 60)}`;
}

function label(text, styleClass) {
    const result = new St.Label({text, style_class: styleClass, x_align: Clutter.ActorAlign.CENTER});
    result.clutter_text.line_wrap = true;
    return result;
}

function column(children, styleClass) {
    const box = new St.BoxLayout({orientation: Clutter.Orientation.VERTICAL, style_class: styleClass});
    children.forEach(child => box.add_child(child));
    return box;
}

export class Surface {
    /** `onPress(sourceId, buttonId, fieldsJson)`; `active` is false while the screen is locked. */
    constructor(spec, onPress, active) {
        this._onPress = onPress;
        this._entries = new Map();
        this._fieldsKey = null;
        this._grab = null;
        this._timer = 0;
        this._root = new St.Widget({
            reactive: true,
            constraints: new Clutter.BindConstraint({source: global.stage, coordinate: Clutter.BindCoordinate.ALL}),
        });
        this._root.connect('key-press-event', (_actor, event) => this._onKey(event));
        global.focus_manager.add_group(this._root);
        Main.layoutManager.modalDialogGroup.add_child(this._root);
        this.update(spec);
        this.setActive(active);
    }

    update(spec) {
        const fieldsKey = JSON.stringify(spec.fields ?? []);
        const texts = new Map();
        let focusId = null;
        if (fieldsKey === this._fieldsKey) {
            for (const [id, entry] of this._entries) {
                texts.set(id, entry.text);
                if (global.stage.key_focus === entry.clutter_text)
                    focusId = id;
            }
        }
        this.spec = spec;
        this._fieldsKey = fieldsKey;
        this._countdownEnd = spec.countdown_ms != null ? Date.now() + spec.countdown_ms : null;
        this.redraw();
        for (const [id, text] of texts)
            this._entries.get(id)?.set_text(text);
        if (this._grab)
            this._focus(focusId);
    }

    /** Builds the content again, e.g. after an update or when monitors change. */
    redraw() {
        const cover = this.spec.kind === 'cover';
        this._root.style_class = cover ? 'workholic-cover' : 'workholic-backdrop';
        this._root.destroy_all_children();
        this._entries = new Map();
        this._buttons = new Map();
        this._clocks = [];
        const primary = Main.layoutManager.primaryMonitor;
        for (const monitor of Main.layoutManager.monitors) {
            if (cover)
                this._root.add_child(this._coverOn(monitor, monitor === primary));
            else if (monitor === primary)
                this._root.add_child(this._dialogOn(monitor));
        }
        this._tick();
        if (this._clocks.length && !this._timer) {
            this._timer = GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT, 1, () => {
                this._tick();
                return GLib.SOURCE_CONTINUE;
            });
        } else if (!this._clocks.length && this._timer) {
            GLib.source_remove(this._timer);
            this._timer = 0;
        }
    }

    /** Shown and holding the keyboard and pointer, or hidden and letting go (while the screen is locked). */
    setActive(active) {
        this._root.visible = active;
        if (active && !this._grab) {
            // A cover blocks every shell shortcut (Alt+Tab, Super, hot corner); a dialog acts like the shell's own.
            this._grab = Main.pushModal(this._root, {
                actionMode: this.spec.kind === 'cover' ? Shell.ActionMode.NONE : Shell.ActionMode.SYSTEM_MODAL,
            });
            this._focus(null);
        } else if (!active && this._grab) {
            Main.popModal(this._grab);
            this._grab = null;
        }
    }

    destroy() {
        if (this._timer)
            GLib.source_remove(this._timer);
        this._timer = 0;
        this.setActive(false);
        this._root.destroy();
    }

    _coverOn(monitor, controls) {
        const {top, bottom} = this._parts(controls, false);
        const middle = column(top, 'workholic-cover-middle');
        middle.set({x_align: Clutter.ActorAlign.CENTER, y_align: Clutter.ActorAlign.CENTER, y_expand: true});
        const foot = column(bottom, 'workholic-cover-foot');
        foot.x_align = Clutter.ActorAlign.CENTER;
        const screen = column([middle, foot], 'workholic-cover-screen');
        screen.set({x: monitor.x, y: monitor.y, width: monitor.width, height: monitor.height});
        return screen;
    }

    _dialogOn(monitor) {
        const {top, bottom} = this._parts(true, true);
        const buttons = bottom.pop();
        const content = column([column(top, 'message-dialog-content'), ...bottom], 'modal-dialog-content-box');
        const dialog = column([content, buttons], 'modal-dialog workholic-dialog');
        dialog.set({x_align: Clutter.ActorAlign.CENTER, y_align: Clutter.ActorAlign.CENTER});
        return new St.Bin({child: dialog, x: monitor.x, y: monitor.y, width: monitor.width, height: monitor.height});
    }

    /** Title, lines and clock on top; fields, error and buttons below (only where `controls`). */
    _parts(controls, dialog) {
        const spec = this.spec;
        const top = [label(spec.title ?? '', dialog ? 'message-dialog-title' : 'workholic-title')];
        for (const line of spec.lines ?? [])
            top.push(label(line, dialog ? 'message-dialog-description' : 'workholic-line'));
        if (spec.since_ms != null || spec.countdown_ms != null) {
            const time = label('', 'workholic-clock');
            this._clocks.push(time);
            top.push(time);
        }
        if (!controls)
            return {top, bottom: []};

        const bottom = [];
        for (const field of spec.fields ?? []) {
            const entry = new St.Entry({
                style_class: 'workholic-field', hint_text: field.label, can_focus: true, x_expand: true,
            });
            if (field.secret)
                entry.clutter_text.set_password_char('●');
            entry.clutter_text.connect('activate', () => this._pressDefault());
            this._entries.set(field.id, entry);
            bottom.push(entry);
        }
        if (spec.error)
            bottom.push(label(spec.error, 'workholic-error'));
        const row = new St.BoxLayout({
            style_class: dialog ? 'modal-dialog-button-box' : 'workholic-cover-buttons',
            orientation: dialog ? Clutter.Orientation.HORIZONTAL : Clutter.Orientation.VERTICAL,
            x_expand: true,
        });
        for (const info of spec.buttons ?? []) {
            const button = new St.Button({
                label: info.label,
                style_class: dialog ? 'modal-dialog-button' : 'workholic-cover-button',
                can_focus: true,
                reactive: true,
                x_expand: true,
            });
            if (info.default)
                button.add_style_pseudo_class('default');
            button.connect('clicked', () => this._press(info.id));
            this._buttons.set(info.id, button);
            row.add_child(button);
        }
        bottom.push(row);
        return {top, bottom};
    }

    _tick() {
        const spec = this.spec;
        let text = '';
        if (this._countdownEnd != null) {
            text = clock(Math.ceil((this._countdownEnd - Date.now()) / 1000));
        } else if (spec.since_ms != null) {
            const elapsed = clock(Math.floor((Date.now() - spec.since_ms) / 1000));
            text = spec.elapsed_label ? `${spec.elapsed_label} ${elapsed}` : elapsed;
        }
        for (const time of this._clocks)
            time.text = text;
    }

    _focus(fieldId) {
        const entry = this._entries.get(fieldId) ?? this._entries.values().next().value;
        const defaultId = (this.spec.buttons ?? []).find(b => b.default)?.id;
        (entry ?? this._buttons.get(defaultId) ?? this._root).grab_key_focus();
    }

    _onKey(event) {
        const key = event.get_key_symbol();
        if (ENTER_KEYS.includes(key))
            return this._pressDefault();
        if (key === Clutter.KEY_Escape && this._buttons.has('cancel'))
            return this._press('cancel');
        if (global.focus_manager.navigate_from_event(event))
            return Clutter.EVENT_STOP;
        return Clutter.EVENT_PROPAGATE;
    }

    _pressDefault() {
        const info = (this.spec.buttons ?? []).find(b => b.default);
        return info ? this._press(info.id) : Clutter.EVENT_PROPAGATE;
    }

    _press(buttonId) {
        const fields = {};
        for (const [id, entry] of this._entries)
            fields[id] = entry.text;
        this._onPress(this.spec.id, buttonId, JSON.stringify(fields));
        return Clutter.EVENT_STOP;
    }
}

// Ricochet Shell: the Ricochet OS look for GNOME Shell.
//
// Most of the work is stylesheet.css (loaded automatically while the
// extension is enabled). This file adds the Ricochet menu to the top bar in
// normal sessions; on the login and lock screens only the styling applies.
import GObject from 'gi://GObject';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import St from 'gi://St';

import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import * as PanelMenu from 'resource:///org/gnome/shell/ui/panelMenu.js';
import * as PopupMenu from 'resource:///org/gnome/shell/ui/popupMenu.js';
import * as Util from 'resource:///org/gnome/shell/misc/util.js';
import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import {ExtensionState} from 'resource:///org/gnome/shell/misc/extensionUtils.js';

const LOGO = '/usr/share/icons/hicolor/scalable/apps/ricochet.svg';
const DASH_TO_PANEL = 'dash-to-panel@jderose9.github.com';

const RicochetMenu = GObject.registerClass(
class RicochetMenu extends PanelMenu.Button {
    _init() {
        super._init(0.0, 'Ricochet OS');
        this.add_style_class_name('ricochet-menu-button');
        this.add_child(new St.Icon({
            gicon: Gio.icon_new_for_string(LOGO),
            style_class: 'system-status-icon ricochet-logo',
        }));

        const header = new PopupMenu.PopupMenuItem('Ricochet OS', {reactive: false});
        header.add_style_class_name('ricochet-menu-header');
        this.menu.addMenuItem(header);

        this._item('Ricochet Hub', ['ricochet-hub']);
        this._item('Desktop Layout', ['ricochet-hub', '--page', 'layout']);
        this._item('Graphics & Driver', ['ricochet-hub', '--page', 'graphics']);
        this.menu.addMenuItem(new PopupMenu.PopupSeparatorMenuItem());
        this._item('Settings', ['gnome-control-center']);
        this._item('Software & Updates', ['gnome-software', '--mode', 'updates']);
        this._item('System Monitor', ['gnome-system-monitor']);
        this._item('About This PC', ['gnome-control-center', 'system']);
    }

    _item(label, argv) {
        const item = new PopupMenu.PopupMenuItem(label);
        item.connect('activate', () => {
            try {
                Util.spawn(argv);
            } catch (e) {
                logError(e, `Ricochet Shell: could not start ${argv[0]}`);
            }
        });
        this.menu.addMenuItem(item);
    }
});

export default class RicochetShellExtension extends Extension {
    enable() {
        // Ricochet OS is dark only (color-scheme is locked), so GNOME's
        // "Dark Style" quick toggle would do nothing: hide it everywhere.
        this._hideDarkStyleToggle();

        // Login/lock screens: styling only.
        if (Main.sessionMode.isGreeter || Main.sessionMode.isLocked)
            return;

        this._menu = new RicochetMenu();
        Main.panel.addToStatusArea('ricochet-menu', this._menu, 0, 'left');

        // In the Ricochet Windows layout ArcMenu already shows the Ricochet logo as
        // its start button, so hide ours there to avoid two logos.
        this._extSignal = Main.extensionManager.connect('extension-state-changed',
            () => this._syncVisibility());
        this._syncVisibility();
    }

    _syncVisibility() {
        if (!this._menu)
            return;
        const dtp = Main.extensionManager.lookup(DASH_TO_PANEL);
        const windowsLayout = dtp?.state === ExtensionState.ACTIVE;
        this._menu.container.visible = !windowsLayout;
    }

    // The quick settings indicators are created asynchronously at startup,
    // so wait (briefly) for GNOME's dark mode indicator to exist.
    _hideDarkStyleToggle() {
        let tries = 0;
        const hide = () => {
            const darkMode = Main.panel.statusArea.quickSettings?._darkMode;
            if (!darkMode)
                return ++tries < 50 ? GLib.SOURCE_CONTINUE : GLib.SOURCE_REMOVE;
            this._hiddenToggles = darkMode.quickSettingsItems;
            this._hiddenToggles.forEach(item => item.hide());
            this._hideId = 0;
            return GLib.SOURCE_REMOVE;
        };
        if (hide() === GLib.SOURCE_CONTINUE)
            this._hideId = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 200, hide);
    }

    disable() {
        if (this._hideId) {
            GLib.source_remove(this._hideId);
            this._hideId = 0;
        }
        this._hiddenToggles?.forEach(item => item.show());
        this._hiddenToggles = null;

        if (this._extSignal) {
            Main.extensionManager.disconnect(this._extSignal);
            this._extSignal = null;
        }
        this._menu?.destroy();
        this._menu = null;
    }
}

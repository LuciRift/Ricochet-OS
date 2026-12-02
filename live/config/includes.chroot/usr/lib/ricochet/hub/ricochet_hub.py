#!/usr/bin/python3
"""Ricochet Hub: welcome and control centre for Ricochet OS.

Pages: Welcome, Layout, Wallpaper, Graphics, Gaming, Privacy, Updates.
Opens once on first login (--first-run) and from the app grid any time.
"""
import glob
import os
import shutil
import subprocess
import sys
import threading

import gi

gi.require_version("Gtk", "4.0")
gi.require_version("Adw", "1")
from gi.repository import Adw, Gdk, Gio, GLib, Gtk  # noqa: E402

APP_ID = "os.ricochet.Hub"
ASSETS = "/usr/share/ricochet/hub"
BACKGROUNDS = "/usr/share/backgrounds/ricochet"
LOGO = "/usr/share/icons/hicolor/scalable/apps/ricochet.svg"
MOK_KEY = "/var/lib/dkms/mok.pub"   # this machine's NVIDIA module-signing key
STATE_DIR = os.path.join(GLib.get_user_config_dir(), "ricochet")
WELCOMED = os.path.join(STATE_DIR, "hub-welcomed")

WALLPAPERS = [
    ("ricochet", "Ricochet"),
    ("velocity", "Velocity"),
    ("rebound", "Rebound"),
    ("nightgrid", "Nightgrid"),
]

# Colours come from libadwaita's dark palette (the same greys as Settings, Files
# and the system panels). Ricochet blue is only the accent: libadwaita derives
# the readable accent text colour (--accent-color) from --accent-bg-color.
# Radius scale: 999 pills, 12 rows, 18 cards. Spacing scale: 6/12/18/24/36.
CSS = """
:root { --accent-bg-color: #00318A; }
.ricochet-sidebar row { border-radius: 12px; margin: 2px 6px; padding: 8px 6px; }
.hero { border-radius: 18px; padding: 36px; }
.hero-title { font-size: 26pt; font-weight: 800; }
.hero-subtitle, .page-subtitle { font-size: 11.5pt; color: alpha(currentColor, 0.7); }
.page-title { font-size: 22pt; font-weight: 800; }
.choice-card { border-radius: 18px; padding: 12px; }
/* Selected card: keep the gray card colour (GTK would tint a checked toggle
   with the accent); the accent outline alone marks the choice. */
.choice-card:checked { background-color: var(--card-bg-color); background-image: none;
                       box-shadow: inset 0 0 0 2px var(--accent-color); }
.choice-card:checked:hover { background-image: image(alpha(currentColor, 0.03)); }
.choice-card picture { border-radius: 12px; }
.card-title { font-weight: 800; font-size: 13pt; }
.status-good { color: var(--success-color); }
.status-warn { color: var(--warning-color); }
.status-bad { color: var(--error-color); }
"""


def run(argv, timeout=15):
    """Run a command; return (exit code, stdout). Never raises."""
    try:
        p = subprocess.run(argv, capture_output=True, text=True, timeout=timeout)
        return p.returncode, p.stdout.strip()
    except (OSError, subprocess.SubprocessError):
        return 127, ""


def launch(argv):
    try:
        subprocess.Popen(argv, start_new_session=True,
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except OSError:
        pass


def app_info(desktop_id):
    """Gio.DesktopAppInfo for an installed app, or None (PyGObject raises on NULL)."""
    try:
        return Gio.DesktopAppInfo.new(desktop_id)
    except TypeError:
        return None


def launch_desktop(desktop_id):
    info = app_info(desktop_id)
    if info is not None:
        info.launch([], None)
        return True
    return False


def in_background(work, done):
    """Run work() in a thread, then done(result) on the main loop."""
    def target():
        result = work()
        GLib.idle_add(done, result)
    threading.Thread(target=target, daemon=True).start()


def heading(title, subtitle):
    box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)
    t = Gtk.Label(label=title, xalign=0)
    t.add_css_class("page-title")
    s = Gtk.Label(label=subtitle, xalign=0, wrap=True)
    s.add_css_class("page-subtitle")
    box.append(t)
    box.append(s)
    return box


def page_scroller(*children):
    box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=24,
                  margin_top=32, margin_bottom=32, margin_start=40, margin_end=40)
    for c in children:
        box.append(c)
    clamp = Adw.Clamp(maximum_size=980, child=box)
    return Gtk.ScrolledWindow(child=clamp, hscrollbar_policy=Gtk.PolicyType.NEVER)


class Hub(Adw.ApplicationWindow):
    PAGES = [
        ("welcome", "Welcome", "go-home-symbolic"),
        ("layout", "Desktop Layout", "view-grid-symbolic"),
        ("wallpaper", "Wallpaper", "preferences-desktop-wallpaper-symbolic"),
        ("graphics", "Graphics & Driver", "video-display-symbolic"),
        ("gaming", "Gaming", "input-gaming-symbolic"),
        ("privacy", "Privacy & Apps", "security-high-symbolic"),
        ("updates", "Updates", "software-update-available-symbolic"),
    ]

    def __init__(self, app, start_page="welcome"):
        super().__init__(application=app, title="Ricochet Hub")
        self.add_css_class("ricochet-hub")
        self.set_default_size(1120, 760)
        self.set_size_request(900, 620)

        self.stack = Gtk.Stack(transition_type=Gtk.StackTransitionType.SLIDE_UP_DOWN,
                               transition_duration=260)
        self.stack.add_named(self.build_welcome(), "welcome")
        self.stack.add_named(self.build_layout(), "layout")
        self.stack.add_named(self.build_wallpaper(), "wallpaper")
        self.stack.add_named(self.build_graphics(), "graphics")
        self.stack.add_named(self.build_gaming(), "gaming")
        self.stack.add_named(self.build_privacy(), "privacy")
        self.stack.add_named(self.build_updates(), "updates")

        # Sidebar
        self.sidebar_list = Gtk.ListBox(selection_mode=Gtk.SelectionMode.SINGLE)
        self.sidebar_list.add_css_class("navigation-sidebar")
        for name, title, icon in self.PAGES:
            row = Gtk.ListBoxRow()
            row.page_name = name
            row.page_title = title
            box = Gtk.Box(spacing=12, margin_start=6, margin_end=6)
            box.append(Gtk.Image(icon_name=icon))
            box.append(Gtk.Label(label=title, xalign=0))
            row.set_child(box)
            self.sidebar_list.append(row)
        self.sidebar_list.connect("row-selected", self.on_row_selected)

        brand = Gtk.Box(spacing=10, margin_start=16, margin_top=8, margin_bottom=8)
        logo = Gtk.Image.new_from_file(LOGO)
        logo.set_pixel_size(28)
        brand.append(logo)
        name = Gtk.Label(label="Ricochet Hub")
        name.add_css_class("heading")
        brand.append(name)

        side_header = Adw.HeaderBar(show_title=False)
        side_header.pack_start(brand)
        side_view = Adw.ToolbarView(content=Gtk.ScrolledWindow(child=self.sidebar_list))
        side_view.add_top_bar(side_header)
        side_view.add_css_class("ricochet-sidebar")
        sidebar_page = Adw.NavigationPage(title="Ricochet Hub", child=side_view)

        self.content_header = Adw.HeaderBar()
        content_view = Adw.ToolbarView(content=self.stack)
        content_view.add_top_bar(self.content_header)
        self.content_page = Adw.NavigationPage(title="Welcome", child=content_view)

        split = Adw.NavigationSplitView(sidebar=sidebar_page, content=self.content_page,
                                        min_sidebar_width=240, max_sidebar_width=280)
        self.toasts = Adw.ToastOverlay(child=split)
        self.set_content(self.toasts)
        self.show_page(start_page)

    # ---------------------------------------------------------------- nav
    def show_page(self, name):
        for row in self._rows():
            if row.page_name == name:
                self.sidebar_list.select_row(row)
                return

    def _rows(self):
        child = self.sidebar_list.get_first_child()
        while child is not None:
            if isinstance(child, Gtk.ListBoxRow):
                yield child
            child = child.get_next_sibling()

    def on_row_selected(self, _list, row):
        if row is None:
            return
        self.stack.set_visible_child_name(row.page_name)
        self.content_page.set_title(row.page_title)
        if row.page_name == "graphics":
            self.refresh_graphics()

    def toast(self, text):
        self.toasts.add_toast(Adw.Toast(title=text, timeout=3))

    # ------------------------------------------------------------ welcome
    def build_welcome(self):
        hero = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=14)
        hero.add_css_class("card")
        hero.add_css_class("hero")
        logo = Gtk.Image.new_from_file(LOGO)
        logo.set_pixel_size(72)
        logo.set_halign(Gtk.Align.START)
        title = Gtk.Label(label="Welcome to Ricochet OS", xalign=0, wrap=True)
        title.add_css_class("hero-title")
        sub = Gtk.Label(xalign=0, wrap=True,
                        label="Built for gaming, NVIDIA first. Pick your layout, check your "
                              "graphics driver and jump into your games.")
        sub.add_css_class("hero-subtitle")
        buttons = Gtk.Box(spacing=12, margin_top=10)
        go = Gtk.Button(label="Choose your layout")
        go.add_css_class("pill")
        go.add_css_class("suggested-action")
        go.connect("clicked", lambda *_: self.show_page("layout"))
        gfx = Gtk.Button(label="Check graphics")
        gfx.add_css_class("pill")
        gfx.connect("clicked", lambda *_: self.show_page("graphics"))
        buttons.append(go)
        buttons.append(gfx)
        for w in (logo, title, sub, buttons):
            hero.append(w)

        quick = Adw.PreferencesGroup(title="Get started")
        for title_, sub_, page in (
            ("Desktop Layout", "Ricochet GNOME or Ricochet Windows with a taskbar and start menu", "layout"),
            ("Wallpaper", "Four Ricochet wallpapers", "wallpaper"),
            ("Gaming", "Steam, Heroic, Lutris, Proton versions", "gaming"),
            ("Privacy & Apps", "Brave, Proton Mail, Proton Pass, Proton VPN", "privacy"),
        ):
            row = Adw.ActionRow(use_markup=False, activatable=True)
            row.set_title(title_)
            row.set_subtitle(sub_)
            row.add_suffix(Gtk.Image(icon_name="go-next-symbolic"))
            row.connect("activated", lambda _r, p=page: self.show_page(p))
            quick.add(row)
        return page_scroller(hero, quick)

    # ------------------------------------------------------------- layout
    def build_layout(self):
        current = run(["ricochet-layout", "status"])[1] or "gnome"
        cards = Gtk.Box(spacing=20, homogeneous=True)
        self.layout_buttons = {}
        group = None
        for key, title, desc in (
            ("gnome", "Ricochet GNOME", "Top bar and a floating dock. Overview with Super."),
            ("zorin", "Ricochet Windows", "Bottom taskbar with a start menu, Windows-like."),
        ):
            btn = Gtk.ToggleButton()
            btn.add_css_class("card")
            btn.add_css_class("choice-card")
            if group is None:
                group = btn
            else:
                btn.set_group(group)
            inner = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10)
            pic = Gtk.Picture.new_for_filename(f"{ASSETS}/layout-{key}.png")
            pic.set_content_fit(Gtk.ContentFit.CONTAIN)
            pic.set_size_request(-1, 180)
            t = Gtk.Label(label=title, xalign=0)
            t.add_css_class("card-title")
            d = Gtk.Label(label=desc, xalign=0, wrap=True)
            d.add_css_class("dim-label")
            for w in (pic, t, d):
                inner.append(w)
            btn.set_child(inner)
            btn.set_active(key == current)
            self.layout_buttons[key] = btn
            cards.append(btn)

        apply_btn = Gtk.Button(label="Apply layout", halign=Gtk.Align.END)
        apply_btn.add_css_class("pill")
        apply_btn.add_css_class("suggested-action")
        apply_btn.connect("clicked", self.on_apply_layout)
        return page_scroller(
            heading("Desktop Layout", "Switch any time. Only your own desktop settings change."),
            cards, apply_btn)

    def on_apply_layout(self, button):
        key = next((k for k, b in self.layout_buttons.items() if b.get_active()), "gnome")
        button.set_sensitive(False)

        def done(result):
            button.set_sensitive(True)
            code, _ = result
            self.toast("Layout applied" if code == 0 else "Could not apply the layout")
        in_background(lambda: run(["ricochet-layout", key], timeout=60), done)

    # ---------------------------------------------------------- wallpaper
    def build_wallpaper(self):
        flow = Gtk.FlowBox(max_children_per_line=2, min_children_per_line=2,
                           selection_mode=Gtk.SelectionMode.NONE,
                           column_spacing=20, row_spacing=20, homogeneous=True)
        for key, title in WALLPAPERS:
            btn = Gtk.Button()
            btn.add_css_class("card")
            btn.add_css_class("choice-card")
            inner = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
            pic = Gtk.Picture.new_for_filename(f"{ASSETS}/wp-{key}.png")
            pic.set_content_fit(Gtk.ContentFit.COVER)
            pic.set_size_request(-1, 200)
            lbl = Gtk.Label(label=title, xalign=0)
            lbl.add_css_class("card-title")
            inner.append(pic)
            inner.append(lbl)
            btn.set_child(inner)
            btn.connect("clicked", self.on_wallpaper, key, title)
            flow.append(btn)
        return page_scroller(heading("Wallpaper", "Ricochet wallpapers, made for dark mode."), flow)

    def on_wallpaper(self, _btn, key, title):
        uri = f"file://{BACKGROUNDS}/{key}.png"
        bg = Gio.Settings.new("org.gnome.desktop.background")
        bg.set_string("picture-uri", uri)
        bg.set_string("picture-uri-dark", uri)
        Gio.Settings.new("org.gnome.desktop.screensaver").set_string("picture-uri", uri)
        self.toast(f"Wallpaper set to {title}")

    # ----------------------------------------------------------- graphics
    def build_graphics(self):
        self.gfx_group = Adw.PreferencesGroup(title="NVIDIA driver")
        self.gfx_rows = {}
        self.gfx_dots = {}
        for key, title in (
            ("gpu", "Graphics card"),
            ("driver", "Driver version"),
            ("modules", "Kernel modules"),
            ("modeset", "Kernel modesetting"),
            ("secureboot", "Secure Boot"),
            ("session", "Display session"),
        ):
            row = Adw.ActionRow(use_markup=False, title=title, subtitle="Checking…")
            self.gfx_rows[key] = row
            self.gfx_group.add(row)
        # Shown only when Secure Boot is on and this machine's driver key
        # isn't enrolled (e.g. the enrollment screen was skipped).
        self.sb_button = Gtk.Button(label="Enroll key", valign=Gtk.Align.CENTER, visible=False)
        self.sb_button.add_css_class("pill")
        self.sb_button.add_css_class("suggested-action")
        self.sb_button.connect("clicked", self.on_enroll_key)
        self.gfx_rows["secureboot"].add_suffix(self.sb_button)

        tools = Adw.PreferencesGroup(title="Tools")
        for title, sub, argv in (
            ("NVIDIA Settings", "Displays, G-SYNC, PowerMizer", ["nvidia-settings"]),
            ("Display settings", "Resolution, refresh rate, VRR", ["gnome-control-center", "display"]),
        ):
            row = Adw.ActionRow(use_markup=False, title=title, subtitle=sub, activatable=True)
            row.add_suffix(Gtk.Image(icon_name="adw-external-link-symbolic"))
            row.connect("activated", lambda _r, a=argv: launch(a))
            tools.add(row)
        return page_scroller(
            heading("Graphics & Driver",
                    "Ricochet ships NVIDIA's latest driver with the open kernel modules "
                    "(required for RTX 50 series)."),
            self.gfx_group, tools)

    def refresh_graphics(self):
        def work():
            info = {}
            code, out = run(["nvidia-smi", "--query-gpu=name,driver_version",
                             "--format=csv,noheader"])
            if code == 0 and out:
                name, _, ver = out.splitlines()[0].partition(",")
                info["gpu"] = (name.strip(), "good")
                info["driver"] = (ver.strip(), "good")
            else:
                _, lspci = run(["sh", "-c", "lspci | grep -Ei 'vga|3d|display'"])
                info["gpu"] = (lspci.split(": ", 1)[-1] if lspci else "Unknown", "warn")
                info["driver"] = ("NVIDIA driver not loaded (no NVIDIA GPU, or safe graphics mode)", "warn")
            try:
                with open("/proc/driver/nvidia/version") as f:
                    first = f.readline()
                info["modules"] = ("Open kernel modules" if "Open Kernel" in first
                                   else "Proprietary modules", "good")
            except OSError:
                info["modules"] = ("Not loaded", "warn")
            try:
                with open("/sys/module/nvidia_drm/parameters/modeset") as f:
                    on = f.read().strip() == "Y"
                info["modeset"] = ("Enabled" if on else "Disabled", "good" if on else "bad")
            except OSError:
                info["modeset"] = ("Not available", "warn")
            code, sb = run(["mokutil", "--sb-state"])
            info["sb_enroll"] = False
            if "enabled" in sb.lower():
                _, test = run(["sh", "-c", f"mokutil --test-key {MOK_KEY} 2>&1"])
                # A queued request is the MokNew EFI variable. Its contents are
                # root-only (so `mokutil --list-new` shows nothing to users),
                # but the file name is visible to everyone.
                pending = bool(glob.glob("/sys/firmware/efi/efivars/MokNew-*"))
                if not os.path.exists(MOK_KEY):
                    # Live USB: no per-machine key until Ricochet is installed.
                    info["secureboot"] = ("On: the NVIDIA driver loads after installing "
                                          "(or with Secure Boot off)", "warn")
                elif "already enrolled" in test:
                    info["secureboot"] = ("On, driver key enrolled", "good")
                elif pending:
                    info["secureboot"] = ("On: restart and choose Enroll MOK "
                                          "(password: ricochet)", "warn")
                else:
                    info["secureboot"] = ("On, driver key not enrolled: the NVIDIA driver "
                                          "can't load", "bad")
                    info["sb_enroll"] = True
            elif sb:
                info["secureboot"] = ("Off", "good")
            else:
                info["secureboot"] = ("Unknown (legacy BIOS boot?)", "warn")
            st = os.environ.get("XDG_SESSION_TYPE", "unknown")
            info["session"] = ("Wayland" if st == "wayland" else st.capitalize(),
                               "good" if st == "wayland" else "warn")
            return info

        def done(info):
            self.sb_button.set_visible(info.pop("sb_enroll", False))
            for key, (text, level) in info.items():
                row = self.gfx_rows[key]
                row.set_subtitle(text)
                dot = self.gfx_dots.get(key)
                if dot is None:
                    dot = Gtk.Label(label="●", valign=Gtk.Align.CENTER)
                    row.add_suffix(dot)
                    self.gfx_dots[key] = dot
                for cls in ("status-good", "status-warn", "status-bad"):
                    dot.remove_css_class(cls)
                dot.add_css_class(f"status-{level}")
            return False
        in_background(work, done)

    def on_enroll_key(self, button):
        button.set_sensitive(False)
        button.set_label("Enrolling…")

        def work():
            return run(["pkexec", "/usr/lib/ricochet/mok-enroll"], timeout=120)[0]

        def done(code):
            button.set_sensitive(True)
            button.set_label("Enroll key")
            if code == 0:
                self.refresh_graphics()   # now shows "restart and choose Enroll MOK"
            elif code not in (126, 127):  # 126/127: password prompt cancelled
                self.gfx_rows["secureboot"].set_subtitle(
                    "Couldn't queue the driver key. In a terminal, run: "
                    "sudo /usr/lib/ricochet/mok-enroll")
            return False
        in_background(work, done)

    # ------------------------------------------------------------- gaming
    def build_gaming(self):
        group = Adw.PreferencesGroup(title="Launchers")
        apps = (
            ("steam.desktop", "Steam", "Steam with Proton for Windows games"),
            ("com.heroicgameslauncher.hgl.desktop", "Heroic Games Launcher", "Epic, GOG and Amazon games"),
            ("net.lutris.Lutris.desktop", "Lutris", "Everything else: emulators, Battle.net, more"),
            ("net.davidotek.pupgui2.desktop", "ProtonUp-Qt", "Install Proton-GE and other compatibility tools"),
        )
        for desktop, title, sub in apps:
            group.add(self.app_row(desktop, title, sub))

        tips = Adw.PreferencesGroup(title="Built in")
        for title, sub in (
            ("GameMode", "Boosts CPU and GPU while a game runs: add  gamemoderun %command%  to Steam launch options"),
            ("MangoHud", "FPS and frame-time overlay: add  mangohud %command%  to Steam launch options"),
            ("Gamescope", "Valve's micro-compositor for upscaling and frame limits"),
        ):
            tips.add(Adw.ActionRow(use_markup=False, title=title, subtitle=sub, subtitle_selectable=True))
        return page_scroller(heading("Gaming", "Everything you need to play, already installed."),
                             group, tips)

    def app_row(self, desktop, title, sub):
        info = app_info(desktop)
        row = Adw.ActionRow(use_markup=False, activatable=info is not None)
        row.set_title(title)
        row.set_subtitle(sub if info is not None else f"Not installed  ·  {sub}")
        # Always a 40px icon, so every row lines up even if an app is missing.
        if info is not None and info.get_icon() is not None:
            icon = Gtk.Image(gicon=info.get_icon())
        else:
            icon = Gtk.Image(icon_name="application-x-executable-symbolic")
            icon.add_css_class("dim-label")
        icon.set_pixel_size(40)
        row.add_prefix(icon)
        btn = Gtk.Button(label="Open" if info is not None else "Not installed",
                         valign=Gtk.Align.CENTER)
        btn.set_sensitive(info is not None)
        btn.connect("clicked", lambda *_: launch_desktop(desktop))
        row.add_suffix(btn)
        if info is not None:
            row.connect("activated", lambda *_: launch_desktop(desktop))
        return row

    # ------------------------------------------------------------ privacy
    def build_privacy(self):
        group = Adw.PreferencesGroup(title="Your default apps")
        for desktop, title, sub in (
            ("brave-browser.desktop", "Brave", "Default web browser, with built-in ad and tracker blocking"),
            ("me.proton.Mail.desktop", "Proton Mail", "Default email app, end-to-end encrypted"),
            ("me.proton.Pass.desktop", "Proton Pass", "Password manager"),
            ("com.protonvpn.www.desktop", "Proton VPN", "VPN"),
        ):
            group.add(self.app_row(desktop, title, sub))
        return page_scroller(
            heading("Privacy & Apps", "Ricochet ships privacy-first apps by default."), group)

    # ------------------------------------------------------------ updates
    def build_updates(self):
        group = Adw.PreferencesGroup(title="Keep Ricochet up to date")
        row = Adw.ActionRow(use_markup=False, title="Software updates",
                            subtitle="System, driver and app updates in GNOME Software",
                            activatable=True)
        row.add_suffix(Gtk.Image(icon_name="adw-external-link-symbolic"))
        row.connect("activated", lambda *_: launch(["gnome-software", "--mode", "updates"]))
        group.add(row)

        flat = Adw.ActionRow(use_markup=False, title="Update Flatpak apps now",
                             subtitle="Proton apps, Heroic, Lutris and other Flathub apps")
        self.flat_btn = Gtk.Button(label="Update", valign=Gtk.Align.CENTER)
        self.flat_btn.add_css_class("pill")
        self.flat_btn.add_css_class("suggested-action")
        self.flat_btn.connect("clicked", self.on_flatpak_update)
        flat.add_suffix(self.flat_btn)
        group.add(flat)
        return page_scroller(heading("Updates", "Updates install in the background, never mid-game."), group)

    def on_flatpak_update(self, button):
        button.set_sensitive(False)
        button.set_label("Updating…")

        def done(result):
            button.set_sensitive(True)
            button.set_label("Update")
            self.toast("Apps are up to date" if result[0] == 0 else "Update failed (are you online?)")
        in_background(lambda: run(["flatpak", "update", "--noninteractive", "-y"], timeout=1800), done)


class HubApp(Adw.Application):
    def __init__(self):
        super().__init__(application_id=APP_ID, flags=Gio.ApplicationFlags.HANDLES_COMMAND_LINE)
        self.start_page = "welcome"
        self.add_main_option("page", 0, GLib.OptionFlags.NONE, GLib.OptionArg.STRING,
                             "Page to open (welcome, layout, wallpaper, graphics, gaming, privacy, updates)", "PAGE")
        self.add_main_option("first-run", 0, GLib.OptionFlags.NONE, GLib.OptionArg.NONE,
                             "Open only if this user hasn't seen the Hub yet", None)

    def do_startup(self):
        Adw.Application.do_startup(self)
        Adw.StyleManager.get_default().set_color_scheme(Adw.ColorScheme.FORCE_DARK)
        provider = Gtk.CssProvider()
        provider.load_from_string(CSS)
        Gtk.StyleContext.add_provider_for_display(
            Gdk.Display.get_default(), provider, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)

    def do_command_line(self, command_line):
        opts = command_line.get_options_dict().end().unpack()
        if opts.get("first-run"):
            if os.path.exists(WELCOMED):
                return 0
            os.makedirs(STATE_DIR, exist_ok=True)
            open(WELCOMED, "w").close()
        page = opts.get("page") or "welcome"
        win = self.get_active_window()
        if win is None:
            win = Hub(self, page)
        else:
            win.show_page(page)
        win.present()
        return 0


def main():
    return HubApp().run(sys.argv)


if __name__ == "__main__":
    sys.exit(main())

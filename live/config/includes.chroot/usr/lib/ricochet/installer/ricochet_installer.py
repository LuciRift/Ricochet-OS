#!/usr/bin/python3
"""Ricochet OS installer (GTK4 + libadwaita UI).

The UI runs as the live user. The actual install runs in
ricochet-install-backend as root via pkexec and reports progress as JSON lines.
"""
import json
import os
import re
import subprocess
import sys
import threading
import unicodedata

import gi

gi.require_version("Gtk", "4.0")
gi.require_version("Adw", "1")
gi.require_version("GnomeDesktop", "4.0")
from gi.repository import Adw, Gdk, GLib, GnomeDesktop, Gtk  # noqa: E402

APP_ID = "os.ricochet.Installer"
HERE = os.path.dirname(os.path.abspath(__file__))
BACKEND = os.path.join(HERE, "ricochet-install-backend")
LOGO = "/usr/share/icons/hicolor/scalable/apps/ricochet.svg"
SLIDES = [f"/usr/share/ricochet/installer/slide{n}.png" for n in (1, 2, 3)]
MIN_DISK = 32 * 1024**3

# Colours come from libadwaita's dark palette (same greys as Settings and the
# system panels); Ricochet blue is only the accent. Radius scale: 999 pills,
# 12 rows/steps, 18 cards. Spacing scale: 6/12/18/24/36.
CSS = """
:root { --accent-bg-color: #00318A; }
.rail { background-color: var(--sidebar-bg-color); padding: 24px 12px; }
.rail-brand { font-weight: 800; font-size: 14pt; }
.rail-step { padding: 8px 12px; border-radius: 12px; color: alpha(currentColor, 0.55); }
.rail-step image { min-width: 16px; }
.rail-step.current { background-color: alpha(currentColor, 0.1); color: var(--window-fg-color); font-weight: 700; }
.rail-step.current image { color: var(--accent-color); }
.rail-step.done { color: alpha(currentColor, 0.85); }
.page-title { font-size: 26pt; font-weight: 800; }
.page-subtitle { color: alpha(currentColor, 0.7); font-size: 11.5pt; }
.hero-title { font-size: 32pt; font-weight: 800; }
.bottom-bar { padding: 12px 36px; }
.badge { min-width: 88px; min-height: 88px; border-radius: 999px; font-size: 40pt; font-weight: 800; }
.badge.ok { background-color: alpha(var(--success-color), 0.15); color: var(--success-color); }
.badge.bad { background-color: alpha(var(--error-color), 0.15); color: var(--error-color); }
.warning-card {
  border-radius: 12px; padding: 12px 18px;
  background-color: alpha(var(--error-bg-color), 0.12);
  border: 1px solid alpha(var(--error-bg-color), 0.4);
}
.warning-card label, .warning-card image { color: var(--error-color); }
.slide { border-radius: 18px; }
progressbar trough, progressbar progress { min-height: 10px; border-radius: 999px; }
.big-status { font-size: 13pt; font-weight: 700; }
textview.log, textview.log text { background-color: var(--view-bg-color); font-size: 9pt; }
"""


def run_out(argv):
    try:
        return subprocess.run(argv, capture_output=True, text=True, timeout=20).stdout
    except (OSError, subprocess.SubprocessError):
        return ""


def human_size(n):
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if n < 1000 or unit == "TB":
            return f"{n:.0f} {unit}" if unit in ("B", "KB", "MB") else f"{n:.1f} {unit}".replace(".0 ", " ")
        n /= 1000
    return str(n)


# ------------------------------------------------------------------ data
def load_locales():
    """[(code, display name)] for every UTF-8 locale glibc supports."""
    items, seen = [], set()
    try:
        lines = open("/usr/share/i18n/SUPPORTED").read().splitlines()
    except OSError:
        lines = ["en_US.UTF-8 UTF-8"]
    for line in lines:
        parts = line.split()
        if len(parts) != 2 or parts[1] != "UTF-8" or "@" in parts[0]:
            continue
        code = parts[0]
        if code in seen:
            continue
        seen.add(code)
        name = GnomeDesktop.get_language_from_locale(code, None) or code
        items.append((code, name))
    items.sort(key=lambda i: i[1].casefold())
    return items


def load_layouts():
    """[(layout, variant, display name)] from xkeyboard-config."""
    info = GnomeDesktop.XkbInfo()
    items = []
    for lid in info.get_all_layouts():
        ok, name, _short, layout, variant = info.get_layout_info(lid)
        if ok:
            items.append((layout, variant or "", name))
    items.sort(key=lambda i: i[2].casefold())
    return items


def load_timezones():
    """[(zone, display name, country code)] from tzdata's zone.tab."""
    countries = {}
    try:
        data = json.load(open("/usr/share/iso-codes/json/iso_3166-1.json"))
        countries = {c["alpha_2"]: c.get("common_name", c["name"]) for c in data["3166-1"]}
    except (OSError, ValueError, KeyError):
        pass
    items = []
    try:
        for line in open("/usr/share/zoneinfo/zone.tab"):
            if line.startswith("#"):
                continue
            cc, _coord, zone = line.split("\t")[:3]
            zone = zone.strip()
            city = zone.rsplit("/", 1)[-1].replace("_", " ")
            items.append((zone, f"{city}, {countries.get(cc, cc)}", cc))
    except OSError:
        pass
    items.sort(key=lambda i: i[1].casefold())
    items.insert(0, ("UTC", "UTC (Coordinated Universal Time)", ""))
    return items


def live_disk():
    src = run_out(["findmnt", "-no", "SOURCE", "/run/live/medium"]).strip()
    if not src:
        return None
    parent = run_out(["lsblk", "-no", "PKNAME", src]).strip().splitlines()
    return "/dev/" + parent[0] if parent and parent[0] else src


def load_disks():
    try:
        data = json.loads(run_out(["lsblk", "-J", "-b", "-d", "-o",
                                   "NAME,PATH,SIZE,MODEL,VENDOR,TYPE,TRAN,RO,RM"]))
    except ValueError:
        return []
    live = live_disk()
    disks = []
    for d in data.get("blockdevices", []):
        if d.get("type") != "disk" or d.get("ro") in (True, "1", 1):
            continue
        if re.match(r"(loop|zram|sr|ram)", d.get("name", "")) or d.get("path") == live:
            continue
        # Some drivers report a raw PCI vendor ID ("0x1af4") or "ATA" as the
        # vendor; neither means anything to people, so leave them out.
        parts = [(d.get("vendor") or "").strip(), (d.get("model") or "").strip()]
        parts = [p for p in parts if p and not re.fullmatch(r"0x[0-9a-fA-F]+|ATA", p)]
        tran = (d.get("tran") or "").upper()
        kind = {"NVME": "NVMe SSD", "SATA": "SATA", "USB": "USB drive", "": "Virtual disk",
                "VIRTIO": "Virtual disk"}.get(tran, tran)
        model = " ".join(parts) or ("Virtual disk" if kind == "Virtual disk" else "Disk")
        disks.append({"path": d["path"], "size": int(d.get("size") or 0), "model": model,
                      "kind": kind, "windows": has_windows(d["path"])})
    return disks


def has_windows(disk):
    """True if the disk holds a Windows install (an NTFS partition, or a
    Microsoft reserved/basic data partition). Such disks are never picked
    for the user: installing erases the whole disk."""
    try:
        data = json.loads(run_out(["lsblk", "-J", "-o", "FSTYPE,PARTTYPENAME,PARTLABEL", disk]))
    except ValueError:
        return False
    stack = list(data.get("blockdevices", []))
    while stack:
        n = stack.pop()
        stack.extend(n.get("children") or [])
        text = " ".join(str(n.get(k) or "") for k in ("fstype", "parttypename", "partlabel")).lower()
        if "ntfs" in text or "microsoft" in text or "windows" in text:
            return True
    return False


def slugify(text):
    text = unicodedata.normalize("NFKD", text).encode("ascii", "ignore").decode()
    return re.sub(r"[^a-z0-9]", "", text.lower())


_system_names = None


def system_names():
    """User and group names that already exist (games, man, users, root, the
    live user…): the new account can't reuse them."""
    global _system_names
    if _system_names is None:
        _system_names = {"root"}
        for path in ("/etc/passwd", "/etc/group"):
            try:
                with open(path) as f:
                    _system_names |= {l.split(":")[0] for l in f if ":" in l}
            except OSError:
                pass
    return _system_names


def password_strength(pw):
    """0..1 rough strength, plus a hint."""
    if not pw:
        return 0.0, ""
    classes = sum(bool(re.search(p, pw)) for p in (r"[a-z]", r"[A-Z]", r"[0-9]", r"[^A-Za-z0-9]"))
    score = min(len(pw), 16) / 16 * 0.6 + classes / 4 * 0.4
    if len(pw) < 8:
        return min(score, 0.25), "Short: 8 or more characters is better"
    if score < 0.55:
        return score, "Fair: add numbers, capitals or symbols"
    if score < 0.8:
        return score, "Good"
    return score, "Strong"


# ------------------------------------------------------------------ helpers
def title_block(title, subtitle):
    box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
    t = Gtk.Label(label=title, xalign=0, wrap=True)
    t.add_css_class("page-title")
    s = Gtk.Label(label=subtitle, xalign=0, wrap=True)
    s.add_css_class("page-subtitle")
    box.append(t)
    box.append(s)
    return box


def page(*children, spacing=26):
    box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=spacing,
                  margin_top=40, margin_bottom=40, margin_start=48, margin_end=48)
    for c in children:
        box.append(c)
    return Gtk.ScrolledWindow(child=Adw.Clamp(maximum_size=760, child=box),
                              hscrollbar_policy=Gtk.PolicyType.NEVER, vexpand=True)


def combo(title, labels, selected=0, search=True):
    row = Adw.ComboRow(title=title, use_subtitle=False)
    row.set_model(Gtk.StringList.new(labels))
    row.set_expression(Gtk.PropertyExpression.new(Gtk.StringObject, None, "string"))
    row.set_enable_search(search)
    row.set_selected(selected)
    return row


# ------------------------------------------------------------------ window
class Installer(Adw.ApplicationWindow):
    STEPS = [("welcome", "Welcome"), ("keyboard", "Keyboard"), ("disk", "Disk"),
             ("timezone", "Time zone"), ("account", "Account"), ("review", "Review"),
             ("install", "Install")]

    def __init__(self, app):
        super().__init__(application=app, title="Install Ricochet OS")
        self.add_css_class("ricochet-installer")
        self.set_default_size(1180, 780)
        self.set_size_request(960, 680)
        self.installing = False
        self.username_edited = False
        self.hostname_edited = False

        self.locales = load_locales()
        self.layouts = load_layouts()
        self.zones = load_timezones()
        self.disks = load_disks()

        self.stack = Gtk.Stack(transition_type=Gtk.StackTransitionType.SLIDE_LEFT_RIGHT,
                               transition_duration=280, vexpand=True)
        self.stack.add_named(self.build_welcome(), "welcome")
        self.stack.add_named(self.build_keyboard(), "keyboard")
        self.stack.add_named(self.build_disk(), "disk")
        self.stack.add_named(self.build_timezone(), "timezone")
        self.stack.add_named(self.build_account(), "account")
        self.stack.add_named(self.build_review(), "review")
        self.stack.add_named(self.build_install(), "install")
        self.stack.add_named(self.build_done(), "done")
        self.stack.add_named(self.build_error(), "error")

        # Bottom bar
        self.back_btn = Gtk.Button(label="Back")
        self.back_btn.add_css_class("pill")
        self.back_btn.connect("clicked", lambda *_: self.go(-1))
        self.next_btn = Gtk.Button(label="Continue")
        self.next_btn.add_css_class("pill")
        self.next_btn.add_css_class("suggested-action")
        self.next_btn.connect("clicked", lambda *_: self.go(+1))
        self.bottom = Gtk.Box(spacing=12)
        self.bottom.add_css_class("bottom-bar")
        self.bottom.append(self.back_btn)
        self.bottom.append(Gtk.Box(hexpand=True))
        self.bottom.append(self.next_btn)

        header = Adw.HeaderBar(show_title=False)
        right = Adw.ToolbarView(content=self.stack)
        right.add_top_bar(header)
        right.add_bottom_bar(self.bottom)

        body = Gtk.Box()
        body.append(self.build_rail())
        right.set_hexpand(True)
        body.append(right)
        self.set_content(body)
        self.connect("close-request", lambda *_: self.installing)
        self.show_step("welcome")

    # ------------------------------------------------------------- rail
    def build_rail(self):
        rail = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=4, width_request=240)
        rail.add_css_class("rail")
        brand = Gtk.Box(spacing=10, margin_bottom=28, margin_start=6)
        logo = Gtk.Image.new_from_file(LOGO)
        logo.set_pixel_size(34)
        brand.append(logo)
        name = Gtk.Label(label="Ricochet OS")
        name.add_css_class("rail-brand")
        brand.append(name)
        rail.append(brand)
        self.rail_rows = {}
        for key, title in self.STEPS:
            row = Gtk.Box(spacing=10)
            row.add_css_class("rail-step")
            icon = Gtk.Image(icon_name="radio-symbolic")
            row.append(icon)
            row.append(Gtk.Label(label=title, xalign=0))
            row.icon = icon
            self.rail_rows[key] = row
            rail.append(row)
        return rail

    def update_rail(self, current):
        keys = [k for k, _ in self.STEPS]
        idx = keys.index(current) if current in keys else len(keys)
        for i, k in enumerate(keys):
            row = self.rail_rows[k]
            for c in ("current", "done"):
                row.remove_css_class(c)
            if i < idx:
                row.add_css_class("done")
                row.icon.set_from_icon_name("object-select-symbolic")
            elif i == idx:
                row.add_css_class("current")
                row.icon.set_from_icon_name("go-next-symbolic")
            else:
                row.icon.set_from_icon_name("radio-symbolic")

    # ------------------------------------------------------------- nav
    ORDER = ["welcome", "keyboard", "disk", "timezone", "account", "review"]

    def show_step(self, name):
        self.stack.set_visible_child_name(name)
        self.update_rail("install" if name == "error" else name)
        in_flow = name in self.ORDER
        self.bottom.set_visible(in_flow)
        self.back_btn.set_sensitive(name != "welcome")
        self.next_btn.remove_css_class("destructive-action")
        self.next_btn.add_css_class("suggested-action")
        self.next_btn.set_label("Continue")
        if name == "review":
            self.refresh_review()
            self.next_btn.set_label("Install now")
            self.next_btn.remove_css_class("suggested-action")
            self.next_btn.add_css_class("destructive-action")
        self.validate()

    def go(self, delta):
        cur = self.stack.get_visible_child_name()
        i = self.ORDER.index(cur)
        if delta > 0 and cur == "review":
            self.start_install()
            return
        self.stack.set_transition_type(Gtk.StackTransitionType.SLIDE_LEFT if delta > 0
                                       else Gtk.StackTransitionType.SLIDE_RIGHT)
        self.show_step(self.ORDER[max(0, min(len(self.ORDER) - 1, i + delta))])

    def validate(self, *_):
        cur = self.stack.get_visible_child_name()
        ok = True
        if cur == "disk":
            ok = self.selected_disk() is not None
            self.disk_warn.set_visible(ok)
            if self.encrypt_row.get_active():
                p1, p2 = self.pass1.get_text(), self.pass2.get_text()
                ok = ok and len(p1) >= 1 and p1 == p2
                self.pass_hint.set_label("" if p1 == p2 or not p2 else "Passphrases don't match")
                self.pass_hint.set_visible(bool(self.pass_hint.get_label()))
        elif cur == "account":
            ok = self.account_ok()
        self.next_btn.set_sensitive(ok)

    # ------------------------------------------------------------- welcome
    def build_welcome(self):
        logo = Gtk.Image.new_from_file(LOGO)
        logo.set_pixel_size(112)
        logo.set_halign(Gtk.Align.START)
        title = Gtk.Label(label="Install Ricochet OS", xalign=0)
        title.add_css_class("hero-title")
        sub = Gtk.Label(xalign=0, wrap=True,
                        label="A gaming-first desktop with NVIDIA's latest driver, Steam, Proton "
                              "and privacy-first apps, ready the moment you sign in. "
                              "Installing takes about 10 minutes.")
        sub.add_css_class("page-subtitle")
        codes = [c for c, _ in self.locales]
        default = codes.index("en_US.UTF-8") if "en_US.UTF-8" in codes else 0
        self.lang_row = combo("Language", [n for _, n in self.locales], default)
        self.lang_row.set_subtitle("Used for the installed system")
        group = Adw.PreferencesGroup()
        group.add(self.lang_row)
        self.lang_row.connect("notify::selected", self.on_language)
        return page(logo, title, sub, group)

    def on_language(self, *_):
        # Suggest a keyboard layout and time zone for the chosen region.
        code = self.locales[self.lang_row.get_selected()][0]
        m = re.match(r"([a-z]+)_([A-Z]+)", code)
        if not m:
            return
        lang, cc = m.group(1), m.group(2)
        for i, (zone, _n, zcc) in enumerate(self.zones):
            if zcc == cc:
                self.tz_row.set_selected(i)
                break
        guess = {"US": "us", "GB": "gb"}.get(cc, cc.lower())
        for i, (layout, variant, _n) in enumerate(self.layouts):
            if layout == guess and not variant:
                self.kb_row.set_selected(i)
                return
        for i, (layout, variant, _n) in enumerate(self.layouts):
            if layout == lang and not variant:
                self.kb_row.set_selected(i)
                return

    # ------------------------------------------------------------- keyboard
    def build_keyboard(self):
        default = next((i for i, (l, v, _n) in enumerate(self.layouts) if l == "us" and not v), 0)
        self.kb_row = combo("Keyboard layout", [n for _l, _v, n in self.layouts], default)
        self.kb_row.connect("notify::selected", self.on_layout)
        group = Adw.PreferencesGroup()
        group.add(self.kb_row)
        test = Adw.EntryRow(title="Type here to test your keyboard")
        tg = Adw.PreferencesGroup()
        tg.add(test)
        return page(title_block("Keyboard", "Pick the layout that matches your keyboard."),
                    group, tg)

    def on_layout(self, *_):
        layout, variant, _n = self.layouts[self.kb_row.get_selected()]
        # Apply to this live session too, so the test field uses it.
        # COSMIC watches its config files, so writing the key switches the
        # live session's layout at once.
        try:
            cfg_dir = os.path.join(GLib.get_user_config_dir(), "cosmic",
                                   "com.system76.CosmicComp", "v1")
            os.makedirs(cfg_dir, exist_ok=True)
            with open(os.path.join(cfg_dir, "xkb_config"), "w") as f:
                f.write('(\n    rules: "",\n    model: "pc105",\n'
                        f'    layout: "{layout}",\n    variant: "{variant}",\n'
                        "    options: None,\n    repeat_delay: 600,\n    repeat_rate: 25,\n)\n")
        except OSError:
            pass

    # ------------------------------------------------------------- disk
    def build_disk(self):
        self.disk_group = Adw.PreferencesGroup(title="Install on")
        self.disk_checks = []
        first = None
        for d in self.disks:
            row = Adw.ActionRow(use_markup=False, activatable=True)
            row.set_title(d["model"])
            row.set_subtitle(f"{human_size(d['size'])}  ·  {d['kind']}  ·  {d['path']}")
            chk = Gtk.CheckButton(valign=Gtk.Align.CENTER)
            if first is None:
                first = chk
            else:
                chk.set_group(first)
            chk.connect("toggled", self.validate)
            row.add_prefix(chk)
            row.set_activatable_widget(chk)
            icon = Gtk.Image(icon_name="drive-harddisk-symbolic", pixel_size=24)
            row.add_suffix(icon)
            if d["size"] < MIN_DISK:
                row.set_sensitive(False)
                row.set_subtitle(row.get_subtitle() + "  ·  too small (32 GB needed)")
            if d.get("windows"):
                row.set_subtitle(row.get_subtitle() + "  ·  has Windows: installing here erases it")
                warn_icon = Gtk.Image(icon_name="dialog-warning-symbolic")
                warn_icon.add_css_class("warning")
                row.add_suffix(warn_icon)
            self.disk_checks.append((chk, d))
            self.disk_group.add(row)
        if not self.disks:
            empty = Adw.ActionRow(title="No disks found",
                                  subtitle="Connect a drive of at least 32 GB, then restart the installer.")
            self.disk_group.add(empty)
        # Pre-select a disk only when exactly one is big enough and has no
        # Windows on it (on a dual-boot PC that's the spare SSD). A disk with
        # Windows is never picked for the user.
        usable = [c for c, d in self.disk_checks if d["size"] >= MIN_DISK and not d.get("windows")]
        if len(usable) == 1:
            usable[0].set_active(True)

        opts = Adw.PreferencesGroup(title="Options")
        self.fs_row = combo("File system", ["ext4 (recommended)", "Btrfs with compression"],
                            0, search=False)
        opts.add(self.fs_row)
        self.encrypt_row = Adw.SwitchRow(title="Encrypt the disk",
                                         subtitle="Asks for a passphrase every time the computer starts")
        self.encrypt_row.connect("notify::active", self.on_encrypt)
        opts.add(self.encrypt_row)
        self.pass1 = Adw.PasswordEntryRow(title="Encryption passphrase", visible=False)
        self.pass2 = Adw.PasswordEntryRow(title="Confirm passphrase", visible=False)
        for p in (self.pass1, self.pass2):
            p.connect("changed", self.validate)
            opts.add(p)
        self.pass_hint = Gtk.Label(xalign=0, margin_start=4, visible=False)
        self.pass_hint.add_css_class("error")

        warn = self.disk_warn = Gtk.Box(spacing=12, visible=False)
        warn.add_css_class("warning-card")
        warn.append(Gtk.Image(icon_name="dialog-warning-symbolic"))
        warn.append(Gtk.Label(label="Everything on the selected disk will be erased.",
                              xalign=0, wrap=True))

        manual = Adw.PreferencesGroup()
        row = Adw.ActionRow(title="Something else",
                            subtitle="Dual boot or your own partitions: use the classic installer",
                            activatable=True)
        row.add_suffix(Gtk.Image(icon_name="go-next-symbolic"))
        row.connect("activated", self.on_classic)
        manual.add(row)
        return page(title_block("Disk", "Choose where to install Ricochet OS."),
                    self.disk_group, warn, opts, self.pass_hint, manual)

    def on_encrypt(self, *_):
        on = self.encrypt_row.get_active()
        self.pass1.set_visible(on)
        self.pass2.set_visible(on)
        self.validate()

    def on_classic(self, *_):
        try:
            subprocess.Popen(["sh", "-c", "sudo -E calamares"], start_new_session=True)
        except OSError:
            return
        self.close()

    def selected_disk(self):
        for chk, d in self.disk_checks:
            if chk.get_active() and d["size"] >= MIN_DISK:
                return d
        return None

    # ------------------------------------------------------------- time zone
    def build_timezone(self):
        default = next((i for i, (z, _n, _c) in enumerate(self.zones) if z == "America/New_York"), 0)
        self.tz_row = combo("Time zone", [n for _z, n, _c in self.zones], default)
        self.tz_row.set_subtitle("Search by city or country")
        group = Adw.PreferencesGroup()
        group.add(self.tz_row)
        self.clock = Gtk.Label(xalign=0)
        self.clock.add_css_class("page-subtitle")
        self.tz_row.connect("notify::selected", self.update_clock)
        self.update_clock()
        GLib.timeout_add_seconds(15, lambda: (self.update_clock(), True)[1])
        return page(title_block("Time zone", "Your clock and calendar use this."), group, self.clock)

    def update_clock(self, *_):
        zone = self.zones[self.tz_row.get_selected()][0]
        try:
            now = GLib.DateTime.new_now(GLib.TimeZone.new_identifier(zone))
            self.clock.set_label(f"Local time there: {now.format('%A %H:%M')}")
        except (TypeError, GLib.Error):
            self.clock.set_label("")

    # ------------------------------------------------------------- account
    def build_account(self):
        g = Adw.PreferencesGroup()
        self.name_row = Adw.EntryRow(title="Your name")
        self.user_row = Adw.EntryRow(title="Username")
        self.host_row = Adw.EntryRow(title="Computer name")
        for r in (self.name_row, self.user_row, self.host_row):
            g.add(r)
        self.name_row.connect("changed", self.on_name)
        self.user_row.connect("changed", self.on_user)
        self.host_row.connect("changed", self.on_host)

        pg = Adw.PreferencesGroup()
        self.pw1 = Adw.PasswordEntryRow(title="Password")
        self.pw2 = Adw.PasswordEntryRow(title="Confirm password")
        pg.add(self.pw1)
        pg.add(self.pw2)
        self.pw1.connect("changed", self.on_password)
        self.pw2.connect("changed", self.on_password)
        self.strength = Gtk.LevelBar(min_value=0, max_value=1, margin_top=4)
        self.strength_label = Gtk.Label(xalign=0, margin_bottom=4)
        self.strength_label.add_css_class("dim-label")
        # wrap: a long hint must not widen the form when it appears.
        self.account_hint = Gtk.Label(xalign=0, visible=False, wrap=True,
                                      width_chars=1, max_width_chars=1)
        self.account_hint.add_css_class("error")

        og = Adw.PreferencesGroup()
        self.autologin_row = Adw.SwitchRow(title="Sign in automatically",
                                           subtitle="Skips the password at startup")
        og.add(self.autologin_row)
        return page(title_block("Create your account", "You'll use this to sign in and to make "
                                "system changes."),
                    g, pg, self.strength, self.strength_label, self.account_hint, og, spacing=16)

    def on_name(self, *_):
        first = (self.name_row.get_text().split() or [""])[0]
        if not self.username_edited:
            self._set_quietly(self.user_row, slugify(first)[:32])
        if not self.hostname_edited:
            base = slugify(first)[:20] or "ricochet"
            self._set_quietly(self.host_row, f"{base}-pc")
        self.validate()

    def _set_quietly(self, row, text):
        row._quiet = True
        row.set_text(text)
        row._quiet = False

    def on_user(self, row):
        if not getattr(row, "_quiet", False):
            self.username_edited = True
        self.validate()

    def on_host(self, row):
        if not getattr(row, "_quiet", False):
            self.hostname_edited = True
        self.validate()

    def on_password(self, *_):
        score, hint = password_strength(self.pw1.get_text())
        self.strength.set_value(score)
        self.strength_label.set_label(hint)
        self.validate()

    def account_ok(self):
        user, host = self.user_row.get_text(), self.host_row.get_text()
        p1, p2 = self.pw1.get_text(), self.pw2.get_text()
        hint = ""
        if user and not re.fullmatch(r"[a-z_][a-z0-9_-]{0,31}", user):
            hint = "Username: lowercase letters, numbers, - and _ only"
        elif user in system_names():
            hint = "That username is used by the system. Choose another."
        elif host and not re.fullmatch(r"[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?", host):
            hint = "Computer name: letters, numbers and - only"
        elif p2 and p1 != p2:
            hint = "Passwords don't match"
        self.account_hint.set_label(hint)
        self.account_hint.set_visible(bool(hint))
        return bool(self.name_row.get_text().strip() and user and host and p1 and p1 == p2
                    and not hint)

    # ------------------------------------------------------------- review
    def build_review(self):
        self.review_group = Adw.PreferencesGroup()
        self.review_rows = {}
        for key, title in (("disk", "Disk"), ("fs", "File system"), ("encrypt", "Encryption"),
                           ("lang", "Language"), ("kb", "Keyboard"), ("tz", "Time zone"),
                           ("user", "Account")):
            r = Adw.ActionRow(use_markup=False, title=title)
            r.add_css_class("property")
            self.review_rows[key] = r
            self.review_group.add(r)
        self.review_warn = Gtk.Label(xalign=0, wrap=True)
        warn = Gtk.Box(spacing=12)
        warn.add_css_class("warning-card")
        warn.append(Gtk.Image(icon_name="dialog-warning-symbolic"))
        warn.append(self.review_warn)
        return page(title_block("Ready to install", "Check everything, then select Install now."),
                    self.review_group, warn)

    def refresh_review(self):
        d = self.selected_disk()
        r = self.review_rows
        if d:
            r["disk"].set_subtitle(f"{d['model']}  ({human_size(d['size'])}, {d['path']})")
            self.review_warn.set_label(f"Everything on {d['model']} ({d['path']}) will be "
                                       "permanently erased. This can't be undone.")
        r["fs"].set_subtitle(["ext4", "Btrfs with zstd compression"][self.fs_row.get_selected()])
        r["encrypt"].set_subtitle("On (LUKS2)" if self.encrypt_row.get_active() else "Off")
        r["lang"].set_subtitle(self.locales[self.lang_row.get_selected()][1])
        r["kb"].set_subtitle(self.layouts[self.kb_row.get_selected()][2])
        r["tz"].set_subtitle(self.zones[self.tz_row.get_selected()][1])
        auto = "  ·  signs in automatically" if self.autologin_row.get_active() else ""
        r["user"].set_subtitle(f"{self.name_row.get_text().strip()} ({self.user_row.get_text()}) "
                               f"on {self.host_row.get_text()}{auto}")

    # ------------------------------------------------------------- install
    def build_install(self):
        self.carousel = Adw.Carousel(allow_scroll_wheel=False, allow_mouse_drag=False,
                                     interactive=False, height_request=360)
        for path in SLIDES:
            if os.path.exists(path):
                pic = Gtk.Picture.new_for_filename(path)
                pic.set_content_fit(Gtk.ContentFit.CONTAIN)
                pic.add_css_class("slide")
                self.carousel.append(pic)
        dots = Adw.CarouselIndicatorDots(carousel=self.carousel)
        self.status = Gtk.Label(label="Starting…", xalign=0)
        self.status.add_css_class("big-status")
        self.progress = Gtk.ProgressBar()
        self.log_view = Gtk.TextView(editable=False, cursor_visible=False, monospace=True,
                                     wrap_mode=Gtk.WrapMode.WORD_CHAR)
        self.log_view.add_css_class("log")
        log_scroll = Gtk.ScrolledWindow(child=self.log_view, height_request=200)
        expander = Gtk.Expander(label="Details", child=log_scroll)
        return page(title_block("Installing Ricochet OS", "Sit back. This takes a few minutes."),
                    self.carousel, dots, self.status, self.progress, expander, spacing=18)

    def start_install(self):
        d = self.selected_disk()
        layout, variant, _n = self.layouts[self.kb_row.get_selected()]
        cfg = {
            "disk": d["path"],
            "fs": ["ext4", "btrfs"][self.fs_row.get_selected()],
            "encrypt": self.encrypt_row.get_active(),
            "passphrase": self.pass1.get_text() if self.encrypt_row.get_active() else "",
            "locale": self.locales[self.lang_row.get_selected()][0],
            "keymap": {"layout": layout, "variant": variant},
            "timezone": self.zones[self.tz_row.get_selected()][0],
            "fullname": self.name_row.get_text().strip(),
            "username": self.user_row.get_text(),
            "hostname": self.host_row.get_text(),
            "password": self.pw1.get_text(),
            "autologin": self.autologin_row.get_active(),
        }
        self.installing = True
        # No screen blanking, lock or suspend while the disk is being written.
        self.inhibit_cookie = self.get_application().inhibit(
            self, Gtk.ApplicationInhibitFlags.IDLE | Gtk.ApplicationInhibitFlags.SUSPEND
            | Gtk.ApplicationInhibitFlags.LOGOUT, "Installing Ricochet OS")
        self.stack.set_transition_type(Gtk.StackTransitionType.CROSSFADE)
        self.show_step("install")
        GLib.timeout_add_seconds(9, self.next_slide)
        threading.Thread(target=self.run_backend, args=(cfg,), daemon=True).start()

    def next_slide(self):
        n = self.carousel.get_n_pages()
        if not self.installing or n == 0:
            return False
        i = (int(round(self.carousel.get_position())) + 1) % n
        self.carousel.scroll_to(self.carousel.get_nth_page(i), True)
        return True

    def run_backend(self, cfg):
        try:
            p = subprocess.Popen(["pkexec", BACKEND], stdin=subprocess.PIPE,
                                 stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                                 bufsize=1)
        except OSError as e:
            GLib.idle_add(self.on_failed, f"Could not start the installer backend: {e}")
            return
        p.stdin.write(json.dumps(cfg))
        p.stdin.close()
        finished = False
        for line in p.stdout:
            try:
                msg = json.loads(line)
            except ValueError:
                GLib.idle_add(self.append_log, line.rstrip())
                continue
            if "progress" in msg:
                GLib.idle_add(self.on_progress, msg["progress"], msg.get("status", ""))
            if "log" in msg:
                GLib.idle_add(self.append_log, msg["log"])
            if "error" in msg:
                finished = True
                GLib.idle_add(self.on_failed, msg["error"])
            if msg.get("done"):
                finished = True
                GLib.idle_add(self.on_done, msg.get("mok_password", ""))
        code = p.wait()
        if not finished:
            reason = ("Permission to install was denied." if code in (126, 127)
                      else f"The installer stopped unexpectedly (exit {code}).")
            GLib.idle_add(self.on_failed, reason)

    def on_progress(self, frac, status):
        self.progress.set_fraction(frac)
        if status:
            self.status.set_label(status)

    def append_log(self, text):
        buf = self.log_view.get_buffer()
        buf.insert(buf.get_end_iter(), text + "\n")
        self.log_view.scroll_to_mark(buf.get_insert(), 0, False, 0, 0)

    # ------------------------------------------------------------- done / error
    def build_done(self):
        icon = Gtk.Label(label="✓", halign=Gtk.Align.START)
        icon.add_css_class("badge")
        icon.add_css_class("ok")
        restart = Gtk.Button(label="Restart now", halign=Gtk.Align.START)
        restart.add_css_class("pill")
        restart.add_css_class("suggested-action")
        restart.connect("clicked", lambda *_: subprocess.Popen(["systemctl", "reboot"]))
        later = Gtk.Button(label="Keep exploring", halign=Gtk.Align.START)
        later.add_css_class("pill")
        later.connect("clicked", lambda *_: self.close())
        btns = Gtk.Box(spacing=12)
        btns.append(restart)
        btns.append(later)
        # Secure Boot on: the NVIDIA driver's signing key must be enrolled at
        # the blue "MOK management" screen on the next boot.
        self.mok_group = Adw.PreferencesGroup(
            title="Secure Boot: one more step on restart", visible=False,
            description="A blue screen appears once. Choose Enroll MOK → Continue → Yes, "
                        "type this one-time password, then Reboot. Without it the NVIDIA "
                        "driver can't load.")
        self.mok_row = Adw.ActionRow(use_markup=False, title="One-time password",
                                     subtitle_selectable=True)
        self.mok_row.add_css_class("property")
        self.mok_group.add(self.mok_row)
        return page(icon, title_block("Ricochet OS is installed",
                                      "Restart, and remove the USB drive when the screen goes dark."),
                    self.mok_group, btns)

    def end_inhibit(self):
        if getattr(self, "inhibit_cookie", 0):
            self.get_application().uninhibit(self.inhibit_cookie)
            self.inhibit_cookie = 0

    def on_done(self, mok_password=""):
        if mok_password:
            self.mok_row.set_subtitle(mok_password)
            self.mok_group.set_visible(True)
        self.installing = False
        self.end_inhibit()
        self.update_rail("done")
        self.show_step("done")

    def build_error(self):
        icon = Gtk.Label(label="!", halign=Gtk.Align.START)
        icon.add_css_class("badge")
        icon.add_css_class("bad")
        self.error_title = title_block("Installation failed", "")
        self.error_msg = self.error_title.get_last_child()
        self.error_log = Gtk.TextView(editable=False, monospace=True, wrap_mode=Gtk.WrapMode.WORD_CHAR)
        self.error_log.add_css_class("log")
        save = Gtk.Button(label="Save log to Home", halign=Gtk.Align.START)
        save.add_css_class("pill")
        save.connect("clicked", self.on_save_log)
        close = Gtk.Button(label="Close", halign=Gtk.Align.START)
        close.add_css_class("pill")
        close.connect("clicked", lambda *_: self.close())
        btns = Gtk.Box(spacing=12)
        btns.append(save)
        btns.append(close)
        return page(icon, self.error_title,
                    Gtk.ScrolledWindow(child=self.error_log, height_request=260), btns)

    def on_failed(self, message):
        self.installing = False
        self.end_inhibit()
        self.error_msg.set_label(message + " Ricochet OS was not installed, and the selected disk "
                                 "may have been partly erased.")
        src = self.log_view.get_buffer()
        self.error_log.get_buffer().set_text(src.get_text(src.get_start_iter(),
                                                          src.get_end_iter(), False))
        self.show_step("error")

    def on_save_log(self, button):
        buf = self.error_log.get_buffer()
        path = os.path.expanduser("~/ricochet-install.log")
        with open(path, "w") as f:
            f.write(buf.get_text(buf.get_start_iter(), buf.get_end_iter(), False))
        button.set_label("Saved to ~/ricochet-install.log")
        button.set_sensitive(False)


class InstallerApp(Adw.Application):
    def __init__(self):
        super().__init__(application_id=APP_ID)

    def do_startup(self):
        Adw.Application.do_startup(self)
        Adw.StyleManager.get_default().set_color_scheme(Adw.ColorScheme.FORCE_DARK)
        css = Gtk.CssProvider()
        css.load_from_string(CSS)
        Gtk.StyleContext.add_provider_for_display(Gdk.Display.get_default(), css,
                                                  Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)

    def do_activate(self):
        win = self.get_active_window() or Installer(self)
        win.present()


if __name__ == "__main__":
    sys.exit(InstallerApp().run(sys.argv))

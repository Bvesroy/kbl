"""Textual TUI for macOS keyboard backlight control (`kbl`)."""

from __future__ import annotations

import argparse
import asyncio
import json
from dataclasses import asdict

from rich.text import Text
from textual import on, work
from textual.app import App, ComposeResult
from textual.binding import Binding
from textual.containers import Container, Horizontal, Vertical
from textual.widgets import (
    Button,
    Footer,
    Header,
    Input,
    Label,
    ListItem,
    ListView,
    Static,
)

from .backend import (
    BARE_MIN_BRIGHTNESS,
    IDLE_CHOICES,
    STEP_CHOICES,
    KeyboardStatus,
    Profile,
    get_hotkey_daemon_status,
    get_keys_only_wake,
    get_status,
    load_profiles,
    save_keys_only_wake,
    save_profiles,
    save_step,
    set_auto_brightness,
    set_brightness,
    set_idle_dim_time,
    set_suspend_idle,
    step_brightness,
    toggle_brightness,
)


class AnimatedMeter(Static):
    """Smoothly animated gradient brightness meter."""

    def __init__(self, **kwargs: object) -> None:
        super().__init__(**kwargs)
        self._display_pct: float = 0.0
        self._target_pct: float = 0.0

    def on_mount(self) -> None:
        self.set_interval(1 / 30, self._tick)

    def set_target(self, pct: float) -> None:
        self._target_pct = max(0.0, min(100.0, pct))
        self._render_meter()

    def _tick(self) -> None:
        diff = self._target_pct - self._display_pct
        if abs(diff) < 0.08:
            if self._display_pct != self._target_pct:
                self._display_pct = self._target_pct
                self._render_meter()
            return
        self._display_pct += diff * 0.28
        self._render_meter()

    def _render_meter(self) -> None:
        width = max(24, min(72, (self.size.width or 56) - 4))
        filled_exact = (self._display_pct / 100.0) * width
        full_cells = int(filled_exact)
        frac = filled_exact - full_cells
        partials = " ▏▎▍▌▋▊▉"
        partial_char = partials[min(7, max(0, int(frac * 8)))] if full_cells < width else ""

        palette = ["#3b82f6", "#38bdf8", "#2dd4bf", "#a3e635", "#facc15", "#fb923c"]
        bar = Text()
        bar.append("┃", style="#475569")
        for i in range(width):
            color = palette[min(len(palette) - 1, int((i / max(1, width - 1)) * len(palette)))]
            if i < full_cells:
                bar.append("█", style=color)
            elif i == full_cells and partial_char and partial_char != " ":
                bar.append(partial_char, style=color)
            else:
                bar.append("░", style="#1e293b")
        bar.append("┃", style="#475569")
        self.update(bar)


class KBLApp(App[None]):
    """Interactive Terminal UI for MacBook keyboard backlight control."""

    TITLE = "kbl"
    SUB_TITLE = "macOS Keyboard Backlight Studio"

    CSS = """
    Screen {
        background: #090d16;
        color: #e2e8f0;
    }

    Header {
        background: #0f172a;
        color: #38bdf8;
    }

    #main-grid {
        layout: grid;
        grid-size: 2 2;
        grid-columns: 3fr 2fr;
        grid-rows: auto 1fr;
        grid-gutter: 1 2;
        padding: 1 2;
        height: 1fr;
    }

    .card {
        background: #0f172a;
        border: round #1e293b;
        padding: 1 2;
    }

    .card:focus-within {
        border: round #38bdf8;
    }

    #brightness-card {
        column-span: 2;
    }

    .card-title {
        color: #64748b;
        text-style: bold;
        margin-bottom: 1;
    }

    #pct-readout {
        text-style: bold;
        color: #38bdf8;
        content-align: center middle;
        height: 2;
        width: 100%;
    }

    #brightness-meter {
        width: 100%;
        content-align: center middle;
        height: 2;
        margin-bottom: 1;
    }

    .btn-row {
        height: auto;
        margin-top: 1;
        align: left middle;
    }

    Button {
        margin-right: 1;
        min-width: 7;
        background: #1e293b;
        color: #e2e8f0;
        border: none;
    }

    Button:hover {
        background: #334155;
    }

    Button.-primary {
        background: #0284c7;
        color: #f8fafc;
    }

    Button.-success {
        background: #059669;
        color: #f8fafc;
    }

    Button.-error {
        background: #dc2626;
        color: #f8fafc;
    }

    #set-input-row {
        height: auto;
        margin-top: 1;
        align: left middle;
    }

    #pct-input {
        width: 20;
        margin-right: 1;
        background: #020617;
        border: round #334155;
    }

    #profile-input-row {
        height: auto;
        margin-top: 1;
    }

    #profile-name-input {
        width: 1fr;
        margin-right: 1;
        background: #020617;
        border: round #334155;
    }

    #profiles-list {
        height: 1fr;
        min-height: 6;
        border: round #1e293b;
        background: #020617;
    }

    .kv-line {
        margin-bottom: 0;
    }

    #status-banner {
        dock: bottom;
        height: 1;
        padding: 0 2;
        background: #020617;
        color: #38bdf8;
    }
    """

    BINDINGS = [
        Binding("escape", "quit", "Quit", priority=True),
        Binding("q", "quit", "Quit"),
        Binding("left,h", "step_fine(-1)", "-0.5%"),
        Binding("right,l", "step_fine(1)", "+0.5%"),
        Binding("H", "step_coarse(-1)", "-5%"),
        Binding("L", "step_coarse(1)", "+5%"),
        Binding("minus", "step_configured(-1)", "-Step"),
        Binding("equal,plus", "step_configured(1)", "+Step"),
        Binding("space,t", "toggle", "Toggle"),
        Binding("m", "preset(0.005)", "Bare Min"),
        Binding("a", "toggle_auto", "Auto"),
        Binding("s", "toggle_suspend", "Suspend Idle"),
        Binding("k", "toggle_keys_only", "Keys-Only Wake"),
        Binding("bracketleft", "cycle_idle(-1)", "Idle -"),
        Binding("bracketright", "cycle_idle(1)", "Idle +"),
        Binding("e", "cycle_step", "Hotkey Step"),
        Binding("p", "pulse", "Pulse"),
        Binding("0", "preset(0.0)", "0%"),
        Binding("1", "preset(0.1)", "10%"),
        Binding("2", "preset(0.25)", "25%"),
        Binding("3", "preset(0.5)", "50%"),
        Binding("4", "preset(0.75)", "75%"),
        Binding("5", "preset(1.0)", "100%"),
        Binding("r", "refresh_status", "Refresh"),
    ]

    def __init__(self) -> None:
        super().__init__()
        self.status: KeyboardStatus | None = None
        self.profiles: list[Profile] = load_profiles()

    def compose(self) -> ComposeResult:
        yield Header(show_clock=True)
        with Container(id="main-grid"):
            with Vertical(id="brightness-card", classes="card"):
                yield Label("KEYBOARD BACKLIGHT", classes="card-title")
                yield Static("0.0%", id="pct-readout")
                yield AnimatedMeter(id="brightness-meter")
                with Horizontal(classes="btn-row"):
                    yield Button("-5%", id="btn-m5")
                    yield Button("-0.5%", id="btn-m05")
                    yield Button("Toggle", id="btn-toggle", variant="primary")
                    yield Button("+0.5%", id="btn-p05")
                    yield Button("+5%", id="btn-p5")
                    yield Button("Pulse", id="btn-pulse")
                with Horizontal(classes="btn-row"):
                    yield Button("0%", id="pre-0")
                    yield Button("Bare Min (0.5%)", id="pre-min")
                    yield Button("10%", id="pre-10")
                    yield Button("25%", id="pre-25")
                    yield Button("50%", id="pre-50")
                    yield Button("75%", id="pre-75")
                    yield Button("100%", id="pre-100")
                with Horizontal(id="set-input-row"):
                    yield Input(placeholder="Exact % (0-100)", id="pct-input")
                    yield Button("Set", id="btn-set", variant="success")
                    yield Button("Smooth Fade", id="btn-fade")

            with Vertical(id="controls-card", classes="card"):
                yield Label("CONTROLS & TELEMETRY", classes="card-title")
                yield Static("", id="telemetry-auto", classes="kv-line")
                yield Static("", id="telemetry-idle", classes="kv-line")
                yield Static("", id="telemetry-suspend", classes="kv-line")
                yield Static("", id="telemetry-keysonly", classes="kv-line")
                yield Static("", id="telemetry-step", classes="kv-line")
                yield Static("", id="telemetry-hw", classes="kv-line")
                yield Static("", id="telemetry-daemon", classes="kv-line")
                with Horizontal(classes="btn-row"):
                    yield Button("Auto", id="btn-auto")
                    yield Button("Suspend", id="btn-suspend")
                    yield Button("Keys-Only", id="btn-keysonly")
                    yield Button("Idle +", id="btn-idle")
                    yield Button("Step", id="btn-step")

            with Vertical(id="profiles-card", classes="card"):
                yield Label("PROFILES", classes="card-title")
                yield ListView(id="profiles-list")
                with Horizontal(id="profile-input-row"):
                    yield Input(placeholder="New profile name", id="profile-name-input")
                    yield Button("Save", id="btn-save-profile", variant="success")
                    yield Button("Del", id="btn-del-profile", variant="error")

        yield Static("Ready — Esc to exit", id="status-banner")
        yield Footer()

    def on_mount(self) -> None:
        self._rebuild_profiles_list()
        self.refresh_state()
        self.set_interval(2.0, self.refresh_state)

    def _set_banner(self, msg: str) -> None:
        self.query_one("#status-banner", Static).update(msg)

    def _rebuild_profiles_list(self) -> None:
        lv = self.query_one("#profiles-list", ListView)
        lv.clear()
        for p in self.profiles:
            idle_label = "Never" if p.idle_dim_time == 0 else f"{int(p.idle_dim_time)}s"
            auto_label = "Auto" if p.auto_brightness else "Manual"
            lv.append(
                ListItem(Label(f"{p.name} — {p.brightness * 100:.1f}% ({auto_label}, Idle {idle_label})"))
            )

    def refresh_state(self) -> None:
        try:
            st = get_status()
        except Exception as exc:
            self._set_banner(f"Error reading status: {exc}")
            return
        self.status = st
        pct = st.brightness * 100.0
        self.query_one("#pct-readout", Static).update(
            f"{pct:5.1f}%   (raw {st.brightness:.4f} | ID {st.keyboard_id})"
        )
        self.query_one("#brightness-meter", AnimatedMeter).set_target(pct)

        idle_str = "Never (0s)" if st.idle_dim_time == 0 else f"{st.idle_dim_time:.0f}s"
        self.query_one("#telemetry-auto", Static).update(
            f"Auto-Brightness : {'ON' if st.auto_brightness else 'OFF'}  [a]"
        )
        self.query_one("#telemetry-idle", Static).update(
            f"Idle Dim Timeout: {idle_str}  [[ / ]]"
        )
        self.query_one("#telemetry-suspend", Static).update(
            f"Idle Suspended  : {'YES' if st.idle_dim_suspended else 'NO'}  [s]"
        )
        keys_only = get_keys_only_wake()
        self.query_one("#telemetry-keysonly", Static).update(
            f"Keys-Only Wake  : {'ON (ignore mouse/pad)' if keys_only else 'OFF'}  [k]"
        )
        self.query_one("#telemetry-step", Static).update(
            f"Hotkey Step     : {st.default_step * 100:.2f}%  [e]"
        )
        hw_flags = [
            f"Dimmed={'Y' if st.dimmed else 'N'}",
            f"Suppressed={'Y' if st.suppressed else 'N'}",
            f"Ambient={'Y' if st.ambient_available else 'N'}",
        ]
        self.query_one("#telemetry-hw", Static).update(f"Hardware State  : {'  '.join(hw_flags)}")
        ok, daemon_msg = get_hotkey_daemon_status()
        self.query_one("#telemetry-daemon", Static).update(
            f"Hotkey Daemon   : {'OK' if ok else 'WARN'} — {daemon_msg}"
        )

    def action_refresh_status(self) -> None:
        self.refresh_state()
        self._set_banner("Refreshed status")

    def action_step_fine(self, direction: int) -> None:
        new_val = step_brightness(0.005 * direction)
        self.refresh_state()
        self._set_banner(f"Brightness -> {new_val * 100:.1f}%")

    def action_step_coarse(self, direction: int) -> None:
        new_val = step_brightness(0.05 * direction)
        self.refresh_state()
        self._set_banner(f"Brightness -> {new_val * 100:.1f}%")

    def action_step_configured(self, direction: int) -> None:
        step = self.status.default_step if self.status else 0.005
        new_val = step_brightness(step * direction)
        self.refresh_state()
        self._set_banner(f"Brightness -> {new_val * 100:.1f}% (step {step * 100:.2f}%)")

    def action_preset(self, level: float) -> None:
        new_val = set_brightness(level)
        self.refresh_state()
        self._set_banner(f"Preset -> {new_val * 100:.1f}%")

    def action_toggle(self) -> None:
        new_val = toggle_brightness(0.5)
        self.refresh_state()
        self._set_banner(f"Toggled -> {new_val * 100:.1f}%")

    def action_toggle_auto(self) -> None:
        cur = self.status.auto_brightness if self.status else False
        res = set_auto_brightness(not cur)
        self.refresh_state()
        self._set_banner(f"Auto-brightness -> {'ON' if res else 'OFF'}")

    def action_toggle_suspend(self) -> None:
        cur = self.status.idle_dim_suspended if self.status else False
        res = set_suspend_idle(not cur)
        self.refresh_state()
        self._set_banner(f"Idle dimming suspended -> {'YES' if res else 'NO'}")

    def action_toggle_keys_only(self) -> None:
        new_val = not get_keys_only_wake()
        save_keys_only_wake(new_val)
        self.refresh_state()
        self._set_banner(
            f"Keys-Only Wake -> {'ON (mouse/trackpad ignored)' if new_val else 'OFF'}"
        )

    def action_cycle_idle(self, direction: int) -> None:
        cur = self.status.idle_dim_time if self.status else 5.0
        idx = min(range(len(IDLE_CHOICES)), key=lambda i: abs(IDLE_CHOICES[i] - cur))
        next_val = IDLE_CHOICES[(idx + direction) % len(IDLE_CHOICES)]
        actual = set_idle_dim_time(next_val)
        self.refresh_state()
        self._set_banner(f"Idle dim timeout -> {'Never' if actual == 0 else f'{actual:.0f}s'}")

    def action_cycle_step(self) -> None:
        cur = self.status.default_step if self.status else 0.005
        idx = min(range(len(STEP_CHOICES)), key=lambda i: abs(STEP_CHOICES[i] - cur))
        next_step = STEP_CHOICES[(idx + 1) % len(STEP_CHOICES)]
        save_step(next_step)
        self.refresh_state()
        self._set_banner(f"Saved hotkey step -> {next_step * 100:.2f}% (used by Cmd+F1 / Cmd+F2)")

    @work(exclusive=True)
    async def action_pulse(self) -> None:
        orig = self.status.brightness if self.status else 0.0
        self._set_banner("Pulsing keyboard backlight...")
        for lvl in (0.05, 0.25, 0.50, 0.85, 0.50, 0.25, orig):
            set_brightness(lvl, fade_ms=120)
            self.refresh_state()
            await asyncio.sleep(0.08)
        self._set_banner(f"Pulse complete (restored {orig * 100:.1f}%)")

    def _apply_input_pct(self, fade_ms: int = 0) -> None:
        inp = self.query_one("#pct-input", Input)
        raw = inp.value.strip().rstrip("%")
        try:
            pct = float(raw)
        except ValueError:
            self._set_banner("Enter a number between 0 and 100")
            return
        pct = min(100.0, max(0.0, pct))
        new_val = set_brightness(pct / 100.0, fade_ms=fade_ms)
        inp.value = ""
        self.refresh_state()
        self._set_banner(f"Set -> {new_val * 100:.1f}%")

    @on(Button.Pressed)
    def handle_button(self, event: Button.Pressed) -> None:
        bid = event.button.id
        if bid == "btn-m5":
            self.action_step_coarse(-1)
        elif bid == "btn-m05":
            self.action_step_fine(-1)
        elif bid == "btn-p05":
            self.action_step_fine(1)
        elif bid == "btn-p5":
            self.action_step_coarse(1)
        elif bid == "btn-toggle":
            self.action_toggle()
        elif bid == "btn-pulse":
            self.action_pulse()
        elif bid == "pre-0":
            self.action_preset(0.0)
        elif bid == "pre-min":
            self.action_preset(BARE_MIN_BRIGHTNESS)
        elif bid == "pre-10":
            self.action_preset(0.10)
        elif bid == "pre-25":
            self.action_preset(0.25)
        elif bid == "pre-50":
            self.action_preset(0.50)
        elif bid == "pre-75":
            self.action_preset(0.75)
        elif bid == "pre-100":
            self.action_preset(1.0)
        elif bid == "btn-set":
            self._apply_input_pct(fade_ms=0)
        elif bid == "btn-fade":
            self._apply_input_pct(fade_ms=600)
        elif bid == "btn-auto":
            self.action_toggle_auto()
        elif bid == "btn-suspend":
            self.action_toggle_suspend()
        elif bid == "btn-keysonly":
            self.action_toggle_keys_only()
        elif bid == "btn-idle":
            self.action_cycle_idle(1)
        elif bid == "btn-step":
            self.action_cycle_step()
        elif bid == "btn-save-profile":
            self._save_current_profile()
        elif bid == "btn-del-profile":
            self._delete_selected_profile()

    @on(Input.Submitted, "#pct-input")
    def handle_pct_submit(self) -> None:
        self._apply_input_pct(fade_ms=0)

    def _save_current_profile(self) -> None:
        inp = self.query_one("#profile-name-input", Input)
        name = inp.value.strip()
        if not name or not self.status:
            self._set_banner("Enter a profile name first")
            return
        prof = Profile(
            name=name,
            brightness=self.status.brightness,
            auto_brightness=self.status.auto_brightness,
            idle_dim_time=self.status.idle_dim_time,
        )
        self.profiles = [p for p in self.profiles if p.name != name] + [prof]
        save_profiles(self.profiles)
        inp.value = ""
        self._rebuild_profiles_list()
        self._set_banner(f"Saved profile '{name}'")

    def _delete_selected_profile(self) -> None:
        lv = self.query_one("#profiles-list", ListView)
        if lv.index is None or lv.index >= len(self.profiles):
            self._set_banner("Select a profile to delete")
            return
        removed = self.profiles.pop(lv.index)
        save_profiles(self.profiles)
        self._rebuild_profiles_list()
        self._set_banner(f"Deleted profile '{removed.name}'")

    @on(ListView.Selected, "#profiles-list")
    def apply_selected_profile(self, event: ListView.Selected) -> None:
        idx = event.list_view.index
        if idx is None or idx >= len(self.profiles):
            return
        p = self.profiles[idx]
        set_auto_brightness(p.auto_brightness)
        set_idle_dim_time(p.idle_dim_time)
        set_brightness(p.brightness, fade_ms=250)
        self.refresh_state()
        self._set_banner(f"Applied profile '{p.name}' ({p.brightness * 100:.1f}%)")


def main() -> None:
    parser = argparse.ArgumentParser(prog="kbl", description="Keyboard Backlight TUI & CLI")
    parser.add_argument("command", nargs="?", choices=["tui", "status"], default="tui")
    args = parser.parse_args()
    if args.command == "status":
        print(json.dumps(asdict(get_status()), indent=2))
        return
    KBLApp().run()

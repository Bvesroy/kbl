"""Backend wrapper around kb-brightness CLI, config, profiles, and hotkey daemon."""

from __future__ import annotations

import json
import subprocess
from dataclasses import dataclass
from pathlib import Path

KB_BRIGHTNESS_BIN = Path.home() / ".local" / "bin" / "kb-brightness"
CONFIG_DIR = Path.home() / ".config" / "kb-brightness"
CONFIG_PATH = CONFIG_DIR / "config.json"
PROFILES_PATH = CONFIG_DIR / "profiles.json"
HOTKEY_LOG_PATH = Path.home() / "Library" / "Logs" / "kb-brightness-hotkey.log"

STEP_CHOICES: list[float] = [0.005, 0.01, 0.02, 0.05, 0.0625]
IDLE_CHOICES: list[float] = [3.0, 5.0, 10.0, 15.0, 30.0, 60.0, 120.0, 300.0, 0.0]
BARE_MIN_BRIGHTNESS: float = 0.005


@dataclass
class KeyboardStatus:
    keyboard_id: int
    brightness: float
    auto_brightness: bool
    idle_dim_time: float
    idle_dim_suspended: bool
    dimmed: bool
    suppressed: bool
    saturated: bool
    ambient_available: bool
    built_in: bool
    default_step: float


@dataclass
class Profile:
    name: str
    brightness: float
    auto_brightness: bool
    idle_dim_time: float


def _run_cli(*args: str) -> str:
    proc = subprocess.run(
        [str(KB_BRIGHTNESS_BIN), *args],
        capture_output=True,
        text=True,
        check=True,
    )
    return proc.stdout.strip()


def get_status() -> KeyboardStatus:
    raw = _run_cli("status")
    data = json.loads(raw)
    return KeyboardStatus(
        keyboard_id=int(data["keyboard_id"]),
        brightness=float(data["brightness"]),
        auto_brightness=bool(data["auto_brightness"]),
        idle_dim_time=float(data["idle_dim_time"]),
        idle_dim_suspended=bool(data["idle_dim_suspended"]),
        dimmed=bool(data["dimmed"]),
        suppressed=bool(data["suppressed"]),
        saturated=bool(data["saturated"]),
        ambient_available=bool(data["ambient_available"]),
        built_in=bool(data["built_in"]),
        default_step=float(data["default_step"]),
    )


def set_brightness(level: float, fade_ms: int = 0) -> float:
    clamped = min(1.0, max(0.0, level))
    if fade_ms > 0:
        return float(_run_cli("set", f"{clamped:.4f}", str(fade_ms)))
    return float(_run_cli("set", f"{clamped:.4f}"))


def step_brightness(delta: float) -> float:
    if delta >= 0:
        return float(_run_cli("up", f"{delta:.4f}"))
    return float(_run_cli("down", f"{abs(delta):.4f}"))


def toggle_brightness(on_level: float = 0.5) -> float:
    return float(_run_cli("toggle", f"{on_level:.4f}"))


def set_auto_brightness(enabled: bool) -> bool:
    return _run_cli("auto", "on" if enabled else "off") == "on"


def set_suspend_idle(enabled: bool) -> bool:
    return _run_cli("suspend", "on" if enabled else "off") == "on"


def set_idle_dim_time(seconds: float) -> float:
    return float(_run_cli("idle", f"{max(0.0, seconds):.1f}"))


def load_config() -> dict:
    if not CONFIG_PATH.exists():
        return {"step": 0.005}
    try:
        return json.loads(CONFIG_PATH.read_text(encoding="utf-8"))
    except (json.JSONDecodeError, OSError):
        return {"step": 0.005}


def save_step(step: float) -> None:
    CONFIG_DIR.mkdir(parents=True, exist_ok=True)
    cfg = load_config()
    cfg["step"] = round(step, 4)
    CONFIG_PATH.write_text(json.dumps(cfg, indent=2) + "\n", encoding="utf-8")


def get_keys_only_wake() -> bool:
    return bool(load_config().get("keys_only_wake", False))


def save_keys_only_wake(enabled: bool) -> None:
    CONFIG_DIR.mkdir(parents=True, exist_ok=True)
    cfg = load_config()
    cfg["keys_only_wake"] = bool(enabled)
    CONFIG_PATH.write_text(json.dumps(cfg, indent=2) + "\n", encoding="utf-8")


def load_profiles() -> list[Profile]:
    if not PROFILES_PATH.exists():
        return [
            Profile("Night Coding", 0.08, False, 30.0),
            Profile("Studio Bright", 0.65, False, 120.0),
            Profile("Battery Saver", 0.00, False, 5.0),
        ]
    try:
        items = json.loads(PROFILES_PATH.read_text(encoding="utf-8"))
        return [
            Profile(
                name=str(item["name"]),
                brightness=float(item["brightness"]),
                auto_brightness=bool(item.get("auto_brightness", False)),
                idle_dim_time=float(item.get("idle_dim_time", 5.0)),
            )
            for item in items
        ]
    except (json.JSONDecodeError, KeyError, TypeError, OSError):
        return []


def save_profiles(profiles: list[Profile]) -> None:
    CONFIG_DIR.mkdir(parents=True, exist_ok=True)
    payload = [
        {
            "name": p.name,
            "brightness": round(p.brightness, 4),
            "auto_brightness": p.auto_brightness,
            "idle_dim_time": p.idle_dim_time,
        }
        for p in profiles
    ]
    PROFILES_PATH.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")


def get_hotkey_daemon_status() -> tuple[bool, str]:
    proc = subprocess.run(
        ["launchctl", "list"],
        capture_output=True,
        text=True,
    )
    running = False
    for line in proc.stdout.splitlines():
        if "com.bves.kb-brightness-hotkey" in line:
            running = not line.startswith("-")
            break

    tap_active = False
    if HOTKEY_LOG_PATH.exists():
        lines = HOTKEY_LOG_PATH.read_text(encoding="utf-8", errors="ignore").splitlines()
        if lines:
            tap_active = "CGEventTap active" in lines[-1]

    if running and tap_active:
        return True, "Active (Cmd+F1 / Cmd+F2)"
    if running:
        return False, "Running (needs Accessibility)"
    return False, "Stopped"

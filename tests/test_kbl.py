"""Tests for kbl backend and Textual TUI."""

from __future__ import annotations

import asyncio
import json
from pathlib import Path

from kbl import backend
from kbl.app import KBLApp


def test_config_roundtrip(tmp_path: Path, monkeypatch) -> None:
    cfg_dir = tmp_path / "cfg"
    monkeypatch.setattr(backend, "CONFIG_DIR", cfg_dir)
    monkeypatch.setattr(backend, "CONFIG_PATH", cfg_dir / "config.json")

    assert backend.load_config()["step"] == 0.005
    backend.save_step(0.01)
    assert backend.load_config()["step"] == 0.01

    backend.save_keys_only_wake(True)
    assert backend.get_keys_only_wake() is True
    assert json.loads((cfg_dir / "config.json").read_text())["step"] == 0.01


def test_profiles_roundtrip(tmp_path: Path, monkeypatch) -> None:
    cfg_dir = tmp_path / "cfg"
    monkeypatch.setattr(backend, "CONFIG_DIR", cfg_dir)
    monkeypatch.setattr(backend, "PROFILES_PATH", cfg_dir / "profiles.json")

    defaults = backend.load_profiles()
    assert len(defaults) == 3

    backend.save_profiles([backend.Profile("Custom", 0.25, False, 10.0)])
    loaded = backend.load_profiles()
    assert len(loaded) == 1
    assert loaded[0].name == "Custom"
    assert loaded[0].brightness == 0.25


def test_tui_mounts_and_esc_exits(tmp_path: Path, monkeypatch) -> None:
    state = {
        "keyboard_id": 1,
        "brightness": 0.0,
        "auto_brightness": False,
        "idle_dim_time": 3.0,
        "idle_dim_suspended": False,
        "dimmed": False,
        "suppressed": False,
        "saturated": False,
        "ambient_available": True,
        "built_in": True,
        "default_step": 0.005,
    }

    def fake_run_cli(*args: str) -> str:
        cmd = args[0]
        if cmd == "status":
            return json.dumps(state)
        if cmd == "set":
            state["brightness"] = max(0.0, min(1.0, float(args[1])))
            return f"{state['brightness']:.4f}"
        if cmd == "up":
            state["brightness"] = min(1.0, state["brightness"] + float(args[1]))
            return f"{state['brightness']:.4f}"
        if cmd == "down":
            state["brightness"] = max(0.0, state["brightness"] - float(args[1]))
            return f"{state['brightness']:.4f}"
        return "0.0000"

    cfg_dir = tmp_path / "cfg"
    monkeypatch.setattr(backend, "CONFIG_DIR", cfg_dir)
    monkeypatch.setattr(backend, "CONFIG_PATH", cfg_dir / "config.json")
    monkeypatch.setattr(backend, "PROFILES_PATH", cfg_dir / "profiles.json")
    monkeypatch.setattr(backend, "_run_cli", fake_run_cli)
    monkeypatch.setattr(backend, "get_hotkey_daemon_status", lambda: (True, "Active"))

    async def run() -> None:
        app = KBLApp()
        async with app.run_test() as pilot:
            await pilot.pause()
            await pilot.click("#pre-min")
            await pilot.pause()
            assert abs(state["brightness"] - 0.005) < 1e-6
            await pilot.press("k")
            await pilot.pause()
            assert backend.get_keys_only_wake() is True
            await pilot.press("escape")
            await pilot.pause()
            assert not app.is_running

    asyncio.run(run())

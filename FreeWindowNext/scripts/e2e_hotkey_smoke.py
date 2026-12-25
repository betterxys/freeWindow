#!/usr/bin/env python3
"""
FreeWindowNext Real-Machine E2E Hotkey & Window Automation Smoke Test
- Non-destructive: creates its own lightweight temporary AppKit standard window, backs up & restores
  ~/.freewindow/layouts/next-default.json, never moves user windows, and cleans up 100% on exit.
- Verifies:
  1. Running FreeWindowNext process health, single-instance lock, ax_trusted=true, hotkey_conflicts=0
  2. Ctrl+Opt+Space QuickSwitcher panel expands properly (height >= 180pt, never collapsed), responds to Down/Esc, logs opened+cancelled
  3. Ctrl+Opt+Left / Right / Up / Center snap real window frames accurately + JSONL window_snap events
  4. Ctrl+Opt+N (moveNextDisplay) & Ctrl+Opt+Tab (focusOtherDisplay) on dual-display setups (graceful skip on single display)
  5. Ctrl+Opt+S / Ctrl+Opt+R layout save & restore (scoped strictly to temporary test window so user windows are untouched)
"""

import datetime
import json
import os
import pathlib
import signal
import subprocess
import sys
import tempfile
import time

LOGS_DIR = pathlib.Path.home() / ".freewindow" / "logs"
LAYOUT_FILE = pathlib.Path.home() / ".freewindow" / "layouts" / "next-default.json"
CONFIG_FILE = pathlib.Path.home() / ".freewindow" / "next-config.json"
LOCK_FILE = pathlib.Path.home() / ".freewindow" / "next.instance.lock"

SWIFT_HELPER_SOURCE = r"""
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

// Usage:
//   helper probe
//   helper post <keyCode> <ctrl:0|1> <opt:0|1>
//   helper window <readyFile> <x> <y> <w> <h>
let args = CommandLine.arguments
guard args.count >= 2 else { exit(2) }
let mode = args[1]

func screenList() -> [[String: Any]] {
    guard let primary = NSScreen.screens.first else { return [] }
    let ph = primary.frame.height
    return NSScreen.screens.enumerated().map { idx, s in
        let vf = s.visibleFrame
        let axY = ph - (vf.origin.y + vf.size.height)
        return [
            "index": idx,
            "name": s.localizedName,
            "x": Int(round(vf.origin.x)),
            "y": Int(round(axY)),
            "w": Int(round(vf.size.width)),
            "h": Int(round(vf.size.height))
        ]
    }
}

func windowsForPID(_ targetPid: Int32) -> [[String: Any]] {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
        return []
    }
    var out: [[String: Any]] = []
    for info in list {
        guard let pidNum = info[kCGWindowOwnerPID as String] as? NSNumber,
              pidNum.int32Value == targetPid,
              let boundsDict = info[kCGWindowBounds as String] as? NSDictionary else { continue }
        var rect = CGRect.zero
        guard CGRectMakeWithDictionaryRepresentation(boundsDict, &rect) else { continue }
        out.append([
            "id": (info[kCGWindowNumber as String] as? Int) ?? 0,
            "layer": (info[kCGWindowLayer as String] as? Int) ?? 0,
            "x": Int(round(rect.origin.x)),
            "y": Int(round(rect.origin.y)),
            "w": Int(round(rect.size.width)),
            "h": Int(round(rect.size.height))
        ])
    }
    return out
}

if mode == "probe" {
    let targetPid = args.count >= 3 ? Int32(args[2]) ?? -1 : -1
    let payload: [String: Any] = [
        "ax_trusted": AXIsProcessTrusted(),
        "screens": screenList(),
        "windows": targetPid > 0 ? windowsForPID(targetPid) : []
    ]
    let data = try! JSONSerialization.data(withJSONObject: payload, options: [])
    print(String(data: data, encoding: .utf8)!)
    exit(0)
}

if mode == "post" {
    guard args.count >= 5,
          let keyCode = UInt16(args[2]),
          let useCtrl = Int(args[3]),
          let useOpt = Int(args[4]) else { exit(2) }
    var flags: CGEventFlags = []
    if useCtrl != 0 { flags.insert(.maskControl) }
    if useOpt != 0 { flags.insert(.maskAlternate) }
    guard let src = CGEventSource(stateID: .hidSystemState),
          let down = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: true),
          let up = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: false) else {
        fputs("Failed to create CGEvent\n", stderr)
        exit(3)
    }
    down.flags = flags
    up.flags = flags
    down.post(tap: .cghidEventTap)
    usleep(55_000)
    up.post(tap: .cghidEventTap)
    exit(0)
}

if mode == "drag" {
    guard args.count >= 6,
          let x1 = Double(args[2]),
          let y1 = Double(args[3]),
          let x2 = Double(args[4]),
          let y2 = Double(args[5]) else { exit(2) }
    guard let src = CGEventSource(stateID: .hidSystemState) else { exit(3) }
    let start = CGPoint(x: x1, y: y1)
    let end = CGPoint(x: x2, y: y2)
    let move0 = CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: start, mouseButton: .left)!
    move0.post(tap: .cghidEventTap)
    usleep(40_000)
    let down = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: start, mouseButton: .left)!
    down.post(tap: .cghidEventTap)
    usleep(60_000)
    let steps = 14
    for i in 1...steps {
        let t = Double(i) / Double(steps)
        let pt = CGPoint(x: x1 + (x2 - x1) * t, y: y1 + (y2 - y1) * t)
        let drag = CGEvent(mouseEventSource: src, mouseType: .leftMouseDragged, mouseCursorPosition: pt, mouseButton: .left)!
        drag.post(tap: .cghidEventTap)
        usleep(18_000)
    }
    usleep(40_000)
    let up = CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: end, mouseButton: .left)!
    up.post(tap: .cghidEventTap)
    exit(0)
}

if mode == "window" {
    guard args.count >= 7,
          let x = Double(args[3]),
          let y = Double(args[4]),
          let w = Double(args[5]),
          let h = Double(args[6]) else { exit(2) }
    let readyFile = args[2]
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)

    class Delegate: NSObject, NSApplicationDelegate {
        var win: NSWindow?
        let rect: NSRect
        let readyFile: String
        init(rect: NSRect, readyFile: String) {
            self.rect = rect
            self.readyFile = readyFile
        }
        func applicationDidFinishLaunching(_ notification: Notification) {
            let window = NSWindow(
                contentRect: rect,
                styleMask: [.titled, .closable, .resizable, .miniaturizable],
                backing: .buffered,
                defer: false
            )
            window.title = "FreeWindowNext-E2E-TestWindow"
            window.isReleasedWhenClosed = false
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            self.win = window
            try? "\(ProcessInfo.processInfo.processIdentifier)".write(toFile: readyFile, atomically: true, encoding: .utf8)
        }
    }

    let del = Delegate(rect: NSRect(x: x, y: y, width: w, height: h), readyFile: readyFile)
    app.delegate = del
    app.run()
}
"""


def today_log_path() -> pathlib.Path:
    return LOGS_DIR / f"{datetime.date.today().isoformat()}.jsonl"


def read_log_records(path: pathlib.Path) -> list:
    if not path.exists():
        return []
    out = []
    for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            out.append(json.loads(line))
        except Exception:
            pass
    return out


def wait_for_events(path: pathlib.Path, start_idx: int, wanted_event: str, timeout: float = 2.0, predicate=None):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        recs = read_log_records(path)
        for r in recs[start_idx:]:
            if r.get("event") == wanted_event:
                if predicate is None or predicate(r):
                    return r
        time.sleep(0.08)
    return None


def find_freewindow_pids() -> list:
    res = subprocess.run(
        ["pgrep", "-f", "FreeWindowNext.app/Contents/MacOS/FreeWindowNext"],
        capture_output=True,
        text=True,
    )
    if res.returncode != 0:
        return []
    return [int(x) for x in res.stdout.strip().splitlines() if x.strip().isdigit()]


def compile_helper(tmp_dir: pathlib.Path) -> pathlib.Path:
    src = tmp_dir / "e2e_helper.swift"
    bin_path = tmp_dir / "e2e_helper"
    src.write_text(SWIFT_HELPER_SOURCE, encoding="utf-8")
    subprocess.run(
        ["swiftc", "-O", str(src), "-o", str(bin_path), "-framework", "AppKit", "-framework", "ApplicationServices"],
        check=True,
        capture_output=True,
        text=True,
    )
    return bin_path


def probe(helper: pathlib.Path, target_pid: int = -1) -> dict:
    cmd = [str(helper), "probe"]
    if target_pid > 0:
        cmd.append(str(target_pid))
    out = subprocess.check_output(cmd, text=True)
    return json.loads(out)


def post_key(helper: pathlib.Path, key_code: int, ctrl: bool = False, opt: bool = False) -> None:
    subprocess.run([str(helper), "post", str(key_code), "1" if ctrl else "0", "1" if opt else "0"], check=True)


def drag_mouse(helper: pathlib.Path, x1: float, y1: float, x2: float, y2: float) -> None:
    subprocess.run([str(helper), "drag", str(x1), str(y1), str(x2), str(y2)], check=True)


def capture_window_png(win_id: int, out_path: pathlib.Path) -> bool:
    out_path.parent.mkdir(parents=True, exist_ok=True)
    res = subprocess.run(
        ["screencapture", "-x", "-o", "-l", str(win_id), str(out_path)],
        capture_output=True,
        text=True,
    )
    return res.returncode == 0 and out_path.exists() and out_path.stat().st_size > 0


def approx(a: int, b: int, tol: int = 32) -> bool:
    return abs(a - b) <= tol


def find_screen_for_rect(rect: dict, screens: list):
    cx = rect["x"] + rect["w"] / 2.0
    cy = rect["y"] + rect["h"] / 2.0
    for s in screens:
        if s["x"] <= cx <= s["x"] + s["w"] and s["y"] <= cy <= s["y"] + s["h"]:
            return s
    return screens[0] if screens else None


def main() -> int:
    capture_dir = None
    if "--capture-dir" in sys.argv:
        i = sys.argv.index("--capture-dir")
        if i + 1 < len(sys.argv):
            capture_dir = pathlib.Path(sys.argv[i + 1])

    results = []
    def record(name: str, status: str, detail: str):
        results.append({"name": name, "status": status, "detail": detail})
        print(f"  [{status}] {name}: {detail}")

    print("=== FreeWindowNext Real-Machine E2E Hotkey Smoke Test ===")
    pids = find_freewindow_pids()
    if len(pids) != 1:
        record("Process Health", "FAIL", f"Expected 1 FreeWindowNext instance, found {pids}")
        return 1
    fw_pid = pids[0]
    record("Process Health", "PASS", f"Single instance PID={fw_pid} running")

    log_path = today_log_path()
    initial_recs = read_log_records(log_path)
    ax_trusted = None
    hotkey_conflicts = None
    for r in initial_recs:
        p = r.get("payload") or {}
        if r.get("event") in ("app_started", "ax_trust_changed") and "ax_trusted" in p:
            ax_trusted = (str(p["ax_trusted"]).lower() == "true")
        if r.get("event") == "app_started" and "hotkey_conflicts" in p:
            hotkey_conflicts = int(p["hotkey_conflicts"])

    if ax_trusted is True and hotkey_conflicts == 0:
        record("AX Trust & Hotkeys", "PASS", f"ax_trusted=true, hotkey_conflicts=0")
    else:
        record("AX Trust & Hotkeys", "FAIL", f"ax_trusted={ax_trusted}, hotkey_conflicts={hotkey_conflicts}")
        return 1

    backup_layout = LAYOUT_FILE.read_bytes() if LAYOUT_FILE.exists() else None
    backup_config = CONFIG_FILE.read_bytes() if CONFIG_FILE.exists() else None
    test_win_proc = None

    with tempfile.TemporaryDirectory(prefix="fw-next-e2e-") as td:
        tmp_dir = pathlib.Path(td)
        helper = compile_helper(tmp_dir)
        env_info = probe(helper, fw_pid)
        screens = env_info["screens"]
        if not env_info["ax_trusted"]:
            record("Terminal CGEvent Permission", "FAIL", "Current shell lacks AXIsProcessTrusted() to post real keyboard events")
            return 1
        record("Terminal CGEvent & Displays", "PASS", f"shell ax_trusted=true, displays={len(screens)} ({[s['name'] for s in screens]})")

        try:
            # --- TEST 0: PetHUD Clock Capsule Size, Optional Capture & Real-Machine Drag ---
            pet_wins = [w for w in env_info["windows"] if w["layer"] == 3 and w["w"] >= 180 and w["w"] < 320]
            if pet_wins:
                pw = pet_wins[0]
                if pw["w"] >= 210 and pw["h"] >= 70:
                    record("PetHUD Clock Capsule Geometry", "PASS", f"panel={pw['w']}x{pw['h']}pt at ({pw['x']},{pw['y']}) id={pw['id']}")
                else:
                    record("PetHUD Clock Capsule Geometry", "FAIL", f"collapsed panel={pw}")
                if capture_dir is not None and pw.get("id", 0) > 0:
                    ok_cap = capture_window_png(pw["id"], capture_dir / "pet-hud-after.png")
                    record("PetHUD Screenshot Capture", "PASS" if ok_cap else "FAIL", f"saved={ok_cap} path={capture_dir / 'pet-hud-after.png'}")
                # Real mouse drag on clock capsule center (-90px X, -60px Y), verify move + next-config.json persist, then drag back
                cx = pw["x"] + pw["w"] / 2.0
                cy = pw["y"] + pw["h"] - 34.0
                dx, dy = -90.0, -60.0
                drag_mouse(helper, cx, cy, cx + dx, cy + dy)
                time.sleep(0.65)
                after_wins = [w for w in probe(helper, fw_pid)["windows"] if w["layer"] == 3 and w["w"] >= 180 and w["w"] < 320]
                moved_ok = False
                persisted_ok = False
                if after_wins:
                    pw2 = after_wins[0]
                    moved_ok = abs((pw2["x"] - pw["x"]) - dx) <= 20 and abs((pw2["y"] - pw["y"]) - dy) <= 20
                    if CONFIG_FILE.exists():
                        try:
                            cfg = json.loads(CONFIG_FILE.read_text(encoding="utf-8"))
                            persisted_ok = cfg.get("petOriginX") is not None and cfg.get("petOriginY") is not None
                        except Exception:
                            persisted_ok = False
                    # Drag back to original position cleanly
                    cx2 = pw2["x"] + pw2["w"] / 2.0
                    cy2 = pw2["y"] + pw2["h"] - 34.0
                    drag_mouse(helper, cx2, cy2, cx, cy)
                    time.sleep(0.55)
                if moved_ok and persisted_ok:
                    record("PetHUD Real-Machine Drag & Persist", "PASS", f"moved ({pw['x']},{pw['y']}) -> ({after_wins[0]['x']},{after_wins[0]['y']}) & saved next-config.json, restored")
                else:
                    record("PetHUD Real-Machine Drag & Persist", "FAIL", f"moved_ok={moved_ok} persisted_ok={persisted_ok} before={pw} after={after_wins}")
            else:
                record("PetHUD Clock Capsule Geometry", "SKIP", f"Pet HUD currently hidden (e.g. meeting/DND), fw_wins={env_info['windows']}")

            # --- TEST 1: Ctrl+Opt+Space QuickSwitcher Panel Height & Dismiss ---
            idx0 = len(read_log_records(log_path))
            post_key(helper, 49, ctrl=True, opt=True)  # Space
            opened_ev = wait_for_events(log_path, idx0, "quick_switch_opened", timeout=2.0)
            time.sleep(0.25)
            fw_wins = probe(helper, fw_pid)["windows"]
            qs_wins = [w for w in fw_wins if w["w"] >= 450]
            if opened_ev and qs_wins:
                qs_h = qs_wins[0]["h"]
                qs_w = qs_wins[0]["w"]
                win_cnt = int((opened_ev.get("payload") or {}).get("window_count", 0))
                if capture_dir is not None and qs_wins[0].get("id", 0) > 0:
                    ok_qcap = capture_window_png(qs_wins[0]["id"], capture_dir / "quick-switcher-after.png")
                    record("QuickSwitcher Screenshot Capture", "PASS" if ok_qcap else "FAIL", f"saved={ok_qcap} path={capture_dir / 'quick-switcher-after.png'}")
                if qs_h >= 180 or (win_cnt <= 2 and qs_h >= 110):
                    record("Ctrl+Opt+Space QuickSwitcher Height", "PASS", f"panel={qs_w}x{qs_h}pt for {win_cnt} windows (non-collapsed)")
                else:
                    record("Ctrl+Opt+Space QuickSwitcher Height", "FAIL", f"panel collapsed to {qs_w}x{qs_h}pt for {win_cnt} windows")
            else:
                record("Ctrl+Opt+Space QuickSwitcher Height", "FAIL", f"opened_ev={bool(opened_ev)}, fw_wins={fw_wins}")

            # Navigate Down + Esc to dismiss cleanly
            post_key(helper, 125)  # Down
            time.sleep(0.15)
            post_key(helper, 53)   # Esc
            cancelled_ev = wait_for_events(log_path, idx0, "quick_switch_cancelled", timeout=2.0)
            time.sleep(0.2)
            qs_after = [w for w in probe(helper, fw_pid)["windows"] if w["w"] >= 450]
            if cancelled_ev and not qs_after:
                record("QuickSwitcher Down + Esc Dismiss", "PASS", "Closed cleanly and logged quick_switch_cancelled")
            else:
                record("QuickSwitcher Down + Esc Dismiss", "FAIL", f"cancelled_ev={bool(cancelled_ev)}, remaining={qs_after}")

            # --- Launch isolated temporary test window ---
            ready_file = tmp_dir / "ready.txt"
            test_win_proc = subprocess.Popen([str(helper), "window", str(ready_file), "320", "220", "520", "380"])
            deadline = time.monotonic() + 5.0
            while not ready_file.exists() and time.monotonic() < deadline:
                time.sleep(0.05)
            if not ready_file.exists():
                record("Temp Test Window", "FAIL", "Temporary AppKit test window failed to start")
                return 1
            test_pid = int(ready_file.read_text().strip())
            time.sleep(0.45)

            def get_test_rect():
                wins = [w for w in probe(helper, test_pid)["windows"] if w["layer"] == 0]
                return wins[0] if wins else None

            base_rect = get_test_rect()
            if not base_rect:
                record("Temp Test Window", "FAIL", "Could not observe temp test window via CGWindowList")
                return 1
            s0 = find_screen_for_rect(base_rect, screens)
            record("Temp Test Window", "PASS", f"pid={test_pid} initial={base_rect} on {s0['name']}")

            # --- TEST 2: Left / Right / Maximize / Center Snap ---
            snap_cases = [
                ("Ctrl+Opt+Left (leftHalf)", 123, "leftHalf",
                 lambda r, s: approx(r["x"], s["x"]) and approx(r["w"], s["w"] // 2) and approx(r["h"], s["h"])),
                ("Ctrl+Opt+Right (rightHalf)", 124, "rightHalf",
                 lambda r, s: approx(r["x"], s["x"] + s["w"] // 2) and approx(r["w"], s["w"] - s["w"] // 2) and approx(r["h"], s["h"])),
                ("Ctrl+Opt+Up (maximize)", 126, "maximize",
                 lambda r, s: approx(r["x"], s["x"]) and approx(r["w"], s["w"]) and approx(r["h"], s["h"])),
            ]
            for label, code, action, check_fn in snap_cases:
                idx = len(read_log_records(log_path))
                post_key(helper, code, ctrl=True, opt=True)
                ev = wait_for_events(log_path, idx, "window_snap", timeout=2.0,
                                     predicate=lambda r, a=action: (r.get("payload") or {}).get("action") == a)
                time.sleep(0.25)
                rect = get_test_rect()
                scr = find_screen_for_rect(rect, screens) if rect else s0
                if ev and rect and check_fn(rect, scr):
                    record(label, "PASS", f"frame={rect} logged={action}")
                else:
                    record(label, "FAIL", f"ev={bool(ev)} frame={rect} screen={scr}")

            # First snap leftHalf so window is narrower than screen, then test Center
            post_key(helper, 123, ctrl=True, opt=True)
            time.sleep(0.25)
            idx = len(read_log_records(log_path))
            post_key(helper, 8, ctrl=True, opt=True)  # C
            ev_c = wait_for_events(log_path, idx, "window_snap", timeout=2.0,
                                   predicate=lambda r: (r.get("payload") or {}).get("action") == "center")
            time.sleep(0.25)
            rect_c = get_test_rect()
            scr_c = find_screen_for_rect(rect_c, screens) if rect_c else s0
            expected_cx = scr_c["x"] + (scr_c["w"] - rect_c["w"]) // 2 if rect_c else 0
            if ev_c and rect_c and approx(rect_c["x"], expected_cx):
                record("Ctrl+Opt+C (center)", "PASS", f"frame={rect_c} centered on {scr_c['name']}")
            else:
                record("Ctrl+Opt+C (center)", "FAIL", f"ev={bool(ev_c)} frame={rect_c} expected_x={expected_cx}")

            # --- TEST 3: Dual-Display Move (Ctrl+Opt+N) ---
            if len(screens) >= 2:
                before_n = get_test_rect()
                scr_before = find_screen_for_rect(before_n, screens)
                idx = len(read_log_records(log_path))
                post_key(helper, 45, ctrl=True, opt=True)  # N
                ev_n = wait_for_events(log_path, idx, "window_snap", timeout=2.0,
                                       predicate=lambda r: (r.get("payload") or {}).get("action") == "moveNextDisplay")
                time.sleep(0.35)
                after_n = get_test_rect()
                scr_after = find_screen_for_rect(after_n, screens) if after_n else None
                if ev_n and scr_after and scr_after["index"] != scr_before["index"]:
                    record("Ctrl+Opt+N (moveNextDisplay)", "PASS", f"moved from {scr_before['name']} -> {scr_after['name']} ({after_n})")
                else:
                    record("Ctrl+Opt+N (moveNextDisplay)", "FAIL", f"ev={bool(ev_n)} before={scr_before} after={scr_after} rect={after_n}")

                # Move back so test window returns to original screen
                post_key(helper, 45, ctrl=True, opt=True)
                time.sleep(0.35)
            else:
                record("Ctrl+Opt+N (moveNextDisplay)", "SKIP", "Only 1 display connected")

            # --- TEST 4: Layout Save (Ctrl+Opt+S) & Isolated Restore (Ctrl+Opt+R) ---
            # Run BEFORE Ctrl+Opt+Tab so temporary test window stays focused the whole time (zero impact on user windows).
            post_key(helper, 123, ctrl=True, opt=True)  # snap temp window to leftHalf
            time.sleep(0.25)
            saved_left = get_test_rect()

            idx = len(read_log_records(log_path))
            post_key(helper, 1, ctrl=True, opt=True)  # S (saveLayout)
            ev_s = wait_for_events(log_path, idx, "layout_saved", timeout=2.0)
            if ev_s and LAYOUT_FILE.exists():
                mode = oct(LAYOUT_FILE.stat().st_mode & 0o777)
                record("Ctrl+Opt+S (saveLayout)", "PASS", f"saved count={(ev_s.get('payload') or {}).get('count')}, mode={mode}")
                # Filter next-default.json to ONLY our temporary test window so Ctrl+Opt+R NEVER touches user windows!
                snap = json.loads(LAYOUT_FILE.read_text(encoding="utf-8"))
                snap["windows"] = [w for w in snap.get("windows", []) if w.get("titleHint", "").startswith("FreeWindowNext-E2E")]
                LAYOUT_FILE.write_text(json.dumps(snap, ensure_ascii=False), encoding="utf-8")
                os.chmod(LAYOUT_FILE, 0o600)

                # Move temp window to rightHalf, then restore via Ctrl+Opt+R
                post_key(helper, 124, ctrl=True, opt=True)
                time.sleep(0.25)
                moved_right = get_test_rect()

                idx = len(read_log_records(log_path))
                post_key(helper, 15, ctrl=True, opt=True)  # R (restoreLayout)
                ev_r = wait_for_events(log_path, idx, "layout_restored", timeout=2.0)
                time.sleep(0.3)
                restored_rect = get_test_rect()
                if ev_r and saved_left and moved_right and restored_rect and approx(restored_rect["x"], saved_left["x"]) and not approx(moved_right["x"], saved_left["x"]):
                    record("Ctrl+Opt+R (restoreLayout)", "PASS", f"restored {moved_right['x']} -> {restored_rect['x']} (expected {saved_left['x']})")
                else:
                    record("Ctrl+Opt+R (restoreLayout)", "FAIL", f"ev={bool(ev_r)} saved={saved_left} moved={moved_right} restored={restored_rect}")
            else:
                record("Ctrl+Opt+S / R (layout)", "FAIL", f"ev_s={bool(ev_s)} exists={LAYOUT_FILE.exists()}")

            # --- TEST 5: Cross-Display Focus (Ctrl+Opt+Tab) ---
            if len(screens) >= 2:
                idx = len(read_log_records(log_path))
                post_key(helper, 48, ctrl=True, opt=True)  # Tab
                ev_tab = wait_for_events(log_path, idx, "focus_other_display", timeout=1.5)
                if not ev_tab:
                    ev_tab_empty = wait_for_events(log_path, idx, "focus_other_display_empty", timeout=0.6)
                    if ev_tab_empty:
                        record("Ctrl+Opt+Tab (focusOtherDisplay)", "PASS", "Triggered gracefully (other display currently empty)")
                    else:
                        record("Ctrl+Opt+Tab (focusOtherDisplay)", "FAIL", "No focus_other_display event logged")
                else:
                    record("Ctrl+Opt+Tab (focusOtherDisplay)", "PASS", f"focused target_app={(ev_tab.get('payload') or {}).get('target_app')}")
            else:
                record("Ctrl+Opt+Tab (focusOtherDisplay)", "SKIP", "Only 1 display connected")

        finally:
            if test_win_proc and test_win_proc.poll() is None:
                test_win_proc.terminate()
                try:
                    test_win_proc.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    test_win_proc.kill()
            if backup_layout is not None:
                LAYOUT_FILE.write_bytes(backup_layout)
                os.chmod(LAYOUT_FILE, 0o600)
            elif LAYOUT_FILE.exists():
                LAYOUT_FILE.unlink()
            if backup_config is not None:
                CONFIG_FILE.write_bytes(backup_config)
                os.chmod(CONFIG_FILE, 0o600)

    failed = [r for r in results if r["status"] == "FAIL"]
    passed = [r for r in results if r["status"] == "PASS"]
    skipped = [r for r in results if r["status"] == "SKIP"]
    print(f"=== E2E Summary: {len(passed)} passed, {len(failed)} failed, {len(skipped)} skipped ===")
    return 0 if not failed else 1


if __name__ == "__main__":
    sys.exit(main())

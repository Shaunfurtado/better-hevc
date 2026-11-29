"""Compare Better HEVC and VLC desktop on one local video shorter than six seconds."""

import argparse
import ctypes
from ctypes import wintypes
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
import uuid


class AuditError(Exception):
    """Messages from the harness contain no source filename or native log text."""


QT_OPTIONS = [
    "--ignore-config", "--intf=qt", "--no-qt-recentplay", "--no-qt-updates-notif",
    "--no-qt-privacy-ask", "--qt-continue=0", "--no-qt-video-autoresize",
    "--no-qt-system-tray", "--no-metadata-network-access", "--no-media-library",
    "--no-one-instance", "--no-video-title-show", "--gain=0", "--play-and-exit",
]


def window_size(pid, target=None):
    """Read the largest visible client. Resize only during the untimed Qt warmup."""
    ui = ctypes.windll.user32
    windows = []
    callback_type = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HWND, wintypes.LPARAM)

    @callback_type
    def inspect(handle, unused):
        handle = wintypes.HWND(handle)
        owner = wintypes.DWORD()
        ui.GetWindowThreadProcessId(handle, ctypes.byref(owner))
        if owner.value == pid and ui.IsWindowVisible(handle):
            rect = wintypes.RECT()
            if ui.GetClientRect(handle, ctypes.byref(rect)) and rect.right > 0 and rect.bottom > 0:
                windows.append((rect.right, rect.bottom, handle))
        return True

    ui.EnumWindows(inspect, 0)
    if not windows:
        return None
    width, height, handle = max(windows, key=lambda item: item[0] * item[1])
    if target is not None and target != [width, height]:
        outer = wintypes.RECT()
        if ui.GetWindowRect(handle, ctypes.byref(outer)):
            new_width = target[0] + outer.right - outer.left - width
            new_height = target[1] + outer.bottom - outer.top - height
            ui.SetWindowPos(handle, None, 0, 0, new_width, new_height, 0x16)  # size only
    return [width, height]


def total_cpu_ms(handle):
    stamps = [wintypes.FILETIME() for _ in range(4)]
    if not ctypes.windll.kernel32.GetProcessTimes(handle, *[ctypes.byref(t) for t in stamps]):
        raise AuditError("Windows could not read the process CPU time.")
    ticks = sum((s.dwHighDateTime << 32) | s.dwLowDateTime for s in stamps[2:])
    return round(ticks / 10000)


def observe(command, folder, env, psutil, *, find_engine=False, target_size=None):
    kernel = ctypes.windll.kernel32
    # Keep a query handle open until exit so CPU time includes process teardown.
    kernel.OpenProcess.restype = wintypes.HANDLE
    started = time.perf_counter()
    with subprocess.Popen(command, cwd=folder, env=env, stdin=subprocess.DEVNULL,
                          stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) as proc:
        handle = wintypes.HANDLE(kernel.OpenProcess(0x1000, False, proc.pid))
        try:
            if not handle:
                raise AuditError("Windows could not open the player process for measurement.")
            watched = psutil.Process(proc.pid)
            peak_bytes, client, engine = 0, None, None
            next_window_check, next_module_check = 0.0, 0.0
            while proc.poll() is None:
                elapsed = time.perf_counter() - started
                if elapsed > 30:
                    raise AuditError("A playback process exceeded its 30-second timeout.")
                try:
                    peak_bytes = max(peak_bytes, watched.memory_info().peak_wset)
                    if find_engine and engine is None and elapsed >= next_module_check:
                        next_module_check = elapsed + 0.25
                        for module in watched.memory_maps(grouped=False):
                            if Path(module.path).name.lower() == "libvlc.dll":
                                engine = Path(module.path).resolve().parent
                                break
                except psutil.NoSuchProcess:
                    break
                # Check again after layout has settled; each frontend can impose a minimum size.
                if elapsed >= next_window_check:
                    size = window_size(proc.pid, target_size)
                    if size:
                        client = size
                    next_window_check = elapsed + (1.0 if client else 0.1)
                time.sleep(0.025)
            proc.wait(timeout=1)
            wall_ms = round((time.perf_counter() - started) * 1000)
            if proc.returncode or not peak_bytes or not client:
                raise AuditError("The process failed or no visible player window was observed.")
            result = {"wallMs": wall_ms, "cpuMs": total_cpu_ms(handle),
                      "peakMiB": round(peak_bytes / 1048576, 1), "clientPixels": client}
            return result, engine
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait(timeout=5)
            if handle:
                kernel.CloseHandle(handle)


def app_trial(player, clip, folder, psutil, *, find_engine=False):
    output = folder / (uuid.uuid4().hex + ".json")
    row, engine = observe([player, "--probe", clip, output], folder, os.environ.copy(), psutil,
                          find_engine=find_engine)
    try:
        probe = json.loads(output.read_text(encoding="utf-8-sig"))
    except (OSError, ValueError):
        raise AuditError("Better HEVC did not produce a readable probe report.") from None
    if not (probe.get("success") is True and probe.get("mode") == "auto"
            and probe.get("exitReason") == "end-of-file" and probe.get("displayed", 0) > 0
            and 0 < probe.get("durationMs", 0) < 6000):
        raise AuditError("Use a playable video shorter than six seconds that reaches EOF in Better HEVC.")
    version = re.match(r"^3\.\d+\.\d+", str(probe.get("engineVersion", "")))
    if not version:
        raise AuditError("The probe did not identify a supported libVLC 3 runtime.")
    row.update(durationMs=probe["durationMs"], firstFrameMs=probe["firstFrameMs"],
               displayed=probe["displayed"], lost=probe["lost"], engineVersion=version.group())
    return row, engine


def compare(args, psutil):
    with tempfile.TemporaryDirectory(prefix="better-hevc-vlc-") as temp:
        folder = Path(temp)
        clip, player = args.media.resolve(), args.player.resolve()
        if not clip.is_file() or not player.is_file():
            raise AuditError("A local media file and Better HEVC executable are required.")
        if ctypes.windll.kernel32.GetDriveTypeW(clip.anchor) == 4:
            raise AuditError("Copy the clip to a local drive before measuring playback.")
        player_digest = hashlib.sha256(player.read_bytes()).hexdigest()
        warmup, runtime = app_trial(player, clip, folder, psutil, find_engine=True)
        if runtime is None:
            raise AuditError("The loaded libVLC directory could not be identified.")
        if args.vlc_dir and runtime != args.vlc_dir.resolve():
            raise AuditError("The supplied VLC directory differs from the runtime loaded by Better HEVC.")
        if not (runtime / "plugins/plugins.dat").is_file():
            raise AuditError("The selected runtime needs a VLC plugin cache for a matched comparison.")
        qt = folder / "desktop"
        (qt / "portable").mkdir(parents=True)
        # A fresh launch named vlc.exe advanced the ordinary VLC preferences'
        # modification time on the test laptop despite an explicit private config.
        # A private process name avoided this side effect with identical binaries.
        qt_exe = qt / "VlcDesktopAudit.exe"
        shutil.copy2(runtime / "vlc.exe", qt_exe)
        for name in ("libvlc.dll", "libvlccore.dll"):
            shutil.copy2(runtime / name, qt / name)
        env = dict(os.environ, VLC_PLUGIN_PATH=str(runtime / "plugins"), VLC_DATA_PATH=str(runtime))
        qt_command = [qt_exe, *QT_OPTIONS, "--config=" + str(qt / "portable/vlcrc")]
        log = folder / "validation.log"
        observe([*qt_command, "--verbose=2", "--file-logging", f"--logfile={log}", clip],
                folder, env, psutil, target_size=warmup["clientPixels"])
        trace = log.read_text(encoding="utf-8-sig", errors="replace")
        if "Received first picture" not in trace or "EOF reached" not in trace:
            raise AuditError("VLC's untimed validation failed to confirm a first picture and EOF.")
        rows = []
        for repeat in range(1, args.repeats + 1):
            order = ("VLC", "Better HEVC") if repeat % 2 else ("Better HEVC", "VLC")
            for frontend in order:
                try:
                    if frontend == "VLC":
                        row, _ = observe([*qt_command, clip], folder, env, psutil)
                        if row["wallMs"] + 100 < warmup["durationMs"]:
                            raise AuditError("A timed VLC run exited before the expected clip length.")
                    else:
                        row, _ = app_trial(player, clip, folder, psutil)
                        if (row["engineVersion"], row["durationMs"]) != (warmup["engineVersion"], warmup["durationMs"]):
                            raise AuditError("The runtime version or clip duration changed between trials.")
                    row["success"] = True
                except AuditError as error:
                    row = {"success": False, "error": str(error)}
                rows.append(dict(frontend=frontend, repeat=repeat, **row))
        if hashlib.sha256(player.read_bytes()).hexdigest() != player_digest:
            raise AuditError("The player executable changed during the comparison.")
        summary = {}
        for frontend in ("Better HEVC", "VLC"):
            passed = [row for row in rows if row["frontend"] == frontend and row["success"]]
            summary[frontend] = {"passed": len(passed), "trials": args.repeats}
            if not passed:
                continue
            for metric in ("wallMs", "cpuMs", "peakMiB"):
                values = [row[metric] for row in passed]
                summary[frontend][metric] = {
                    "min": min(values), "median": statistics.median(values), "max": max(values)
                }
        return {"schema": 1, "playerSha256": player_digest, "qtProcessName": qt_exe.name,
                "qtValidationD3D11VA": "Using D3D11VA" in trace,
                "engineVersion": warmup["engineVersion"], "clipDurationMs": warmup["durationMs"],
                "repeats": args.repeats, "summary": summary, "trials": rows}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("media", type=Path, help="one local video shorter than six seconds")
    parser.add_argument("--player", type=Path, default=Path(__file__).resolve().parents[1] / "dist/BetterHevc.exe",
                        help="BetterHevc.exe (default: dist/BetterHevc.exe in this checkout)")
    parser.add_argument("--vlc-dir", type=Path, help="require Better HEVC to use this exact VLC directory")
    parser.add_argument("--repeats", type=int, default=3, help="timed trials per frontend (default: 3)")
    parser.add_argument("--output", type=Path, help="save anonymized JSON to a new file instead of stdout")
    args = parser.parse_args()
    if os.name != "nt" or ctypes.sizeof(ctypes.c_void_p) != 8:
        parser.error("run the comparison with 64-bit Python on an interactive Windows desktop")
    if not 1 <= args.repeats <= 100:
        parser.error("--repeats must be between 1 and 100")
    if args.output and (args.output.exists() or not args.output.parent.is_dir()):
        parser.error("--output must name a new file in an existing directory")
    try:
        import psutil
    except ImportError:
        parser.error("install the optional observer with: python -m pip install psutil")
    ctypes.windll.user32.SetProcessDPIAware()
    try:
        report = compare(args, psutil)
        document = json.dumps(report, indent=2) + "\n"
        if args.output:
            with args.output.open("x", encoding="utf-8") as output:
                output.write(document)
        else:
            sys.stdout.write(document)
        return 0 if all(row["success"] for row in report["trials"]) else 1
    except AuditError as error:
        sys.exit(str(error))
    except (OSError, ValueError, TypeError, KeyError, psutil.Error, subprocess.TimeoutExpired):
        sys.exit("Comparison failed while accessing a file, native process, or measurement.")


if __name__ == "__main__":
    sys.exit(main())

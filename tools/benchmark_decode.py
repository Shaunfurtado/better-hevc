"""Measure FFmpeg HEVC decode throughput. Requires Python 3 and FFmpeg/ffprobe on PATH."""

import argparse
import json
from pathlib import Path
import re
import statistics
import subprocess
import sys
import time


MODES = {
    "software": ["-hwaccel", "none"],
    "d3d11va": ["-hwaccel", "d3d11va", "-hwaccel_output_format", "d3d11"],
}


def run(command, timeout):
    # Keep input names and container metadata out of the public report, including failures.
    try:
        result = subprocess.run(command, stdin=subprocess.DEVNULL, capture_output=True,
                                encoding="utf-8", errors="replace", timeout=timeout)
    except subprocess.TimeoutExpired:
        raise ValueError(f"{command[0]} timed out after {timeout} seconds") from None
    if result.returncode:
        raise ValueError(f"{command[0]} exited with code {result.returncode}")
    return result


def probe(path):
    fields = ("codec_name,profile,width,height,codec_tag_string,pix_fmt,avg_frame_rate,"
              "duration,nb_frames,color_range,color_space,color_transfer")
    output = run(["ffprobe", "-v", "error", "-select_streams", "V:0", "-show_entries",
                  f"stream={fields}:stream_side_data=rotation", "-of", "json", str(path)], 30)
    streams = json.loads(output.stdout).get("streams", [])
    if not streams or streams[0].get("codec_name") != "hevc":
        raise ValueError("first video stream must be HEVC")
    return streams[0]


def decode(path, mode, seconds, seek=None):
    options = ["ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "info", "-xerror",
               "-nostats", "-progress", "pipe:1", "-benchmark", *MODES[mode], "-noautorotate"]
    if seek is not None:
        options += ["-ss", str(seek)]
    options += ["-i", str(path), "-map", "0:V:0", "-an", "-sn", "-dn"]
    options += ["-t", str(seconds)] if seek is None else ["-frames:v", "1"]
    options += ["-fps_mode", "passthrough", "-f", "null", "-"]
    start = time.perf_counter()
    result = run(options, max(60, seconds * 8))
    elapsed = time.perf_counter() - start
    if mode == "d3d11va" and not re.search(r"Video: wrapped_avframe, d3d11\b", result.stderr):
        raise ValueError("FFmpeg did not confirm D3D11 frame output")
    progress = dict(line.split("=", 1) for line in result.stdout.splitlines() if "=" in line)
    frames = int(progress.get("frame", 0))
    if progress.get("progress") != "end" or frames <= 0:
        raise ValueError("FFmpeg did not confirm a completed video sample")
    if seek is not None:
        if frames != 1:
            raise ValueError("midpoint seek did not produce one frame")
        return round(elapsed * 1000, 2)
    media_seconds = int(progress["out_time_us"]) / 1_000_000
    usage = re.search(r"bench: utime=([\d.]+)s stime=([\d.]+)s rtime=([\d.]+)s", result.stderr)
    memory = re.search(r"bench: maxrss=(\d+)KiB", result.stderr)
    if not usage or media_seconds <= 0:
        raise ValueError("missing benchmark timings")
    user, system, loop = map(float, usage.groups())
    return {
        "frames": frames, "media_seconds": round(media_seconds, 5),
        "process_wall_s": round(elapsed, 4), "ffmpeg_loop_s": loop,
        "process_fps": round(frames / elapsed, 2),
        "media_per_wall": round(media_seconds / elapsed, 3),
        "cpu_ms_per_frame": round((user + system) * 1000 / frames, 3),
        "ffmpeg_maxrss_mib": round(int(memory[1]) / 1024, 2) if memory else None,
    }


def benchmark(path, stream, args):
    modes = {mode: {"trials": []} for mode in MODES}
    duration = float(stream.get("duration", 0))
    midpoint = min(duration, args.seconds) / 2 if duration > 0 else None
    expected = int(stream["nb_frames"]) if 0 < duration <= args.seconds and stream.get("nb_frames") else None
    for index in range(args.runs + 1):
        # First pair primes OS and driver caches. Reverse the order every round.
        order = list(modes) if index % 2 == 0 else list(reversed(modes))
        for mode in order:
            group = modes[mode]
            if "error" in group:
                continue
            try:
                sample = decode(path, mode, args.seconds)
                if expected and sample["frames"] != expected:
                    raise ValueError(f"decoded {sample['frames']} of {expected} declared frames")
                if midpoint is not None:
                    sample["seek_process_ms"] = decode(path, mode, args.seconds, midpoint)
                if index:
                    group["trials"].append(sample)
            except ValueError as error:
                group["error"] = str(error)
    all_counts = {t["frames"] for m in modes.values() for t in m["trials"]}
    for group in modes.values():
        if len(all_counts) > 1:
            group["error"] = "inconsistent frame count across trials"
        if "error" not in group:
            group["median"] = {
                key: round(statistics.median(t[key] for t in group["trials"]), 4)
                for key, value in group["trials"][0].items() if value is not None
            }
    return modes


def compare_pixels(path, stream, seconds):
    formats = {
        "yuv420p": ("nv12", "yuv420p"),
        "yuvj420p": ("nv12", "yuv420p"),
        "yuv420p10le": ("p010le", "yuv420p10le"),
    }
    if stream.get("pix_fmt") not in formats:
        raise ValueError("pixel comparison supports 8- and 10-bit YUV 4:2:0")
    transfer, planar = formats[stream["pix_fmt"]]
    value_range = "full" if stream.get("color_range") == "pc" else "limited"
    hashes = {}
    for mode, options in MODES.items():
        filters = [f"scale=in_range={value_range}:out_range={value_range}", f"format={planar}"]
        if mode == "d3d11va":
            filters[:0] = ["hwdownload", f"format={transfer}"]
        command = ["ffmpeg", "-nostdin", "-hide_banner", "-v", "error", "-xerror",
                   *options, "-noautorotate", "-i", str(path), "-map", "0:V:0", "-an",
                   "-sn", "-dn", "-t", str(seconds), "-vf", ",".join(filters), "-fps_mode",
                   "passthrough", "-f", "framehash", "-hash", "sha256", "-"]
        rows = run(command, max(120, seconds * 20)).stdout.splitlines()
        # Compare timestamps, duration, byte count and hash. Keep all actual hashes private.
        hashes[mode] = [row for row in rows if row and not row.startswith("#")]
    reference, candidate = hashes["software"], hashes["d3d11va"]
    matches = sum(left == right for left, right in zip(reference, candidate))
    return {"seconds_cap": seconds, "software_frames": len(reference), "hardware_frames": len(candidate),
            "matching_frames": matches, "matched": 0 < matches == len(reference) == len(candidate)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("inputs", nargs="+", type=Path, help="local HEVC media in report order")
    parser.add_argument("--seconds", type=int, default=15, help="max media seconds per run (default 15)")
    parser.add_argument("--runs", type=int, default=3, help="timed rounds after one warm-up (default 3)")
    parser.add_argument("--verify-pixels", action="store_true",
                        help="compare one second of CPU and GPU frame hashes for 4:2:0 Main and Main 10")
    parser.add_argument("--output", type=Path, help="save JSON to a new file instead of stdout")
    args = parser.parse_args()
    if args.seconds <= 0 or args.runs <= 0:
        parser.error("--seconds and --runs must be positive")
    if args.output and args.output.exists():
        parser.error("choose a new output file")
    report = {"schema": 1, "ffmpeg": run(["ffmpeg", "-version"], 15).stdout.splitlines()[0],
              "seconds_cap": args.seconds, "measured_rounds": args.runs, "samples": []}
    success = True
    for i, path in enumerate(args.inputs, start=1):
        item = {"sample": i}
        report["samples"].append(item)
        try:
            if not path.is_file():
                raise ValueError("input is not a local file")
            path = path.resolve()
            item["stream"] = probe(path)
            item["modes"] = benchmark(path, item["stream"], args)
            if any("error" in m for m in item["modes"].values()):
                success = False
            if args.verify_pixels:
                item["pixel_comparison"] = compare_pixels(path, item["stream"], 1)
                if not item["pixel_comparison"]["matched"]:
                    success = False
        except ValueError as error:
            success = False
            item["error"] = str(error)
    document = json.dumps(report, indent=2) + "\n"
    if args.output:
        with args.output.open("x", encoding="utf-8") as output:
            output.write(document)
    else:
        sys.stdout.write(document)
    return 0 if success else 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError) as error:
        sys.exit(f"Benchmark could not run: {error}")

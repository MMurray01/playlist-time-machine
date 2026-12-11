#!/usr/bin/env python3
"""Capture App Store screenshots on the macOS runner.

Writes one folder per device class under ASC_SCREENSHOT_DIR (or RUNNER_TEMP/shots).
Does not stretch an iPhone capture onto another device. Each folder comes from
the matching simulator, at that simulator's native pixel size.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
IOS = ROOT / "ios"
OUTPUT = Path(os.environ.get("RUNNER_TEMP") or "/tmp") / "shots"

SLOTS = (
    {
        "folder": "iphone-69",
        "label": "iPhone 6.9-inch",
        "sizes": ("1320x2868", "1290x2796", "1260x2736"),
        "exact": ("iPhone 17 Pro Max", "iPhone 16 Pro Max", "iPhone 15 Pro Max", "iPhone 14 Pro Max"),
        "contains": (),
    },
    {
        "folder": "iphone-duo",
        "label": "iPhone Duo",
        # Apple's App Store sizes. Outer display is 1398x2034. Inner display
        # is 2007x2853. The iOS 27.1 simulator opens the inner display in
        # landscape, so the swapped sizes are accepted too.
        "sizes": ("1398x2034", "2034x1398", "2007x2853", "2853x2007"),
        "exact": ("iPhone Duo",),
        "contains": ("Duo",),
    },
    {
        "folder": "ipad-13",
        "label": "iPad 13-inch",
        "sizes": ("2064x2752", "2048x2732"),
        "exact": (),
        "contains": (
            "iPad Pro 13",
            "iPad Pro (13",
            "iPad Air 13",
            "iPad Air (13",
            "iPad Pro (12.9",
            "iPad Pro 12.9",
        ),
    },
)


def run(command: list[str], cwd: Path | None = None, check: bool = True) -> subprocess.CompletedProcess:
    print("+", " ".join(command), flush=True)
    return subprocess.run(command, cwd=cwd, check=check, text=True)


def png_size(path: Path) -> tuple[int, int]:
    data = path.read_bytes()
    return int.from_bytes(data[16:20], "big"), int.from_bytes(data[20:24], "big")


def simulators() -> list[dict]:
    raw = subprocess.check_output(["xcrun", "simctl", "list", "devices", "available", "-j"], text=True)
    found = []
    for runtime, entries in json.loads(raw)["devices"].items():
        if "iOS" not in runtime:
            continue
        for device in entries:
            if device.get("isAvailable", True):
                found.append(
                    {
                        "runtime": runtime,
                        "name": device.get("name") or "",
                        "udid": device["udid"],
                    }
                )
    return found


def rank(device: dict, slot: dict) -> tuple:
    name = device["name"]
    exact = slot["exact"]
    if name in exact:
        return (0, exact.index(name))
    lowered = name.lower()
    for index, needle in enumerate(slot["contains"]):
        if needle.lower() in lowered:
            return (1, index)
    return (9, 0)


def candidates(devices: list[dict], slot: dict) -> list[dict]:
    matched = [device for device in devices if rank(device, slot)[0] < 9]
    matched.sort(key=lambda device: device["runtime"], reverse=True)
    matched.sort(key=lambda device: rank(device, slot))
    return matched


DUO_SIZE_PREFERENCE = ("2007x2853", "2853x2007", "1398x2034", "2034x1398")
DUO_DISPLAYS = ("primary", "primary-1", "1", "3")


def version_tuple(name: str) -> tuple[int, ...]:
    stem = name.removeprefix("Xcode_").removesuffix(".app")
    parts: list[int] = []
    for piece in stem.split("."):
        if piece.isdigit():
            parts.append(int(piece))
        else:
            break
    return tuple(parts)


def xcode_supports_duo(path: Path) -> bool:
    parts = version_tuple(path.name)
    if len(parts) >= 2:
        return parts >= (27, 1)
    return len(parts) == 1 and parts[0] >= 28


def runtime_parts(runtime: str) -> tuple[int, ...]:
    numbers: list[int] = []
    current = ""
    for char in runtime:
        if char.isdigit():
            current += char
        elif current:
            numbers.append(int(current))
            current = ""
    if current:
        numbers.append(int(current))
    return tuple(numbers)


def runtime_has_duo(runtime: str) -> bool:
    parts = runtime_parts(runtime)
    if len(parts) >= 2:
        return (parts[0], parts[1]) >= (27, 1)
    return len(parts) == 1 and parts[0] >= 28


def duo_kind(token: str) -> str:
    width, _, height = token.partition("x")
    if not width.isdigit() or not height.isdigit():
        return "other"
    short, long = sorted((int(width), int(height)))
    if (short, long) == (1398, 2034):
        return "outer"
    if (short, long) == (2007, 2853):
        return "inner"
    return "other"


def paeth(left: int, up: int, up_left: int) -> int:
    estimate = left + up - up_left
    left_distance = abs(estimate - left)
    up_distance = abs(estimate - up)
    up_left_distance = abs(estimate - up_left)
    if left_distance <= up_distance and left_distance <= up_left_distance:
        return left
    if up_distance <= up_left_distance:
        return up
    return up_left


def unfilter(filter_type: int, current: bytearray, prior: bytearray, channels: int) -> bool:
    if filter_type == 0:
        return True
    if filter_type not in (1, 2, 3, 4):
        return False
    for index in range(len(current)):
        left = current[index - channels] if index >= channels else 0
        up = prior[index]
        up_left = prior[index - channels] if index >= channels else 0
        if filter_type == 1:
            predictor = left
        elif filter_type == 2:
            predictor = up
        elif filter_type == 3:
            predictor = (left + up) // 2
        else:
            predictor = paeth(left, up, up_left)
        current[index] = (current[index] + predictor) & 255
    return True


def png_samples(path: Path) -> list[tuple[int, int, int]] | None:
    data = path.read_bytes()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        return None
    pos = 8
    width = height = None
    bit_depth = color_type = interlace = None
    idat = bytearray()
    while pos + 12 <= len(data):
        length = int.from_bytes(data[pos : pos + 4], "big")
        kind = data[pos + 4 : pos + 8]
        chunk = data[pos + 8 : pos + 8 + length]
        pos += 12 + length
        if kind == b"IHDR" and len(chunk) >= 13:
            width = int.from_bytes(chunk[0:4], "big")
            height = int.from_bytes(chunk[4:8], "big")
            bit_depth = chunk[8]
            color_type = chunk[9]
            interlace = chunk[12]
        elif kind == b"IDAT":
            idat.extend(chunk)
        elif kind == b"IEND":
            break
    if not width or not height or bit_depth != 8 or interlace != 0 or color_type not in (2, 6):
        return None
    channels = 3 if color_type == 2 else 4
    try:
        raw = zlib.decompress(bytes(idat))
    except zlib.error:
        return None
    stride = width * channels
    samples: list[tuple[int, int, int]] = []
    prior = bytearray(stride)
    offset = 0
    row_step = max(1, height // 24)
    column_step = max(1, width // 24)
    for row in range(height):
        if offset + 1 + stride > len(raw):
            return None
        filter_type = raw[offset]
        offset += 1
        current = bytearray(raw[offset : offset + stride])
        offset += stride
        if not unfilter(filter_type, current, prior, channels):
            return None
        if row % row_step == 0:
            for column in range(0, width, column_step):
                index = column * channels
                samples.append((current[index], current[index + 1], current[index + 2]))
        prior = current
    return samples


def is_blank_png(path: Path) -> bool:
    samples = png_samples(path)
    if not samples:
        return False
    dark = sum(1 for red, green, blue in samples if red < 12 and green < 12 and blue < 12)
    return dark / len(samples) > 0.98


def boot(udid: str) -> None:
    subprocess.run(["xcrun", "simctl", "boot", udid], check=False)
    run(["xcrun", "simctl", "bootstatus", udid, "-b"])


def screenshot_size(udid: str, probe: Path, display: str | None = None) -> str:
    command = ["xcrun", "simctl", "io", udid, "screenshot"]
    if display is not None:
        command.append(f"--display={display}")
    command.append(str(probe))
    run(command)
    width, height = png_size(probe)
    return f"{width}x{height}"


def measure_duo(udid: str, probe: Path, accepted: set[str]) -> str:
    found: list[str] = []
    for display in DUO_DISPLAYS:
        path = probe.with_name(f"ptm-probe-{display}.png")
        result = subprocess.run(
            ["xcrun", "simctl", "io", udid, "screenshot", f"--display={display}", str(path)],
            check=False,
            text=True,
            capture_output=True,
        )
        if result.returncode != 0 or not path.is_file():
            detail = (result.stderr or result.stdout or "").strip()
            print(f"display {display} unavailable{(': ' + detail) if detail else ''}")
            continue
        width, height = png_size(path)
        token = f"{width}x{height}"
        blank = is_blank_png(path)
        print(f"display {display} is {token}{', blank' if blank else ''}")
        if token in accepted and not blank:
            found.append(token)
    if not found:
        token = screenshot_size(udid, probe)
        print(f"default screenshot is {token}")
        return token
    chosen = next((token for token in DUO_SIZE_PREFERENCE if token in found), found[0])
    live = sorted({duo_kind(token) for token in found})
    print(f"iPhone Duo live display size is {chosen} ({', '.join(live)}).")
    if "outer" not in live:
        print(
            "Outer display 1398x2034 was not live. simctl cannot fold the device. "
            "In Device Hub, press Closed, then capture again."
        )
    if "inner" not in live:
        print(
            "Inner display 2007x2853 was not live. simctl cannot open the device. "
            "In Device Hub, press Open, rotate to portrait if the shot is landscape, then capture again."
        )
    return chosen


def measure(udid: str, probe: Path, slot: dict) -> str:
    boot(udid)
    if slot["folder"] == "iphone-duo":
        return measure_duo(udid, probe, set(slot["sizes"]))
    return screenshot_size(udid, probe)


def shutdown(udid: str) -> None:
    subprocess.run(["xcrun", "simctl", "shutdown", udid], check=False)


def choose(devices: list[dict], slot: dict, probe: Path) -> tuple[dict, str] | None:
    pool = candidates(devices, slot)
    if slot["folder"] == "iphone-duo":
        modern = [device for device in pool if runtime_has_duo(device["runtime"])]
        if modern:
            pool = modern
        else:
            print("No iOS 27.1 or later iPhone Duo runtime. Probing every Duo name match.")
    if not pool:
        names = sorted({device["name"] for device in devices})
        print(f"No simulator name matched {slot['label']}. Installed: {', '.join(names)}")
        return None
    accepted = set(slot["sizes"])
    for device in pool:
        print(f"Probing {device['name']} ({device['udid']}) for {slot['label']}")
        try:
            size = measure(device["udid"], probe, slot)
        except subprocess.CalledProcessError as error:
            print(f"{device['name']} could not take a screenshot: {error}")
            shutdown(device["udid"])
            continue
        print(f"{device['name']} screenshot is {size}")
        if size in accepted:
            print(f"Using {device['name']} for {slot['label']}")
            return device, size
        shutdown(device["udid"])
    return None


def capture(device: dict, slot: dict, size: str) -> bool:
    folder = OUTPUT / slot["folder"]
    folder.mkdir(parents=True, exist_ok=True)
    raw = Path("/tmp/ptm-screenshots")
    if raw.exists():
        for child in raw.iterdir():
            child.unlink()
    config = {
        "directory": "/tmp/ptm-screenshots",
        "sizes": [size],
    }
    Path("/tmp/ptm-shot-config.json").write_text(json.dumps(config))
    udid = device["udid"]
    status = subprocess.run(
        [
            "xcrun", "simctl", "status_bar", udid, "override",
            "--time", "9:41",
            "--batteryState", "charged",
            "--batteryLevel", "100",
            "--wifiBars", "3",
            "--cellularMode", "active",
            "--cellularBars", "4",
        ],
        check=False,
    )
    if status.returncode != 0:
        subprocess.run(
            [
                "xcrun", "simctl", "status_bar", udid, "override",
                "--time", "9:41",
                "--batteryState", "charged",
                "--batteryLevel", "100",
            ],
            check=False,
        )
    result = subprocess.run(
        [
            "xcodebuild", "test",
            "-project", "PlaylistTimeMachine.xcodeproj",
            "-scheme", "PlaylistTimeMachine",
            "-destination", f"platform=iOS Simulator,id={udid}",
            "-only-testing:PlaylistTimeMachineUITests/ScreenshotTests/testStoreScreenshots",
            "CODE_SIGNING_ALLOWED=NO",
        ],
        cwd=IOS,
    )
    images = sorted(raw.glob("*.png")) if raw.is_dir() else []
    if result.returncode != 0 or len(images) < 3:
        print(f"{slot['label']} capture failed ({len(images)} files, exit {result.returncode})")
        shutdown(udid)
        return False
    for image in images:
        target = folder / image.name
        target.write_bytes(image.read_bytes())
        width, height = png_size(target)
        print(f"Saved {slot['folder']}/{image.name} {width}x{height}")
    shutdown(udid)
    return True


def maybe_select_newer_xcode(devices: list[dict]) -> list[dict]:
    names = " ".join(device["name"] for device in devices)
    if "Duo" in names:
        return devices
    current = subprocess.check_output(["xcode-select", "-p"], text=True).strip()
    apps = [
        app
        for app in Path("/Applications").glob("Xcode_*.app")
        if xcode_supports_duo(app) and str(app) not in current
    ]
    apps.sort(key=lambda app: version_tuple(app.name))
    if not apps:
        return devices
    chosen = apps[-1]
    print(f"Current Xcode has no iPhone Duo simulator. Trying {chosen}")
    switched = subprocess.run(["sudo", "xcode-select", "-s", str(chosen)], check=False)
    if switched.returncode != 0:
        return devices
    subprocess.run(["xcodebuild", "-version"], check=False)
    return simulators()


def main() -> None:
    OUTPUT.mkdir(parents=True, exist_ok=True)
    devices = maybe_select_newer_xcode(simulators())
    probe = Path(os.environ.get("RUNNER_TEMP") or "/tmp") / "ptm-probe.png"
    failed = []
    for slot in SLOTS:
        chosen = choose(devices, slot, probe)
        if chosen is None or not capture(chosen[0], slot, chosen[1]):
            failed.append(slot["label"])
    if failed:
        print("SCREENSHOT GAPS: " + ", ".join(failed))
        raise SystemExit(1)
    print("Captured every screenshot class.")


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""専用シミュレータで実画面を撮影し、使用後に不要になった端末を削除する。"""

import argparse
import atexit
import datetime
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import struct
import tempfile
import time
import zipfile
import zlib

# 添付ファイルのロケール、ストアのフォルダ名、撮影テスト名の末尾を対応付ける。
STORE_LOCALES = {
    "en_US": ("en-US", "English"),
    "ja_JP": ("ja", "Japanese"),
    "zh_Hans": ("zh-Hans", "SimplifiedChinese"),
    "zh_Hant": ("zh-Hant", "TraditionalChinese"),
    "ko_KR": ("ko", "Korean"),
    "es_MX": ("es-MX", "Spanish"),
    "fr_FR": ("fr-FR", "French"),
    "de_DE": ("de-DE", "German"),
    "pt_BR": ("pt-BR", "PortugueseBrazil"),
    "vi_VN": ("vi", "Vietnamese"),
    "th_TH": ("th", "Thai"),
    "tr_TR": ("tr", "Turkish"),
}
store_languages = [folder for folder, _ in STORE_LOCALES.values()]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--locales", nargs="+", choices=store_languages, default=store_languages)
parser.add_argument(
    "--devices",
    nargs="+",
    choices=["iphone", "ipad", "duo", "watch"],
    default=["iphone", "ipad", "duo", "watch"],
)
parser.add_argument(
    "--duo-screen",
    choices=["inner", "outer", "both"],
    default="outer",
    help="Automatically capture the inner, outer (default), or both iPhone Duo screens.",
)
parser.add_argument(
    "--keep-simulators",
    action="store_true",
    help="Retain dedicated capture devices for a follow-up capture. Default: remove them after use.",
)
args = parser.parse_args()
selected = set(args.devices)
selected_locales = {
    locale: values for locale, values in STORE_LOCALES.items() if values[0] in args.locales
}
ROOT = Path(__file__).resolve().parents[1]
os.chdir(ROOT)
OUTPUT = ROOT / "build" / "store-screenshots" / datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
DERIVED = ROOT / "build" / "store-derived"
if shutil.disk_usage(ROOT).free < 24 * 1024**3:
    raise RuntimeError(
        "Store capture needs at least 24 GiB free; remove old owned build outputs first."
    )
OUTPUT.mkdir(parents=True)
owned_boots = set()
owned_simulators = set()


def release_simulator(device):
    if device in owned_boots:
        subprocess.run(
            ["xcrun", "simctl", "shutdown", device],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        owned_boots.discard(device)
    if device in owned_simulators and not args.keep_simulators:
        result = subprocess.run(["xcrun", "simctl", "delete", device], stdout=subprocess.DEVNULL)
        if result.returncode == 0:
            owned_simulators.discard(device)


def cleanup_simulators():
    for device in owned_boots | owned_simulators:
        release_simulator(device)


atexit.register(cleanup_simulators)


def run(*args, **kwargs):
    return subprocess.run(args, check=True, text=True, **kwargs)


def json_command(*args):
    return json.loads(subprocess.check_output(args, text=True))


def simulator(name, device_type, runtime):
    if not name.startswith("MochiLog Store "):
        raise ValueError("Capture devices must use the dedicated MochiLog Store prefix.")
    devices = json_command("xcrun", "simctl", "list", "devices", "-j")["devices"].get(runtime, [])
    matches = [d for d in devices if d["name"] == name and d.get("isAvailable")]
    if len(matches) > 1:
        raise RuntimeError(f"Duplicate screenshot simulators: {name}")
    if matches:
        device = matches[0]
        # 撮影前から起動していた端末は削除しない。
        if device.get("state") == "Shutdown":
            owned_simulators.add(device["udid"])
        return device["udid"]
    device = subprocess.check_output(
        [
            "xcrun",
            "simctl",
            "create",
            name,
            "com.apple.CoreSimulator.SimDeviceType." + device_type,
            runtime,
        ],
        text=True,
    ).strip()
    owned_simulators.add(device)
    return device


def boot(device, watch=False):
    state = [
        d
        for ds in json_command("xcrun", "simctl", "list", "devices", "-j")["devices"].values()
        for d in ds
        if d["udid"] == device
    ][0]["state"]
    if state == "Shutdown":
        owned_boots.add(device)
        run("xcrun", "simctl", "boot", device)
    elif state != "Booted":
        raise RuntimeError(f"Capture device is not ready: {device} ({state})")
    run("xcrun", "simctl", "bootstatus", device, "-b")
    if not watch:
        apply_capture_ui(device)


def apply_capture_ui(device):
    run("xcrun", "simctl", "ui", device, "appearance", "dark")
    run(
        "xcrun",
        "simctl",
        "status_bar",
        device,
        "override",
        "--time",
        "9:41",
        "--dataNetwork",
        "wifi",
        "--wifiMode",
        "active",
        "--wifiBars",
        "3",
        "--cellularMode",
        "active",
        "--cellularBars",
        "4",
        "--batteryState",
        "discharging",
        "--batteryLevel",
        "100",
    )


def duo_hinge_binary():
    source = ROOT / "scripts" / "duo-hinge.m"
    binary = DERIVED / "bin" / "duo-hinge"
    if binary.is_file() and binary.stat().st_mtime_ns > source.stat().st_mtime_ns:
        return binary

    binary.parent.mkdir(parents=True, exist_ok=True)
    # 並列実行でもコンパイル途中のバイナリを使わないよう、完成後に置き換える。
    with tempfile.TemporaryDirectory(dir=binary.parent) as directory:
        output = Path(directory) / binary.name
        run(
            "clang", "-fobjc-arc", "-framework", "Foundation", "-framework", "IOKit",
            str(source), "-o", str(output),
        )
        output.replace(binary)
    return binary


def png_has_color(path):
    # simctl が出力する非インターレースの 8 ビット RGB / RGBA を対象とする。
    png = path.read_bytes()
    if png[:8] != b"\x89PNG\r\n\x1a\n" or png[12:16] != b"IHDR":
        raise ValueError("Invalid screenshot PNG")
    width, height, depth, color, compression, filtering, interlace = struct.unpack_from(
        ">IIBBBBB", png, 16
    )
    if depth != 8 or color not in (2, 6) or compression or filtering or interlace:
        raise ValueError(f"Unsupported screenshot PNG: {depth=}, {color=}, {interlace=}")

    compressed = bytearray()
    offset = 8
    while offset < len(png):
        size, kind = struct.unpack_from(">I4s", png, offset)
        if kind == b"IDAT":
            compressed.extend(png[offset + 8:offset + 8 + size])
        offset += size + 12
    pixels = zlib.decompress(compressed)
    channels = 4 if color == 6 else 3
    stride = 1 + width * channels
    if len(pixels) != height * stride:
        raise ValueError("Unexpected screenshot PNG length")

    # PNG の全フィルタは同じチャンネルの近傍値だけを使う。全画素が黒なら
    # フィルタ後の RGB もすべて 0 になり、逆も成立する。行頭とアルファは除外する。
    black = bytes(width)
    for start in range(0, len(pixels), stride):
        if pixels[start] > 4:
            raise ValueError("Unexpected PNG filter")
        for channel in (1, 2, 3):
            if pixels[start + channel:start + stride:channels] != black:
                return True
    return False


def set_duo_hinge(device, screen):
    action, display = {"inner": ("open", 3), "outer": ("close", 1)}[screen]
    label = f"Duo {screen} display {display}"
    with tempfile.TemporaryDirectory() as directory:
        image = Path(directory) / "display.png"

        def display_has_color(timeout):
            try:
                run(
                    "xcrun", "simctl", "io", device, "screenshot", f"--display={display}",
                    str(image), capture_output=True, timeout=timeout,
                )
                return png_has_color(image)
            finally:
                image.unlink(missing_ok=True)

        try:
            active = display_has_color(45)
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
            active = False
        if active:
            print(f"{label}: already active", flush=True)
            apply_capture_ui(device)
            return

        print(f"{label}: {action}", flush=True)
        hinge = (str(duo_hinge_binary()), device, action)
        run(*hinge)
        started = time.monotonic()
        deadline = started + 90
        retried = False
        reason = "black screenshot"
        while (remaining := deadline - time.monotonic()) > 0:
            try:
                if display_has_color(remaining):
                    break
                reason = "black screenshot"
            except subprocess.CalledProcessError as error:
                reason = error.stderr.strip() or str(error)
            except subprocess.TimeoutExpired:
                raise RuntimeError(f"{label}: screenshot timed out") from None
            if not retried and started + 20 <= time.monotonic() < deadline:
                print(f"{label}: retrying hinge", flush=True)
                run(*hinge)
                retried = True
            time.sleep(max(0, min(0.25, deadline - time.monotonic())))
        else:
            raise RuntimeError(f"{label} not ready after 90s: {reason}")

    print(f"{label}: ready", flush=True)
    # 画面切替で外観やステータスバーがリセットされる場合に備える。
    apply_capture_ui(device)


def xcode(scheme, device, platform, action, label, tests=()):
    command = [
        "xcodebuild",
        action,
        "-project",
        "MochiLog.xcodeproj",
        "-scheme",
        scheme,
        "-destination",
        f"platform={platform} Simulator,id={device}",
        "-derivedDataPath",
        str(DERIVED),
        "-parallel-testing-enabled",
        "NO",
        "-collect-test-diagnostics",
        "never",
        "-jobs",
        "1",
    ]
    if tests:
        command += ["-resultBundlePath", str(OUTPUT / (label + ".xcresult"))]
        command += ["-only-testing:" + t for t in tests]
    print(f"\n{label} — {action} (log: {OUTPUT / (label + '.log')})", flush=True)
    with (OUTPUT / (label + ".log")).open("w") as log:
        run(*command, stdout=log, stderr=subprocess.STDOUT)


def capture_tests(suite):
    return [f"{suite}/testStoreScreenshots{suffix}" for _, suffix in selected_locales.values()]


def export(label):
    attachments = OUTPUT / (label + "-attachments")
    run(
        "xcrun",
        "xcresulttool",
        "export",
        "attachments",
        "--path",
        str(OUTPUT / (label + ".xcresult")),
        "--output-path",
        str(attachments),
    )
    screens = (
        ("01_devices", "02_logs", "03_health", "04_metrics")
        if label == "watch"
        else ("01_home", "02_details", "03_analytics", "04_settings")
    )
    expected_images = {(locale, screen) for locale in selected_locales for screen in screens}
    exported = set()
    for test in json.loads((attachments / "manifest.json").read_text()):
        for attachment in test["attachments"]:
            match = re.search(
                r"store_(" + "|".join(map(re.escape, STORE_LOCALES)) + r")_(\d{2}_[a-z]+)",
                attachment["suggestedHumanReadableName"],
            )
            if not match:
                continue
            locale, screen = match.groups()
            if (locale, screen) not in expected_images or (locale, screen) in exported:
                raise RuntimeError(f"{label}: unexpected or duplicate screenshot {locale}/{screen}")
            destination = OUTPUT / "screenshots" / selected_locales[locale][0]
            destination.mkdir(parents=True, exist_ok=True)
            source = attachments / attachment["exportedFileName"]
            with source.open("rb") as image:
                image.seek(16)
                dimensions = struct.unpack(">II", image.read(8))
            expected = {
                "iphone": (1320, 2868),
                "ipad": (2064, 2752),
                "watch": (416, 496),
                "duo_outer": (1398, 2034),
                "duo_inner": (2007, 2853),
            }[label]
            valid_sizes = [expected]
            if label == "duo_inner":
                # XCTest の内側画像は回転や端の 1 ピクセル欠けがあり得る。
                # 掲載用画像の作成時に向きを補正し、縦横比を維持する。
                valid_sizes.extend([(2853, 2007), (2006, 2852), (2852, 2006)])
            if dimensions not in valid_sizes:
                raise RuntimeError(
                    f"{label}: unexpected screenshot dimensions {dimensions}, expected {expected}"
                )
            shutil.copy2(source, destination / f"{label}_{screen}.png")
            exported.add((locale, screen))
    if exported != expected_images:
        raise RuntimeError(
            f"{label}: expected {len(expected_images)} screenshots, got {len(exported)}; "
            f"missing {sorted(expected_images - exported)}"
        )


version = subprocess.check_output(["xcodebuild", "-version"], text=True)
if not re.match(r"Xcode 27\.(?:[1-9]|[1-9][0-9])(?:\n|\.)", version):
    raise RuntimeError(
        "Select Xcode 27.1 or newer (or set DEVELOPER_DIR) before store capture.\n" + version
    )
runtimes = json_command("xcrun", "simctl", "list", "runtimes", "-j")["runtimes"]


def compatible_runtime(device_type, platform="iOS"):
    identifier = "com.apple.CoreSimulator.SimDeviceType." + device_type
    compatible = [
        runtime for runtime in runtimes
        if runtime["isAvailable"]
        and runtime["identifier"].startswith("com.apple.CoreSimulator.SimRuntime." + platform + "-27-")
        and any(device.get("identifier") == identifier for device in runtime.get("supportedDeviceTypes", []))
    ]
    if not compatible:
        raise RuntimeError(f"No installed {platform} 27 runtime supports {device_type}; Duo-only runtimes cannot run other devices.")
    selected_runtime = max(compatible, key=lambda runtime: tuple(int(part) for part in runtime["version"].split(".")))
    print(f"{device_type}: {selected_runtime['identifier']}", flush=True)
    return selected_runtime["identifier"]


phone = (
    simulator(
        "MochiLog Store iPhone 17 Pro Max",
        "iPhone-17-Pro-Max",
        compatible_runtime("iPhone-17-Pro-Max"),
    )
    if {"iphone", "watch"} & selected
    else None
)
pad = (
    simulator(
        "MochiLog Store iPad Pro 13",
        "iPad-Pro-13-inch-M5-12GB",
        compatible_runtime("iPad-Pro-13-inch-M5-12GB"),
    )
    if "ipad" in selected
    else None
)
watch = (
    simulator(
        "MochiLog Store Watch 46mm",
        "Apple-Watch-Series-11-46mm",
        compatible_runtime("Apple-Watch-Series-11-46mm", "watchOS"),
    )
    if "watch" in selected
    else None
)
duo = (
    simulator(
        "MochiLog Store iPhone Duo", "iPhone-Duo", compatible_runtime("iPhone-Duo")
    )
    if "duo" in selected
    else None
)
if "watch" in selected:
    pairs = json_command("xcrun", "simctl", "list", "pairs", "-j")["pairs"]
    if not any(
        p.get("watch", {}).get("udid") == watch and p.get("phone", {}).get("udid") == phone
        for p in pairs.values()
    ):
        run("xcrun", "simctl", "pair", watch, phone)
for label, device in [("iphone", phone), ("ipad", pad)]:
    if label not in selected and not (label == "iphone" and "watch" in selected):
        continue
    boot(device)
    xcode(
        "MochiLogUITests",
        device,
        "iOS",
        "test",
        label,
        capture_tests("MochiLogUITests/LanguageAndLayoutTests"),
    )
    export(label)
    # Watch の撮影に必要な iPhone のデータだけを残し、他の端末は順次削除する。
    if label == "iphone" and "watch" in selected:
        if device in owned_boots:
            run("xcrun", "simctl", "shutdown", device)
            owned_boots.discard(device)
    else:
        release_simulator(device)
if duo:
    boot(duo)
    screens_to_capture = ["outer", "inner"] if args.duo_screen == "both" else [args.duo_screen]
    action = "test"
    if args.duo_screen == "both":
        xcode("MochiLogUITests", duo, "iOS", "build-for-testing", "duo-build")
        action = "test-without-building"
    for screen in screens_to_capture:
        set_duo_hinge(duo, screen)
        label = f"duo_{screen}"
        xcode(
            "MochiLogUITests",
            duo,
            "iOS",
            action,
            label,
            capture_tests("MochiLogUITests/LanguageAndLayoutTests"),
        )
        export(label)
    release_simulator(duo)
if "watch" in selected:
    # watchOS のテストにはペアの iPhone が必要なので、最後の段階だけ同時起動する。
    boot(phone)
    boot(watch, watch=True)
    xcode("MochiLogWatchUITests", watch, "watchOS", "build-for-testing", "watch-build")
    watch_app = DERIVED / "Build/Products/Debug-watchsimulator/MochiLog Watch App.app"
    run("xcrun", "simctl", "install", watch, str(watch_app))

    def data_container(device, bundle):
        return Path(
            subprocess.check_output(
                ["xcrun", "simctl", "get_app_container", device, bundle, "data"], text=True
            ).strip()
        )

    fixture_name = "store-screenshot-records.json"
    source = data_container(phone, "net.ryuya-dev.MochiLog") / "Documents" / fixture_name
    destination = (
        data_container(watch, "net.ryuya-dev.MochiLog.watchkitapp") / "Documents" / fixture_name
    )
    destination.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(source, destination)
    xcode(
        "MochiLogWatchUITests",
        watch,
        "watchOS",
        "test-without-building",
        "watch",
        capture_tests("MochiLogWatchUITests/WatchLayoutTests"),
    )
    export("watch")
    release_simulator(watch)
    release_simulator(phone)
(OUTPUT / "capture.json").write_text(
    json.dumps(
        {
            "gitCommit": subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip(),
            "xcode": version.strip(),
            "devices": {"iphone": phone, "ipad": pad, "watch": watch, "duo": duo},
            "appearance": "dark",
            "locales": args.locales,
        },
        indent=2,
    )
)
print(
    f"\n{len(list((OUTPUT / 'screenshots').rglob('*.png')))} screenshots saved: {OUTPUT / 'screenshots'}",
    flush=True,
)
with zipfile.ZipFile(OUTPUT / "MochiLog-screenshots.zip", "w", zipfile.ZIP_DEFLATED) as archive:
    for screenshot in sorted((OUTPUT / "screenshots").rglob("*.png")):
        archive.write(screenshot, screenshot.relative_to(OUTPUT / "screenshots"))
if not duo and not os.environ.get("CI"):
    run("open", str(OUTPUT / "screenshots"))

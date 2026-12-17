"""Exercise the debug APK on a dedicated Android target (English or French)."""

import argparse
import os
from pathlib import Path
import re
import subprocess
import sys
import time
import xml.etree.ElementTree as ET

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "android"))
import apk_evidence as evidence

PACKAGE = "org.vehicoule.flutter"
OPEN = ("Open player", "Ouvrir le lecteur")
CLOSE = ("Collapse", "Réduire")
PLAY = ("Play", "Lire")
ADD = ("Add to favorites", "Ajouter aux favoris")
REMOVE = ("Remove from favorites", "Retirer des favoris")


def shell(*args):
    return subprocess.check_output(
        ["adb", "shell", *args], text=True, timeout=15
    ).strip()


def launch():
    shell("am", "start", "-W", "-n", PACKAGE + "/.MainActivity")
    wait_for(in_foreground)


def wait_for(read):
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline:
        result = read()
        if result is not None:
            return result
        time.sleep(0.2)
    raise TimeoutError(read.__doc__)


def bounds_of(node):
    return tuple(map(int, re.findall(r"-?\d+", node.get("bounds"))))


def center_y(node):
    _, top, _, bottom = bounds_of(node)
    return (top + bottom) // 2


def nodes():
    try:
        data = subprocess.check_output(
            ["adb", "exec-out", "uiautomator", "dump", "/dev/tty"], text=True, timeout=15
        )
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
        return []
    if "</hierarchy>" not in data:
        return []
    root = ET.fromstring(data[:data.index("</hierarchy>") + len("</hierarchy>")])
    return [n for n in root.iter("node") if n.get("package") == PACKAGE]


def timeline():
    """Expected an enabled player slider and its elapsed and duration labels."""
    controls = nodes()
    slider = next((n for n in controls if n.get("class") == "android.widget.SeekBar"
                   and n.get("enabled") == "true"), None)
    if slider is None:
        return None
    stamps = []
    for node in controls:
        label = node.get("content-desc") or node.get("text", "")
        match = re.fullmatch(r"(\d+):(\d{2})", label)
        if match and center_y(node) > center_y(slider):
            stamps.append((bounds_of(node), 60 * int(match[1]) + int(match[2])))
    if len(stamps) == 2:
        (start, elapsed), (end, duration) = sorted(stamps)
        # Android exposes only the moving thumb as SeekBar. The two time
        # labels align with the fixed ends of the padded slider track.
        if duration > 0 and end[2] > start[0]:
            return (start[0], end[2], center_y(slider)), elapsed, duration
    return None


def button(*labels, liked=None):
    def find():
        controls = nodes()
        if labels == ADD + REMOVE:
            play = next((n for n in controls if n.get("content-desc") in PLAY), None)
            if play is None:
                return None
            _, top, _, bottom = bounds_of(play)
            controls = [n for n in controls if top <= center_y(n) <= bottom]
        for node in reversed(controls):
            if node.get("enabled") != "true":
                continue
            label = node.get("content-desc", "")
            if label in labels:
                if labels == ADD + REMOVE:
                    if liked is not None and liked != (label in REMOVE):
                        continue
                    return node.get("bounds"), label in REMOVE
                return node.get("bounds")
        return None

    find.__doc__ = f"Missing control: {labels}"
    return wait_for(find)


def tap(bounds):
    x, y, right, bottom = map(int, re.findall(r"\d+", bounds))
    send_input("tap", str((x + right) // 2), str((y + bottom) // 2))


def fixture_catalog():
    # Media3's mediaId is a transient loadId, not Rust's stable track ID.
    # Limit this probe to the bundled one-to-one (title, artist) catalog.
    source = evidence.ASSETS.parent / "kotlin/org/vehicoule/flutter/Sample.kt"
    text = source.read_text()
    rows = re.findall(r'^\s*Triple\("([\w-]+)", "([^",]+)", "([^",]+)"\),', text, re.M)
    catalog = {(title, artist): f"vehicoule-{key}" for key, title, artist in rows}
    keys = {asset.stem for asset in evidence.ASSETS.glob("*.mp3")}
    if ('val id = "vehicoule-$key"' not in text or not rows
            or {key for key, _, _ in rows} != keys
            or len(keys) != len(rows) or len(catalog) != len(rows)):
        raise ValueError("Expected unique IDs and title/artist pairs in the debug fixture catalog")
    return catalog


FIXTURES = fixture_catalog()


def mini_fixture():
    """Expected one known title and artist inside the collapsed player's Open target."""
    controls = nodes()
    targets = [n for n in controls if n.get("content-desc") in OPEN and n.get("enabled") == "true"]
    if len(targets) != 1:
        return None
    left, top, right, bottom = bounds_of(targets[0])
    labels = set()
    for control in controls:
        x1, _, x2, _ = bounds_of(control)
        if left <= (x1 + x2) // 2 <= right and top <= center_y(control) <= bottom:
            label = control.get("content-desc") or control.get("text", "")
            labels.update(line.strip() for line in label.splitlines())
    matches = [key for (title, artist), key in FIXTURES.items() if {title, artist} <= labels]
    return matches[0] if len(matches) == 1 else None


def require_selection(track_id):
    restored = wait_for(mini_fixture)
    if restored != track_id:
        raise AssertionError(f"Expected mini-player {track_id}, got {restored}")


def media_sample(dump, state, *, need_button=False):
    if need_button:
        routed = re.findall(r"^\s*Media button session is ([\w.]+)/", dump, re.M)
        if routed != [PACKAGE]:
            return None
    active = []
    for block in re.split(r"^\s*package=", dump, flags=re.M)[1:]:
        if not re.match(re.escape(PACKAGE) + r"(?:[\s,)]|$)", block):
            continue
        flags = re.findall(r"(?<!\S)active=(\w+)(?=[\s,)]|$)", block)
        if flags == ["true"]:
            active.append(block)
        elif flags != ["false"]:
            return None
    if len(active) != 1:
        return None
    block = active[0]
    samples = re.findall(r"\bstate=([A-Z_]+)\(\d+\),\s*position=(\d+)\b", block)
    metadata = re.findall(r"^\s*metadata:.*?\bdescription=([^,\n]+), ([^,\n]+),", block, re.M)
    if len(samples) != 1 or samples[0][0] != state or len(metadata) != 1:
        return None
    track_id = FIXTURES.get(metadata[0])
    return (track_id, int(samples[0][1])) if track_id else None


def position(state, after=-1, upper=None, *, track_id=None, need_button=False):
    def read():
        sample = media_sample(shell("dumpsys", "media_session"), state, need_button=need_button)
        if sample is None:
            return None
        observed, value = sample
        if track_id is not None and observed != track_id:
            raise AssertionError(f"Expected Media3 {track_id}, got {observed}")
        if value > after and (upper is None or value <= upper):
            print(f"Media3 {state}: {observed} at {value} ms", flush=True)
            return sample
        return None

    read.__doc__ = f"Expected one active Media3 {state} ({track_id or 'fixture'}) after {after} ms"
    return wait_for(read)


def resumed_activity():
    dump = shell("dumpsys", "activity", "activities")
    resumed = re.findall(
        r"\btopResumedActivity=ActivityRecord\{[^}\n]*?\b([\w.]+)/([\w.$]+)(?=\s|})", dump
    )
    return resumed[0] if len(resumed) == 1 else None


def in_foreground():
    """Expected the Flutter MainActivity to be the only top-resumed activity."""
    if resumed_activity() in ((PACKAGE, ".MainActivity"), (PACKAGE, PACKAGE + ".MainActivity")):
        return True
    return None


def in_background():
    """Expected another activity to be resumed after Back."""
    current = resumed_activity()
    return True if current and current[0] != PACKAGE else None


def send_input(*args):
    if not in_foreground():
        raise RuntimeError("Probe lost foreground; refusing to send input")
    shell("input", *args)


def installed_debug():
    apk = evidence.FLUTTER / "build/app/outputs/flutter-apk/app-debug.apk"
    verified = evidence.read_apk(apk, "flutter-debug", evidence.source_info())
    match = re.fullmatch(r"package:(/[\w./~=+-]+/base\.apk)", shell("pm", "path", PACKAGE))
    if not match:
        raise RuntimeError("Expected one installed base APK on the dedicated test device")
    digest = shell("sha256sum", match[1]).split()
    if not digest or digest[0] != verified["apk_sha256"]:
        raise RuntimeError("Installed APK does not match the verified debug build")
    return digest[0]


def suspend():
    # A paused notification can precede the SQLite commit. Release the controller
    # and wait for the service executor to finish the Rust suspension fence.
    pid = shell("pidof", PACKAGE)
    if not pid.isdigit():
        raise RuntimeError("Expected one app PID for the checkpoint fence")
    start = shell("date", "+%s.%N")
    send_input("keyevent", "KEYCODE_BACK")
    wait_for(in_background)
    service = PACKAGE + "/org.vehicoule.playback.VehicoulePlaybackService"
    # Android 14 also returns 255 after a successful stop.
    subprocess.run(["adb", "shell", "am", "stopservice", "-n", service], timeout=10)
    lines = subprocess.check_output(
        ["adb", "logcat", "--pid", pid, "-T", start, "-s", "VehicoulePlayback",
         "-m", "1", "-e", "Playback checkpoint committed"],
        timeout=30, text=True,
    )
    if "Playback checkpoint committed" not in lines:
        raise RuntimeError("No matching Rust checkpoint confirmation")


def stop_for_restore(*, abrupt):
    if not abrupt:
        suspend()
    shell("am", "force-stop", PACKAGE)


def check_stamp(position_ms):
    _, elapsed, _ = wait_for(timeline)
    if abs(elapsed - position_ms // 1000) > 1:
        raise AssertionError((elapsed, position_ms))


def main(*, abrupt=False):
    if not os.getenv("ANDROID_SERIAL"):
        raise RuntimeError("Set ANDROID_SERIAL to an isolated Android test device")
    if not re.search(r"\b(?:pkgFlags|flags)=\[[^]]*\bDEBUGGABLE\b", shell("dumpsys", "package", PACKAGE)):
        raise RuntimeError("Install the debug APK first")
    digest = installed_debug()
    trial = "force-stop without waiting for checkpoint" if abrupt else "after committed checkpoint"
    print(f"Flutter debug APK {digest}; restore {trial}", flush=True)
    try:
        launch()
        # Either start the bundled track or resume an existing paused checkpoint.
        tap(button(*PLAY, "Listen", "Écouter"))
        track_id, started = position("PLAYING")
        send_input("keyevent", "KEYCODE_BACK")
        wait_for(in_background)
        position("PLAYING", started, track_id=track_id, need_button=True)
        # Short tracks update progress too often for UIAutomator's idle wait.
        # Pause through the background session, then check the reattached UI.
        shell("cmd", "media_session", "dispatch", "pause")
        _, paused = position("PAUSED", started, track_id=track_id)
        launch()
        button(*PLAY)
        require_selection(track_id)
        heart, liked = button(*ADD, *REMOVE)
        tap(heart)
        button(*ADD, *REMOVE, liked=not liked)

        # Seek away from the paused position, even on a repeated run.
        tap(button(*OPEN))
        slider, _, duration = wait_for(timeline)
        fraction = 0.25 if paused >= duration * 500 else 0.75
        target = round(duration * 1000 * fraction)
        left, right, y = slider
        x = round(left + fraction * (right - left))
        send_input("tap", str(x), str(y))
        # Slider padding and whole-second labels affect the tap estimate only.
        tolerance = max(1500, duration * 40)
        print(f"Seek from {paused} to {target} ms via {slider}", flush=True)
        _, seeked = position("PAUSED", target - tolerance, target + tolerance, track_id=track_id)
        if not abrupt:
            check_stamp(seeked)
            tap(button(*CLOSE))
            button(*OPEN)
        stop_for_restore(abrupt=abrupt)
        launch()
        # The restored queue is paused before Media3 loads a source. Verify the
        # mini-player pair first; confirm live session metadata once playing.
        require_selection(track_id)
        heart, _ = button(*ADD, *REMOVE, liked=not liked)
        tap(heart)
        button(*ADD, *REMOVE, liked=liked)
        tap(button(*OPEN))
        check_stamp(seeked)
        tap(button(*CLOSE))
        button(*OPEN)
        transport = button(*PLAY)
        tap(transport)
        _, resumed = position("PLAYING", track_id=track_id)
        if not seeked - 250 <= resumed < seeked + 1500:
            raise AssertionError((seeked, resumed))
        position("PLAYING", resumed, track_id=track_id)
        tap(transport)
        position("PAUSED", resumed, track_id=track_id)
        suspend()
        print(f"{track_id}: seek {paused} to {seeked} ms, resumed {trial} at {resumed} ms")
    finally:
        shell("am", "force-stop", PACKAGE)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--abrupt", action="store_true",
                        help="force-stop after seek confirmation without waiting for a checkpoint")
    main(abrupt=parser.parse_args().abrupt)

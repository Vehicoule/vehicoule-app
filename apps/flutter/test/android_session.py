"""Exercise the debug APK on a dedicated Android target (English or French)."""

import os
import re
import subprocess
import time
import xml.etree.ElementTree as ET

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
    shell("input", "tap", str((x + right) // 2), str((y + bottom) // 2))


def media_position(dump, state):
    # The benchmark may have a second session with the same package prefix.
    for block in re.split(r"\bpackage=", dump)[1:]:
        if not re.match(re.escape(PACKAGE) + r"(?:[\s,)]|$)", block) or "active=false" in block:
            continue
        match = re.search(r"state=" + state + r"\(\d+\),\s*position=(\d+)", block)
        if match:
            return int(match[1])
    return None


def position(state, after=-1, upper=None):
    last = None

    def read():
        nonlocal last
        value = media_position(shell("dumpsys", "media_session"), state)
        if value != last:
            print(f"Media3 {state}: {value} ms", flush=True)
            last = value
        if value is not None and value > after and (upper is None or value <= upper):
            return value
        return None

    read.__doc__ = f"Expected Media3 {state} after {after} ms"
    return wait_for(read)


def in_background():
    """Expected another activity to be resumed after Back."""
    for line in shell("dumpsys", "activity", "activities").splitlines():
        if "topResumedActivity=ActivityRecord" in line and PACKAGE + "/" not in line:
            return True
    return None


def suspend():
    # A paused notification can precede the SQLite commit. Release the controller
    # and wait for the service executor to finish the Rust suspension fence.
    pid = shell("pidof", PACKAGE)
    start = shell("date", "+%s.%N")
    shell("input", "keyevent", "KEYCODE_BACK")
    wait_for(in_background)
    service = PACKAGE + "/org.vehicoule.playback.VehicoulePlaybackService"
    # Android 14 also returns 255 after a successful stop.
    subprocess.run(["adb", "shell", "am", "stopservice", "-n", service], timeout=10)
    subprocess.run(
        ["adb", "logcat", "--pid", pid, "-T", start, "-s", "VehicoulePlayback",
         "-m", "1", "-e", "Playback checkpoint committed"],
        timeout=30, check=True,
    )


def check_stamp(position_ms):
    _, elapsed, _ = wait_for(timeline)
    if abs(elapsed - position_ms // 1000) > 1:
        raise AssertionError((elapsed, position_ms))


def main():
    if not os.getenv("ANDROID_SERIAL"):
        raise RuntimeError("Set ANDROID_SERIAL to an isolated Android test device")
    if not re.search(r"\b(?:pkgFlags|flags)=\[[^]]*\bDEBUGGABLE\b", shell("dumpsys", "package", PACKAGE)):
        raise RuntimeError("Install the debug APK first")
    launch()
    try:
        # Either start the bundled track or resume an existing paused checkpoint.
        tap(button(*PLAY, "Listen", "Écouter"))
        started = position("PLAYING")
        shell("input", "keyevent", "KEYCODE_BACK")
        wait_for(in_background)
        position("PLAYING", started)
        # Short tracks update progress too often for UIAutomator's idle wait.
        # Pause through the background session, then check the reattached UI.
        shell("cmd", "media_session", "dispatch", "pause")
        paused = position("PAUSED", started)
        launch()
        button(*PLAY)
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
        shell("input", "tap", str(x), str(y))
        # Slider padding and whole-second labels affect the tap estimate only.
        tolerance = max(1500, duration * 40)
        print(f"Seek from {paused} to {target} ms via {slider}", flush=True)
        seeked = position("PAUSED", target - tolerance, target + tolerance)
        check_stamp(seeked)
        tap(button(*CLOSE))
        button(*OPEN)
        suspend()
        shell("am", "force-stop", PACKAGE)
        launch()
        heart, _ = button(*ADD, *REMOVE, liked=not liked)
        tap(heart)
        button(*ADD, *REMOVE, liked=liked)
        tap(button(*OPEN))
        check_stamp(seeked)
        tap(button(*CLOSE))
        button(*OPEN)
        transport = button(*PLAY)
        tap(transport)
        resumed = position("PLAYING")
        if not seeked - 250 <= resumed < seeked + 1500:
            raise AssertionError((seeked, resumed))
        position("PLAYING", resumed)
        tap(transport)
        position("PAUSED", resumed)
        suspend()
        print(f"Seeked from {paused} to {seeked} ms, resumed at {resumed} ms")
    finally:
        shell("am", "force-stop", PACKAGE)


if __name__ == "__main__":
    main()

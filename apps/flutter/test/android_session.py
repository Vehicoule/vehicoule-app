"""Exercise the debug APK on a disposable Android 14 emulator (English or French)."""

import re
import subprocess
import time
import xml.etree.ElementTree as ET

PACKAGE = "org.vehicoule.flutter"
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


def button(*labels):
    def find():
        data = subprocess.check_output(
            ["adb", "exec-out", "uiautomator", "dump", "/dev/tty"], text=True, timeout=15
        )
        if "</hierarchy>" not in data:
            return None
        root = ET.fromstring(data[:data.index("</hierarchy>") + len("</hierarchy>")])
        # Only the paused mini-player has a Play action beside its heart.
        nodes = list(root.iter("node"))
        if labels in (ADD, REMOVE):
            play = next((n for n in nodes if n.get("content-desc") in PLAY), None)
            if play is None:
                return None
            _, top, _, bottom = bounds_of(play)
            nodes = [n for n in nodes if top <= center_y(n) <= bottom]
        for node in reversed(nodes):
            if node.get("package") != PACKAGE or node.get("enabled") != "true":
                continue
            label = node.get("content-desc", "")
            if label in labels:
                return node.get("bounds")
        return None

    find.__doc__ = f"Missing control: {labels}"
    return wait_for(find)


def tap(bounds):
    x, y, right, bottom = map(int, re.findall(r"\d+", bounds))
    shell("input", "tap", str((x + right) // 2), str((y + bottom) // 2))


def position(state, after=-1):
    def read():
        dump = shell("dumpsys", "media_session")
        session = dump.partition("package=" + PACKAGE)[2].partition("package=")[0]
        match = re.search(r"state=" + state + r"\(\d+\), position=(\d+)", session)
        if match and int(match[1]) > after:
            return int(match[1])
        return None

    read.__doc__ = f"Expected Media3 {state} after {after} ms"
    return wait_for(read)


def in_background():
    """Expected another activity to be resumed after Back."""
    for line in shell("dumpsys", "activity", "activities").splitlines():
        if "topResumedActivity=ActivityRecord" in line and PACKAGE not in line:
            return True
    return None


def suspend():
    # A paused notification can precede the SQLite commit. Release the controller
    # and wait for the service executor to finish the Rust suspension fence.
    pid = shell("pidof", PACKAGE)
    start = shell("date", "+%s.%N")
    shell("input", "keyevent", "KEYCODE_BACK")
    service = PACKAGE + "/org.vehicoule.playback.VehicoulePlaybackService"
    # Android 14 also returns 255 after a successful stop.
    subprocess.run(["adb", "shell", "am", "stopservice", "-n", service], timeout=10)
    subprocess.run(
        ["adb", "logcat", "--pid", pid, "-T", start, "-s", "VehicoulePlayback",
         "-m", "1", "-e", "Playback checkpoint committed"],
        timeout=30, check=True,
    )


def main():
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
        tap(button(*ADD))
        button(*REMOVE)
        suspend()
        shell("am", "force-stop", PACKAGE)
        launch()
        tap(button(*REMOVE))
        button(*ADD)
        transport = button(*PLAY)
        tap(transport)
        resumed = position("PLAYING")
        if not paused <= resumed < paused + 2000:
            raise AssertionError((paused, resumed))
        tap(transport)
        position("PAUSED", resumed)
        suspend()
        print(f"Restored {paused} ms, resumed at {resumed} ms")
    finally:
        shell("am", "force-stop", PACKAGE)


if __name__ == "__main__":
    main()

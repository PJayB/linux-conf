#!/usr/bin/python3 -I
"""Handle Mute / Brightness keys in Gaming Mode on the AYANEO Flip KB.

Steam only implements keys a Steam Deck has, so KEY_MUTE and KEY_BRIGHTNESS* from
the SiGma keyboard's consumer interface are ignored in gamescope. This reads them
(without grabbing, so Steam still sees everything) and acts only while gamescope
is running; in Desktop Mode GNOME handles them itself.
"""
import os
import pwd
import selectors
import subprocess
import time

import evdev
from evdev import ecodes as e

KBD_NAME = "SiGma Micro USB KeyBoard"
BACKLIGHT = "/sys/class/backlight/amdgpu_bl1"
STEPS = 16          # presses from min to max
MIN_FRAC = 0.02     # never go fully dark
WANTED = {e.KEY_MUTE, e.KEY_BRIGHTNESSUP, e.KEY_BRIGHTNESSDOWN}


def gamescope_uid():
    """UID owning gamescope-wl, or None if Gaming Mode isn't running."""
    for pid in filter(str.isdigit, os.listdir("/proc")):
        try:
            with open(f"/proc/{pid}/comm") as f:
                if f.read().strip() == "gamescope-wl":
                    return os.stat(f"/proc/{pid}").st_uid
        except OSError:
            pass
    return None


def toggle_mute(uid):
    user = pwd.getpwuid(uid).pw_name
    subprocess.run(
        ["runuser", "-u", user, "--", "env", f"XDG_RUNTIME_DIR=/run/user/{uid}",
         "wpctl", "set-mute", "@DEFAULT_AUDIO_SINK@", "toggle"],
        check=False, timeout=5)


def step_brightness(direction):
    with open(f"{BACKLIGHT}/max_brightness") as f:
        mx = int(f.read())
    with open(f"{BACKLIGHT}/brightness") as f:
        cur = int(f.read())
    step = max(1, mx // STEPS)
    new = min(mx, max(int(mx * MIN_FRAC), cur + direction * step))
    with open(f"{BACKLIGHT}/brightness", "w") as f:
        f.write(str(new))


def find_devices():
    devs = []
    for path in evdev.list_devices():
        try:
            d = evdev.InputDevice(path)
        except OSError:
            continue
        keys = set(d.capabilities().get(e.EV_KEY, []))
        if d.name == KBD_NAME and keys & WANTED:
            devs.append(d)
        else:
            d.close()
    return devs


def main():
    while True:
        devs = find_devices()
        if not devs:
            time.sleep(2)   # keyboard not present yet / re-enumerating after resume
            continue
        sel = selectors.DefaultSelector()
        for d in devs:
            sel.register(d, selectors.EVENT_READ)
        try:
            while True:
                for key, _ in sel.select():
                    for ev in key.fileobj.read():
                        if ev.type != e.EV_KEY or ev.code not in WANTED or ev.value == 0:
                            continue
                        uid = gamescope_uid()
                        if uid is None:
                            continue  # Desktop Mode: let GNOME handle it
                        if ev.code == e.KEY_MUTE and ev.value == 1:
                            toggle_mute(uid)
                        elif ev.code == e.KEY_BRIGHTNESSUP:
                            step_brightness(+1)   # value 1 = press, 2 = autorepeat
                        elif ev.code == e.KEY_BRIGHTNESSDOWN:
                            step_brightness(-1)
        except OSError:
            pass  # device vanished (USB re-enumeration); rescan
        finally:
            sel.close()
            for d in devs:
                try:
                    d.close()
                except OSError:
                    pass
        time.sleep(1)


if __name__ == "__main__":
    main()

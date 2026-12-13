#!/usr/bin/env python3
"""Boot Breadbin in VICE quickly, then run it at normal speed (make run-fast).

    runfast.py BOOT.prg DISK.d64 [x64sc options...]

VICE puts the kernel straight into RAM (-autostartprgmode 1) instead of
the KERNAL's slow LOAD from the disk, and runs in warp mode until the
login prompt (or a shell prompt) is on the screen. Then warp goes off
through VICE's remote monitor, so the C64 runs at its real speed, and
this waits until VICE is closed. The disk is drive 8, as with make run.

If no prompt shows up within TIMEOUT seconds (a kernel panic, a boot
problem), warp goes off anyway so the screen can be read.
"""
import os
import socket
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from vicetest import X64, free_port, screen_to_text

TIMEOUT = 60
PROMPTS = ("login:", "$ ", "kernel panic")


def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    boot, disk, extra = sys.argv[1], sys.argv[2], sys.argv[3:]
    port = free_port()
    vice = subprocess.Popen(
        [X64, "-remotemonitor", "-remotemonitoraddress", "ip4://127.0.0.1:%d" % port,
         "-warp", "-autostartprgmode", "1", "-8", disk] + extra + ["-autostart", boot])
    t0 = time.time()
    mon = connect(port, vice)
    if mon:
        up = wait_prompt(mon, vice)
        command(mon, "warp off")
        answer = command(mon, "warp")
        command(mon, "x")
        mon.close()
        print("runfast: %s after %.1f s; %s"
              % ("up" if up else "no prompt", time.time() - t0,
                 "warp off" if "is off" in answer else "warp: %r" % answer.strip()),
              flush=True)
    vice.wait()


def connect(port, vice):
    """The remote monitor's socket, once VICE listens (None if VICE ended)."""
    deadline = time.time() + 20
    while time.time() < deadline and vice.poll() is None:
        try:
            return socket.create_connection(("127.0.0.1", port), timeout=2)
        except OSError:
            time.sleep(0.2)
    return None


def command(mon, c, wait=0.1):
    """Send a monitor command, return what VICE answered."""
    mon.sendall((c + "\n").encode())
    time.sleep(wait)
    mon.settimeout(0.3)
    out = b""
    try:
        while True:
            d = mon.recv(65536)
            if not d:
                break
            out += d
    except socket.timeout:
        pass
    return out.decode(errors="replace")


def wait_prompt(mon, vice):
    """Until a prompt is on the C64's screen (screen RAM, read with the
    monitor's save command), the timeout, or VICE ending."""
    fd, path = tempfile.mkstemp(suffix=".bin")
    os.close(fd)
    deadline = time.time() + TIMEOUT
    try:
        while time.time() < deadline and vice.poll() is None:
            if os.path.exists(path):
                os.unlink(path)
            command(mon, 'save "%s" 0 0400 07e7' % path, 0.2)
            command(mon, "x")
            if os.path.exists(path) and os.path.getsize(path) >= 1002:
                with open(path, "rb") as f:
                    text = screen_to_text(f.read()[2:])
                if any(p in text for p in PROMPTS):
                    return True
            time.sleep(0.3)
        return False
    finally:
        if os.path.exists(path):
            os.unlink(path)


if __name__ == "__main__":
    main()

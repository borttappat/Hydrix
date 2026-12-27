"""Pass nh's live build display through untouched, then tidy its activation.

nom redraws its display without ending the last line, so a line filter (awk)
held that line back until the next frame and it flickered. Until the first
activation line, output goes to the terminal as it arrives; from there on it
goes to activation-filter.awk, which prints the unit summary.

Usage: python3 -u nh-passthrough.py <activation-filter.awk> <color>
"""

import os
import re
import subprocess
import sys

ANSI = re.compile(rb"\x1b\[[0-9;?]*[A-Za-z]")
ACTIVATION = re.compile(
    rb"^(> )?Activating"
    rb"|^activating the configuration"
    rb"|^setting up /etc"
    rb"|^Checking switch inhibitors"
    rb"|^(stopping|reloading|restarting|starting) "
    rb"|^NOT restarting "
    rb"|^the following new units were started"
    rb"|^warning: the following (user )?units failed"
    rb"|^lsblk: "
    rb"|^Warning: os-prober"
    rb"|^Its output will be used"
)


def write_all(fd, data):
    view = memoryview(data)
    while view:
        view = view[os.write(fd, view):]


def main():
    awk = subprocess.Popen(
        ["awk", "-v", "color=" + sys.argv[2], "-f", sys.argv[1]],
        stdin=subprocess.PIPE,
    )
    held = b""
    raw = True
    while True:
        data = os.read(0, 65536)
        if not data:
            break
        if not raw:
            awk.stdin.write(data)
            awk.stdin.flush()
            continue
        held += data
        while held:
            nl = held.find(b"\n")
            if nl < 0:
                # A partial line from nom (escape codes, box drawing) goes out now. Plain
                # text waits for its newline, since it may be the first activation line.
                if not held[:1].isalpha():
                    write_all(1, held)
                    held = b""
                break
            line = held[: nl + 1]
            if ACTIVATION.search(ANSI.sub(b"", line)):
                raw = False
                awk.stdin.write(held)
                awk.stdin.flush()
                held = b""
                break
            write_all(1, line)
            held = held[nl + 1:]
    if held:
        if raw:
            write_all(1, held)
        else:
            awk.stdin.write(held)
    awk.stdin.close()
    awk.wait()


if __name__ == "__main__":
    try:
        main()
    except (BrokenPipeError, KeyboardInterrupt):
        sys.exit(0)

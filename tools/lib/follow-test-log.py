#!/usr/bin/env python3
"""Stream XCTest progress only while the runner that started us is alive."""

import os
import re
import signal
import sys
import time


def main():
    # Only the build needs the lease and proof descriptors. Drop all inherited
    # descriptors even if a nested caller assigned nonstandard FD numbers.
    os.closerange(3, os.sysconf("SC_OPEN_MAX"))
    parent = os.getppid()
    if parent == 1:
        return

    def check_parent(_signal, _frame):
        if os.getppid() != parent:
            # A full stdout pipe can block both write() and interpreter shutdown.
            os._exit(0)

    signal.signal(signal.SIGALRM, check_parent)
    signal.setitimer(signal.ITIMER_REAL, 0.25, 0.25)
    pattern = re.compile(sys.argv[2].encode())
    with open(sys.argv[1], "rb") as log:
        partial = b""
        while True:
            line = log.readline()
            if not line:
                time.sleep(0.25)
                continue
            if not line.endswith(b"\n"):
                partial += line
                continue
            line = partial + line
            partial = b""
            if pattern.search(line):
                sys.stdout.buffer.write(line)
                sys.stdout.buffer.flush()


if __name__ == "__main__":
    main()

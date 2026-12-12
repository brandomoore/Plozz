#!/usr/bin/env python3
"""Stream XCTest progress only while the runner that started us is alive."""

import os
import re
import sys
import time


def main():
    # Only the build needs the lease and proof descriptors. Drop all inherited
    # descriptors even if a nested caller assigned nonstandard FD numbers.
    os.closerange(3, os.sysconf("SC_OPEN_MAX"))
    parent = os.getppid()
    pattern = re.compile(sys.argv[2].encode())
    with open(sys.argv[1], "rb") as log:
        partial = b""
        while parent != 1 and os.getppid() == parent:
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

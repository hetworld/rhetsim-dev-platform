#!/usr/bin/env python3
"""Relay a UART log to stdout and keyboard input to its FIFO.

Usage: uart-relay.py <fifo> <log> [label]

The pane's tty is put in non-canonical/no-echo mode by the caller, so stdin
bytes are forwarded one by one to the FIFO opened by the simulator. The log
file is read from the beginning in a helper thread so the boot output and the
interactive session share one pane.
"""
import os
import sys
import threading
import time


def tail_log(path: str) -> None:
    while not os.path.exists(path):
        time.sleep(0.02)
    fd = os.open(path, os.O_RDONLY)
    while True:
        data = os.read(fd, 4096)
        if data:
            os.write(1, data)
        else:
            time.sleep(0.02)


def main() -> int:
    if len(sys.argv) not in (3, 4):
        print("usage: uart-relay.py <fifo> <log> [label]", file=sys.stderr)
        return 2
    fifo, log = sys.argv[1], sys.argv[2]
    label = sys.argv[3] if len(sys.argv) == 4 else "UART (keyboard enabled)"
    threading.Thread(target=tail_log, args=(log,), daemon=True).start()
    os.write(1, (label + "\r\n").encode())
    # Blocks until the simulator opens the read side of the FIFO.
    out = os.open(fifo, os.O_WRONLY)
    try:
        while True:
            data = os.read(0, 256)
            if not data:
                break
            try:
                os.write(out, data)
            except BrokenPipeError:
                break
    finally:
        os.close(out)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

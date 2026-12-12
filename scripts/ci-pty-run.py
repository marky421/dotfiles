#!/usr/bin/env python3
"""Run a CI command with terminal I/O, no input, and a prompt/timeout guard."""

import os
import pty
import select
import signal
import sys
import time


PROMPTS = (
    b"do you want to proceed",
    b"[y/n]",
    b"press return",
    b"press enter to continue",
    b"password:",
    b"are you sure",
)


def strip_ansi(data, state):
    """Strip CSI, OSC, and other ESC sequences, including across reads."""
    clean = bytearray()
    for char in data:
        if state == "text":
            if char == 27:
                state = "escape"
            else:
                clean.append(char)
        elif state == "escape":
            if char == ord("["):
                state = "csi"
            elif char == ord("]"):
                state = "osc"
            elif 32 <= char <= 47:
                state = "intermediate"
            else:
                state = "text"
        elif state == "csi":
            if 64 <= char <= 126:
                state = "text"
        elif state == "intermediate":
            if 48 <= char <= 126:
                state = "text"
        elif state == "osc":
            if char == 7:
                state = "text"
            elif char == 27:
                state = "osc_escape"
        elif state == "osc_escape":
            state = "text" if char == ord("\\") else "osc"
    return clean, state


def find_prompt(data):
    lowered = data.lower()
    return next((pattern for pattern in PROMPTS if pattern in lowered), None)


def signal_group(pid, sig):
    try:
        os.killpg(pid, sig)
    except ProcessLookupError:
        pass


def main():
    usage = "usage: ci-pty-run.py [--timeout SECONDS] [--log FILE] -- command [args...]"
    args = sys.argv[1:]
    timeout = 1800.0
    log_path = None
    try:
        while args and args[0] != "--":
            option, value = args[:2]
            if option == "--timeout":
                timeout = float(value)
                if not 0 < timeout < float("inf"):
                    raise ValueError("timeout must be positive and finite")
            elif option == "--log":
                log_path = value
            else:
                raise ValueError("unknown option: " + option)
            args = args[2:]
        if len(args) < 2 or args[0] != "--":
            raise ValueError("a command after -- is required")
    except ValueError as error:
        print(f"ci-pty-run: {error}\n{usage}", file=sys.stderr)
        return 2

    log = open(log_path, "wb") if log_path is not None else None
    pid, master = pty.fork()
    if pid == 0:
        try:
            os.execvp(args[1], args[1:])
        except OSError as error:
            print(f"ci-pty-run: {error}", file=sys.stderr, flush=True)
            os._exit(127)

    deadline = time.monotonic() + timeout
    kill_deadline = None
    status = None
    eof = False
    failure = None
    detected = None
    captured = bytearray()
    ansi_state = "text"
    overlap = max(map(len, PROMPTS))
    try:
        while True:
            if status is None:
                reaped, child_status = os.waitpid(pid, os.WNOHANG)
                if reaped:
                    status = child_status
            now = time.monotonic()
            if failure is None and now >= deadline:
                failure = 124
                signal_group(pid, signal.SIGTERM)
                kill_deadline = now + 1
            if kill_deadline is not None and now >= kill_deadline:
                signal_group(pid, signal.SIGKILL)
                kill_deadline = None
            if eof and status is not None and kill_deadline is None:
                break
            if eof:
                time.sleep(0.05)
                continue
            ready, _, _ = select.select([master], [], [], 0.05)
            if not ready:
                continue
            try:
                data = os.read(master, 65536)
            except OSError as error:
                # EIO (errno 5) is also how a closed PTY reports EOF on Linux/macOS.
                if error.errno != 5:
                    raise
                data = b""
            if not data:
                eof = True
                continue
            sys.stdout.buffer.write(data)
            sys.stdout.buffer.flush()
            if log is not None:
                log.write(data)
                log.flush()
            clean, ansi_state = strip_ansi(data, ansi_state)
            start = max(0, len(captured) - overlap)
            captured.extend(clean)
            if failure is None:
                detected = find_prompt(captured[start:])
                if detected is not None:
                    # Stop blocked reads immediately; never send input to the PTY.
                    failure = 3
                    signal_group(pid, signal.SIGTERM)
                    kill_deadline = time.monotonic() + 1
    finally:
        os.close(master)
        if log is not None:
            log.close()
        if status is None:
            signal_group(pid, signal.SIGKILL)
            _, status = os.waitpid(pid, 0)

    if failure == 124:
        print(
            f"ci-pty-run: timed out after {timeout:g} s (possible interactive prompt)",
            file=sys.stderr,
        )
        return 124
    detected = find_prompt(captured)
    if detected is not None:
        print(
            "ci-pty-run: interactive prompt detected: " + detected.decode("ascii"),
            file=sys.stderr,
        )
        return 3
    if os.WIFSIGNALED(status):
        return 128 + os.WTERMSIG(status)
    return os.WEXITSTATUS(status)


if __name__ == "__main__":
    sys.exit(main())

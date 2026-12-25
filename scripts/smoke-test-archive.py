#!/usr/bin/env python3
"""Start the packaged mswift in a terminal and lint a file with it.

Location: scripts/smoke-test-archive.py
Role: Proves that the archive works on a machine that did not build it. The
      first release did not: its program stopped at launch because a resource
      bundle was missing, and nothing noticed, because the program still found
      the bundle in the build folder of the machine that built it (issue 37).

To reproduce a user's machine, the archive is unpacked into a temporary folder,
the program is started through a symlink in another folder (as Homebrew does),
and the sandbox hides .build from it. PATH holds only the system folders, since
an installed lua-language-server would report the same mistake in lint's place.
The test then loads the file, presses `l` and waits for the luacheck warning,
which appears only if the bundle was found.

Usage:
  scripts/smoke-test-archive.py <zip> <name of the program in the zip>
"""

import fcntl
import os
import pathlib
import pty
import re
import select
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
EXPECTED_FILES = ("MoonSwift_MoonSwiftCore.bundle", "LICENSE", "THIRD-PARTY-NOTICES.txt")
ROWS, COLUMNS = 40, 120
TIMEOUT = 15  # seconds, for each of the four waits

SOURCE = "print(not_declared)\n"
PROJECT = """\
lua_version = "5.4"

[[source]]
path = "script.lua"
"""
# What to press, what the screen must then show, and the step's name. The last
# text is luacheck's code for an undefined global. Spaces do not count: the
# program does not draw a space again where the screen already has one.
STEPS = (
    (None, "script.lua", "starting"),
    ("\r", "not_declared", "loading the file"),
    ("l", "[linting", "starting lint"),
    (None, "[113]", "linting the file"),
)
ESCAPES = re.compile(rb"\x1b\[[0-9;?]*[ -/]*[@-~]|\x1b[()][A-Z0-9]|\x1b[=>]")


class Session:
    """The program running in a pseudo-terminal."""

    def __init__(self, command, folder):
        self.output = b""
        self.closed = False
        self.pid, self.terminal = pty.fork()
        if self.pid == 0:
            os.chdir(folder)
            os.environ["TERM"] = "xterm-256color"
            os.environ["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
            os.execvp(command[0], command)
        fcntl.ioctl(self.terminal, termios.TIOCSWINSZ,
                    struct.pack("HHHH", ROWS, COLUMNS, 0, 0))

    def text(self):
        """What was drawn so far, without escape sequences and spaces."""
        return "".join(ESCAPES.sub(b"", self.output).decode("utf-8", "replace").split())

    def wait_for(self, wanted, key=None):
        """Read until `wanted` is in the output. False if the program ends first.

        `key` is pressed again every two seconds: the program ignores `l` until
        its lint engine is ready.
        """
        deadline = time.monotonic() + TIMEOUT
        next_press = time.monotonic()
        wanted = "".join(wanted.split())
        while wanted not in self.text():
            now = time.monotonic()
            if now > deadline:
                return False
            if key and now >= next_press:
                os.write(self.terminal, key.encode())
                next_press = now + 2
            if select.select([self.terminal], [], [], 0.2)[0]:
                try:
                    data = os.read(self.terminal, 65536)
                except OSError:  # the program closed the terminal
                    data = b""
                if not data:
                    self.closed = True
                    return False
                self.output += data
        return True

    def end(self):
        """Stop the program and describe how it ended."""
        # A program that closed its terminal is ending: wait for its status.
        ended, status = os.waitpid(self.pid, 0 if self.closed else os.WNOHANG)
        if ended == 0:
            os.kill(self.pid, signal.SIGKILL)
            os.close(self.terminal)
            os.waitpid(self.pid, 0)
            return "still running"
        os.close(self.terminal)
        if os.WIFSIGNALED(status):
            return f"killed by {signal.Signals(os.WTERMSIG(status)).name}"
        return f"exit code {os.WEXITSTATUS(status)}"


def main():
    if len(sys.argv) != 3:
        sys.exit(f"usage: {sys.argv[0]} <zip> <name of the program in the zip>")
    archive, program = pathlib.Path(sys.argv[1]).resolve(), sys.argv[2]

    with tempfile.TemporaryDirectory() as temporary:
        folder = pathlib.Path(temporary).resolve()
        for name in ("package", "bin", "work"):
            (folder / name).mkdir()
        # unzip, not zipfile: zipfile drops the executable permission.
        subprocess.run(["unzip", "-q", str(archive), "-d", str(folder / "package")], check=True)
        missing = [n for n in EXPECTED_FILES + (program,) if not (folder / "package" / n).exists()]
        if missing:
            sys.exit(f"FAIL: not in the archive: {', '.join(missing)}")
        (folder / "bin" / "mswift").symlink_to(folder / "package" / program)
        (folder / "work" / "script.lua").write_text(SOURCE)
        (folder / "work" / "moonswift.toml").write_text(PROJECT)

        profile = f'(version 1)(allow default)(deny file-read* (subpath "{ROOT / ".build"}"))'
        session = Session(
            ["sandbox-exec", "-p", profile, str(folder / "bin" / "mswift")],
            folder / "work")
        for key, wanted, step in STEPS:
            passed = session.wait_for(wanted, key)
            if not passed:
                break
        ending = session.end()
        if not passed:
            print(session.text()[-3000:])
            sys.exit(f"FAIL while {step}: the program was {ending}")
    print("PASS: the packaged program starts and lints")


if __name__ == "__main__":
    main()

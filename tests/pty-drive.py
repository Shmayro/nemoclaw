#!/usr/bin/env python3
"""Drive an interactive command in a pseudo-terminal, for tests.

  pty-drive.py TIMEOUT 'EXPECT=>SEND' ... -- COMMAND [ARGS]

Each step waits (up to TIMEOUT seconds) until the output so far matches the
EXPECT regex, then sends SEND (escapes such as \\n and \\x03 for Ctrl-C are
understood). A step with an empty SEND only waits. After the last step the
output is collected for up to 3 more seconds. The whole transcript is printed; the
exit status is 1 when an expectation was not met.
"""

import os
import pty
import re
import select
import sys
import time


def main():
    timeout = float(sys.argv[1])
    sep = sys.argv.index("--")
    steps = [s.split("=>", 1) for s in sys.argv[2:sep]]
    command = sys.argv[sep + 1:]
    pid, fd = pty.fork()
    if pid == 0:
        os.environ["TERM"] = "dumb"
        os.execvp(command[0], command)
    output = b""
    status = 0

    def read_for(seconds, pattern=None):
        nonlocal output
        deadline = time.time() + seconds
        while time.time() < deadline:
            if pattern and re.search(pattern, output.decode(errors="replace")):
                return True
            ready, _, _ = select.select([fd], [], [], 0.2)
            if ready:
                try:
                    data = os.read(fd, 65536)
                except OSError:
                    return bool(pattern and re.search(pattern, output.decode(errors="replace")))
                if not data:
                    break
                output += data
        return bool(pattern and re.search(pattern, output.decode(errors="replace")))

    for expect, send in steps:
        if not read_for(timeout, expect):
            sys.stdout.write(output.decode(errors="replace"))
            print(f"\npty-drive: timed out waiting for {expect!r}", file=sys.stderr)
            os.kill(pid, 9)
            sys.exit(1)
        # Consume what matched so the next step needs new output.
        match = list(re.finditer(expect, output.decode(errors="replace")))[-1]
        sys.stdout.write(output.decode(errors="replace")[: match.end()])
        output = output.decode(errors="replace")[match.end():].encode()
        if send:
            os.write(fd, send.encode().decode("unicode_escape").encode())
    # Collect what follows the last step briefly; an interactive shell would
    # otherwise keep the terminal open until the timeout.
    read_for(min(timeout, 3))
    sys.stdout.write(output.decode(errors="replace"))
    try:
        os.kill(pid, 9)
    except ProcessLookupError:
        pass
    sys.exit(status)


if __name__ == "__main__":
    main()

"""Run a command with stdin and stdout on a pseudo-terminal, as at a shell.

Usage: python3 at-terminal.py ANSWERS COMMAND [ARG...]

Prints everything the command writes. ANSWERS is a comma-separated list,
typed in order, each followed by a newline, whenever the output stops at a
question: a line ending in "] " ("[y/N] ", "[n] ") with nothing after it.
An empty answer, and every question past the last answer, just presses
return. Exits with the command's status. `script` cannot stand in: macOS's
version drops input piped to it.
"""
import os
import pty
import select
import sys
import time

answers = [a.encode() for a in sys.argv[1].split(",")]
pid, fd = pty.fork()
if pid == 0:
    os.execvp(sys.argv[2], sys.argv[2:])

output = b""
answered_upto = 0  # output already answered; a question lies past it
deadline = time.monotonic() + 60
while time.monotonic() < deadline:
    ready, _, _ = select.select([fd], [], [], 1)
    if not ready:
        continue
    try:
        chunk = os.read(fd, 4096)
    except OSError:  # Linux raises EIO once the command closes the terminal.
        break
    if not chunk:
        break
    output += chunk
    if output.endswith(b"] ") and len(output) > answered_upto:
        os.write(fd, (answers.pop(0) if answers else b"") + b"\n")
        answered_upto = len(output)
else:
    os.kill(pid, 9)
    sys.stdout.write(output.decode(errors="replace"))
    sys.exit("at-terminal: timed out")

sys.stdout.write(output.decode(errors="replace").replace("\r\n", "\n"))
_, status = os.waitpid(pid, 0)
sys.exit(os.waitstatus_to_exitcode(status))

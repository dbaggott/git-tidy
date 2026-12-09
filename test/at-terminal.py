"""Run a command with stdin and stdout on a pseudo-terminal, as at a shell.

Usage: python3 at-terminal.py ANSWER COMMAND [ARG...]

Prints everything the command writes. The first time the output shows a
"[y/N]" question, ANSWER and a newline are typed in; an empty ANSWER just
presses return. Exits with the command's status. `script` cannot stand in:
macOS's version drops input piped to it.
"""
import os
import pty
import select
import sys
import time

answer = sys.argv[1].encode()
pid, fd = pty.fork()
if pid == 0:
    os.execvp(sys.argv[2], sys.argv[2:])

output = b""
answered = False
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
    if not answered and b"[y/N]" in output:
        os.write(fd, answer + b"\n")
        answered = True
else:
    os.kill(pid, 9)
    sys.stdout.write(output.decode(errors="replace"))
    sys.exit("at-terminal: timed out")

sys.stdout.write(output.decode(errors="replace").replace("\r\n", "\n"))
_, status = os.waitpid(pid, 0)
sys.exit(os.waitstatus_to_exitcode(status))

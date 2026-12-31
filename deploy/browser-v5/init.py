import os, sys

assert os.getuid() == 64500 and os.getpid() == 1
fd, pid = map(int, sys.argv[1:])
os.write(fd, b"G")
os.close(fd)
# PID 1 kills the entire private PID namespace on peer disconnect.
import select

os.close(1)
watch = select.poll()
watch.register(0, select.POLLRDHUP | select.POLLHUP | select.POLLERR)
while True:
    child, st = os.waitpid(-1, os.WNOHANG)
    if not child:
        if watch.poll(100):
            sys.exit(0)
        continue
    if child == pid:
        sys.exit(os.waitstatus_to_exitcode(st) if os.WIFEXITED(st) else 2)

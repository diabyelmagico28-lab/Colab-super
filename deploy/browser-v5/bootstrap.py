import os, sys

assert os.getpid() == 1 and os.getuid() == 0
os.setgroups([])
ready, send = os.pipe()
go, release = os.pipe()
pid = os.fork()
if not pid:
    os.close(ready)
    os.close(release)
    os.unshare(os.CLONE_NEWUSER)
    os.write(send, b"R")
    os.close(send)
    assert os.read(go, 1) == b"G"
    os.close(go)
    import ctypes

    libc = ctypes.CDLL(None, use_errno=True)
    for cap in range(int(open("/proc/sys/kernel/cap_last_cap").read()) + 1):
        if libc.prctl(24, cap, 0, 0, 0) != 0:
            raise OSError(ctypes.get_errno(), "bounding drop")
    os.setresgid(64500, 64500, 64500)
    os.setresuid(64500, 64500, 64500)
    os.execv("/usr/bin/python3", ["python3", "-I", "-B", "/check.py", *sys.argv[1:]])
os.close(go)
os.close(send)
assert os.read(ready, 1) == b"R"
os.close(ready)
for name in ("uid_map", "gid_map"):
    with open("/proc/%d/%s" % (pid, name), "w") as f:
        f.write("64500 64500 1\n")
print("V5 private UID/GID mapping ready", file=sys.stderr, flush=True)
os.set_inheritable(release, True)
os.execv(
    "/usr/bin/setpriv",
    [
        "setpriv",
        "--reuid=64500",
        "--regid=64500",
        "--clear-groups",
        "--bounding-set=-all",
        "--no-new-privs",
        "/usr/bin/python3",
        "-I",
        "-B",
        "/init.py",
        str(release),
        str(pid),
    ],
)

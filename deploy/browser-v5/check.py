import os, re, socket, sys, pathlib, subprocess

P = pathlib.Path


def require(cond, label):
    if not cond:
        print("V5 gate failed:", label, file=sys.stderr, flush=True)
        sys.exit(2)


st = P("/proc/self/status").read_text()
require(
    os.getuid() == os.geteuid() == 64500
    and os.getegid() == 64500
    and not os.getgroups(),
    "uid",
)
for key in ("CapEff", "CapPrm", "CapAmb", "CapInh", "CapBnd"):
    require(re.search(key + r":\s+0+\n", st), key)
require("NoNewPrivs:\t1" in st, "nnp")
require(
    os.getpid() == 2 and os.getppid() == 1 and os.readlink("/proc/self") == "2", "pid1"
)
require(
    not [
        p for p in P("/proc").iterdir() if p.name.isdigit() and p.name not in ("1", "2")
    ],
    "private proc",
)
for ns, host in zip(
    ["net", "mnt", "ipc", "uts", "pid", "user"], sys.argv[1:7], strict=True
):
    require(os.readlink("/proc/self/ns/" + ns) != host, ns)
require({name for _, name in socket.if_nameindex()} <= {"lo"}, "interfaces")
for p in ["/home", "/root", "/home/runner", "/run/docker.sock", "/dev/kvm"]:
    if P(p).exists():
        print("V5 masked path", p, oct(os.stat(p).st_mode & 0o777), file=sys.stderr)
        require(
            p in ["/home", "/root"]
            and not any(os.access(p, flag) for flag in (os.R_OK, os.W_OK, os.X_OK)),
            p,
        )
    else:
        require(not os.access(p, os.R_OK), "path denied")
for path in ["/usr", "/opt/google/chrome", "/"]:
    require(os.statvfs(path).f_flag & os.ST_RDONLY, "readonly")
require(os.access("/tmp", os.W_OK) and os.access("/dev/shm", os.W_OK), "tmpfs")
print(
    "V5 verified PID 1; isolated proc, pid/user/net/mnt/ipc/uts; nonroot, caps zero, NNP=1; readonly root, private tmp and shm",
    file=sys.stderr,
    flush=True,
)
args = [
    "--remote-debugging-pipe",
    "--headless",
    "--no-first-run",
    "--no-default-browser-check",
    "--disable-background-networking",
    "--disable-quic",
    "--host-resolver-rules=MAP * ~NOTFOUND",
    "--disable-extensions",
    "--no-startup-window",
    "--disable-sync",
    "--disable-component-update",
]
os.dup2(0, 3)
os.dup2(1, 4)
os.set_blocking(3, True)
os.set_blocking(4, True)
p = subprocess.Popen(
    ["/opt/google/chrome/chrome", "--user-data-dir=/tmp/v5"] + args,
    pass_fds=(3, 4),
    stdin=subprocess.DEVNULL,
    stdout=subprocess.DEVNULL,
    stderr=subprocess.DEVNULL,
    env={"PATH": "/usr/bin:/bin", "HOME": "/tmp", "TMPDIR": "/tmp", "LANG": "C.UTF-8"},
)
for fd in (0, 1, 3, 4):
    os.close(fd)
rc = p.wait()
print("V5 Chrome exit", rc, file=sys.stderr, flush=True)
sys.exit(rc if rc >= 0 else 128 - rc)

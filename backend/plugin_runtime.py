"""MCP execution in an explicitly provisioned, network-isolated Linux rootfs.

No arbitrary command, inherited environment, workspace, or server secret is mounted.
The operator is responsible for the security and patch-level of the dedicated rootfs
and bubblewrap. Unavailable/unsupported isolation fails closed.
"""
import asyncio
import contextlib
import json
import os
import re
import time
import tempfile
from pathlib import Path

from .plugin_bundle import inspect_bundle
from .plugin_schema import check_schema, validate_arguments
from .plugin_remote import (
    MAX_REPLY, PluginError, Remote, checked_result, initialize, public_client,
)


def cgroup_root():
    raw = os.getenv("COLAB_PLUGIN_CGROUP_ROOT")
    if not raw:
        return None
    base = Path(raw)
    try:
        if (not base.is_absolute() or not base.is_relative_to("/sys/fs/cgroup")
                or base == Path("/sys/fs/cgroup") or base.resolve() != base
                or not base.is_dir() or not {"cpu","memory","pids"}.issubset(
                    (base/"cgroup.subtree_control").read_text().split())):
            return None
    except OSError:
        return None
    return base


@contextlib.contextmanager
def resource_group():
    base = cgroup_root()
    if base is None:
        raise PluginError("aggregate_sandbox_unavailable")
    import secrets
    group = base / ("cs-mcpb-" + secrets.token_hex(12))
    try:
        group.mkdir()
        for name, value in {"memory.max":"536870912", "memory.swap.max":"0",
                            "memory.oom.group":"1", "pids.max":"32", "cpu.max":"50000 100000"}.items():
            (group/name).write_text(value)
        if not (group/"cgroup.kill").exists() or not os.access(group/"cgroup.kill",os.W_OK) or not os.access(group/"cgroup.procs",os.W_OK):
            raise PluginError("aggregate_sandbox_unavailable")
        yield group
    except OSError:
        raise PluginError("aggregate_sandbox_unavailable") from None
    finally:
        if group.exists():
            # cgroup.kill covers descendants that create new sessions. No
            # plugin is launched without a successfully configured group.
            with contextlib.suppress(OSError):
                (group/"cgroup.kill").write_text("1")
            # Kill precedes all waits. Wait only a bounded interval for the
            # kernel to release the group's descendants and pipe handles.
            for _ in range(20):
                try:
                    if "populated 1" not in (group/"cgroup.events").read_text():
                        group.rmdir()
                        break
                except FileNotFoundError:
                    break
                except OSError:
                    pass
                time.sleep(0.025)
            if group.exists():
                raise PluginError("sandbox_cleanup_incomplete")


LAUNCH_GATE = ('read -r gate < "/proc/self/fd/$2" && [ "$gate" = go ] || exit 125; '
               'echo "$$" > "$1/cgroup.procs" || exit 125; shift 2; exec "$@"')


def sandbox_root():
    configured = os.getenv("COLAB_PLUGIN_SANDBOX_ROOT")
    if not configured or os.name != "posix" or os.geteuid() == 0 or cgroup_root() is None:
        return None
    root = Path(configured)
    # This is an administrator-provisioned root filesystem separate from the
    # coordinator. Never bind the host root, home, workspace, or /usr as fallback.
    if (not root.is_absolute() or root == Path("/") or root.resolve() != root
            or not root.is_dir() or not (root / "usr/bin/python3").exists()
            or not Path("/usr/bin/bwrap").is_file()
            or not Path("/usr/bin/prlimit").is_file()
            or root in (Path("/usr"), Path("/home"), Path("/tmp"), Path("/var"))):
        return None
    return root


class Stdio:
    def __init__(self, proc):
        self.proc = proc
        self.counter = 0

    async def rpc(self, method, params=None, *, notification=False):
        self.counter += 1
        obj = {"jsonrpc": "2.0", "method": method}
        if params is not None:
            obj["params"] = params
        if not notification:
            obj["id"] = self.counter
        try:
            self.proc.stdin.write(json.dumps(obj, ensure_ascii=False, allow_nan=False).encode() + b"\n")
            await self.proc.stdin.drain()
            if notification:
                return
            for _ in range(16):
                line = await self.proc.stdout.readline()
                if not line or len(line) > MAX_REPLY:
                    raise PluginError("sandbox_rpc_failed")
                msg = json.loads(line)
                if not isinstance(msg, dict):
                    raise PluginError("invalid_rpc_response")
                if "method" in msg:
                    if "id" in msg:
                        raise PluginError("server_requests_forbidden")
                    continue
                return checked_result(msg, self.counter)
        except (ValueError, OSError, RecursionError) as e:
            if isinstance(e, PluginError):
                raise
            raise PluginError("sandbox_rpc_failed") from None
        raise PluginError("sandbox_rpc_failed")


@contextlib.asynccontextmanager
async def local(bundle):
    root = sandbox_root()
    if root is None:
        raise PluginError("sandbox_unavailable")
    with resource_group() as group, tempfile.TemporaryDirectory(prefix="cs-mcpb-") as folder:
        meta = inspect_bundle(bundle, extract=folder)
        if not meta["runnable"]:
            raise PluginError("unsupported_runtime_or_permissions")
        command = [
            "/usr/bin/prlimit", "--as=536870912", "--cpu=15", "--nofile=64",
            "--nproc=64", "--fsize=8388608", "--core=0", "--",
            "/usr/bin/bwrap", "--unshare-all", "--disable-userns", "--cap-drop", "ALL",
            "--die-with-parent", "--new-session", "--ro-bind", str(root), "/",
            "--proc", "/proc", "--dev", "/dev", "--size", "16777216", "--tmpfs", "/tmp",
            "--ro-bind", folder, "/bundle", "--chdir", "/bundle", "--clearenv",
            "--setenv", "HOME", "/tmp", "--setenv", "PATH", "/usr/bin",
            "--setenv", "LANG", "C.UTF-8", "--setenv", "PYTHONUNBUFFERED", "1",
            "--setenv", "PYTHONPATH", "/bundle/server/lib",
            "/usr/bin/python3", "-B", "-s", "/bundle/" + meta["entry"],
        ]
        # The trusted shell waits for a one-use launch gate. EOF means the
        # owning coroutine was cancelled before process creation completed.
        # No untrusted code runs before the launch is owned and joins cgroup.
        gate_read, gate_write = os.pipe()
        launcher = ["/bin/sh","-c",LAUNCH_GATE,"cs-mcpb",str(group),str(gate_read)]
        proc = None
        spawn = asyncio.create_task(asyncio.create_subprocess_exec(
            *launcher, *command, stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.DEVNULL, env={"PATH": "/usr/bin:/bin"},
            cwd="/", close_fds=True, pass_fds=(gate_read,), start_new_session=True,
            limit=MAX_REPLY + 1,
        ))
        try:
            proc = await asyncio.shield(spawn)
            os.write(gate_write,b"go\n")
            os.close(gate_write)
            gate_write = None
            os.close(gate_read)
            gate_read = None
            yield Stdio(proc)
        finally:
            # Close the gate first, including when spawn failed/cancelled.
            if gate_write is not None:
                os.close(gate_write)
            if proc is None:
                try:
                    proc = await asyncio.wait_for(asyncio.shield(spawn),2)
                except (TimeoutError,OSError,ValueError,asyncio.CancelledError):
                    # Keep the read descriptor until spawn settles: its number
                    # must not be recycled into an unrelated inherited file.
                    remaining = gate_read
                    gate_read = None
                    def discard(future):
                        if remaining is not None:
                            os.close(remaining)
                        with contextlib.suppress(Exception,asyncio.CancelledError):
                            late = future.result()
                            if late.returncode is None:
                                late.kill()
                    spawn.add_done_callback(discard)
            if gate_read is not None:
                os.close(gate_read)
            # Aggregate kill before any reap. This also catches children that
            # retain stdout or made their own process groups.
            (group/"cgroup.kill").write_text("1")
            if proc is not None:
                if proc.returncode is None:
                    with contextlib.suppress(ProcessLookupError):
                        proc.kill()
                if proc.stdin is not None:
                    proc.stdin.close()
                try:
                    await asyncio.wait_for(proc.wait(),2)
                except TimeoutError:
                    raise PluginError("sandbox_cleanup_incomplete") from None


@contextlib.asynccontextmanager
async def transport(row, bundle):
    if row["kind"] == "bundle":
        async with local(bundle) as conn:
            yield conn
    else:
        async with public_client() as client:
            conn = Remote(row["url"], client)
            try:
                yield conn
            finally:
                await conn.close()


def tool_list(response):
    if not isinstance(response, dict) or response.get("nextCursor"):
        raise PluginError("unsupported_tool_pagination")
    tools = response.get("tools")
    if not isinstance(tools, list) or not 0 < len(tools) <= 64:
        raise PluginError("invalid_tool_list")
    names, result = set(), []
    for tool in tools:
        if not isinstance(tool, dict):
            raise PluginError("invalid_tool")
        name, schema = tool.get("name"), tool.get("inputSchema")
        desc = tool.get("description", "")
        if (not isinstance(name, str) or not re.fullmatch(r"[A-Za-z0-9_.:-]{1,100}", name)
                or name in names or not isinstance(schema, dict)
                or schema.get("type") != "object"
                or not isinstance(desc, str) or len(desc) > 2000):
            raise PluginError("invalid_tool")
        try:
            raw = json.dumps(schema, ensure_ascii=False, allow_nan=False).encode()
        except (ValueError, RecursionError):
            raise PluginError("invalid_tool") from None
        if len(raw) > 6000:
            raise PluginError("invalid_tool")
        names.add(name)
        try:
            check_schema(schema)
            supported = True
        except PluginError:
            supported = False
        result.append({"name": name, "description": desc, "inputSchema": schema,
                       "supported": supported})
    return sorted(result, key=lambda x: x["name"])


async def execute(row, bundle, *, expected=None, name=None, arguments=None,
                  connector=transport):
    try:
        async with asyncio.timeout(24):
            async with connector(row, bundle) as conn:
                await initialize(conn)
                tools = tool_list(await conn.rpc("tools/list"))
                if name is None:
                    return tools
                if expected != tools:
                    raise PluginError("tools_changed")
                tool = next((t for t in tools if t["name"] == name),None)
                if tool is None or not tool["supported"]:
                    raise PluginError("tool_not_found_or_unsupported")
                validate_arguments(arguments, tool["inputSchema"])
                result = await conn.rpc("tools/call", {"name": name, "arguments": arguments})
                if not isinstance(result, dict):
                    raise PluginError("invalid_tool_result")
                # No interpretation or automatic forwarding to a model.
                if len(json.dumps(result, ensure_ascii=False, allow_nan=False).encode()) > MAX_REPLY:
                    raise PluginError("response_too_large")
                return result
    except (TimeoutError, OSError, ValueError, RecursionError) as e:
        if isinstance(e, PluginError):
            raise
        raise PluginError("execution_failed_or_timed_out") from None

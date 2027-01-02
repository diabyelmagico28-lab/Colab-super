"""Bounded MCP Bundle inspection. Import does not install dependencies or execute code."""
import hashlib
import io
import json
import re
import stat
import zipfile
from pathlib import Path

MAX_BUNDLE = 8 * 1024 * 1024
MAX_UNPACKED = 32 * 1024 * 1024
MAX_ENTRIES = 512
MAX_ENTRY = MAX_BUNDLE
NAME = re.compile(r"[a-zA-Z0-9][a-zA-Z0-9_.-]{0,95}\Z")
VERSION = re.compile(r"[0-9]+\.[0-9]+\.[0-9]+(?:[-+][a-zA-Z0-9.-]+)?\Z")
SAFE_COMPONENT = re.compile(r"[a-zA-Z0-9_.@+-]{1,128}\Z")


class BundleError(ValueError):
    pass


def text(value, limit):
    if not isinstance(value, str) or not value or len(value) > limit or any(
        ord(c) < 32 or ord(c) == 127 or 0x202A <= ord(c) <= 0x202E
        or 0x2066 <= ord(c) <= 0x2069 for c in value
    ):
        raise BundleError("invalid_metadata")
    return value


def path_parts(name):
    if not isinstance(name, str) or not 1 <= len(name) <= 320:
        raise BundleError("unsafe_path")
    parts = name.rstrip("/").split("/")
    if len(parts) > 16 or any(
        not SAFE_COMPONENT.fullmatch(part) or part in (".", "..")
        or part.endswith(".") or part.split(".")[0].upper() in
        {"CON", "PRN", "AUX", "NUL", *(f"COM{i}" for i in range(1, 10)),
         *(f"LPT{i}" for i in range(1, 10))}
        for part in parts
    ):
        raise BundleError("unsafe_path")
    return parts


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise BundleError("duplicate_json")
        result[key] = value
    return result


def _manifest(raw, files):
    if len(raw) > 65536:
        raise BundleError("manifest_too_large")
    d = json.loads(raw.decode("utf-8"), object_pairs_hook=unique_object,
                   parse_constant=lambda _: (_ for _ in ()).throw(BundleError("invalid_json")))
    if not isinstance(d, dict):
        raise BundleError("invalid_manifest")
    manifest_version = d.get("manifest_version", d.get("dxt_version"))
    if manifest_version not in {"0.1", "0.2", "0.3", "0.4"}:
        raise BundleError("unsupported_manifest_version")
    name, version = text(d.get("name"), 96), text(d.get("version"), 80)
    if not NAME.fullmatch(name) or not VERSION.fullmatch(version):
        raise BundleError("invalid_name_version")
    description = text(d.get("description"), 1024)
    display = text(d.get("display_name", name), 128)
    author = d.get("author")
    if not isinstance(author, dict):
        raise BundleError("invalid_author")
    author = text(author.get("name"), 128)
    server = d.get("server")
    if not isinstance(server, dict):
        raise BundleError("invalid_server")
    entry = server.get("entry_point")
    if "/".join(path_parts(entry)) != entry or entry not in files:
        raise BundleError("missing_entry")
    config = server.get("mcp_config")
    if not isinstance(config, dict):
        raise BundleError("invalid_config")
    # We never expand shell commands, paths or user config. Only a fixed
    # Python stdio entry point is runnable in an explicitly configured sandbox.
    env = config.get("env", {})
    args = config.get("args", [])
    supported_env = {"PYTHONUNBUFFERED": "1", "PYTHONPATH": "${__dirname}/server/lib"}
    runnable = (server.get("type") == "python" and entry.endswith(".py")
                and config.get("command") in ("python", "python3")
                and args in [[entry], ["${__dirname}/" + entry]]
                and not d.get("user_config")
                and isinstance(env, dict)
                and all(supported_env.get(k) == v for k, v in env.items())
                and not set(config) - {"command", "args", "env"}
                and not any(p.endswith((".so", ".dll", ".dylib", ".exe", ".pyd")) for p in files))
    if d.get("compatibility", {}).get("platforms") and "linux" not in d["compatibility"]["platforms"]:
        runnable = False
    declared = d.get("tools", [])
    if not isinstance(declared, list) or len(declared) > 128:
        raise BundleError("invalid_tools")
    tool_names = []
    for tool in declared:
        if not isinstance(tool, dict):
            raise BundleError("invalid_tools")
        n = text(tool.get("name"), 100)
        if n in tool_names:
            raise BundleError("duplicate_tool")
        tool_names.append(n)
    return dict(name=name, version=version, displayName=display, description=description,
                author=author, entry=entry, manifestVersion=manifest_version,
                runnable=runnable, declaredTools=tool_names,
                reason=None if runnable else "unsupported_runtime_or_permissions",
                signature="unverified")


def inspect_bundle(data, *, extract=None):
    """Return metadata and optional extraction into a NEW private directory."""
    if not isinstance(data, bytes) or not 0 < len(data) <= MAX_BUNDLE:
        raise BundleError("invalid_bundle_size")
    try:
        with zipfile.ZipFile(io.BytesIO(data)) as archive:
            members = archive.infolist()
            if not 0 < len(members) <= MAX_ENTRIES:
                raise BundleError("entry_count")
            names, files, total = set(), {}, 0
            directories = set()
            for row in members:
                path = "/".join(path_parts(row.orig_filename))
                if row.orig_filename != row.filename or path.casefold() in names:
                    raise BundleError("duplicate_path")
                names.add(path.casefold())
                mode = (row.external_attr >> 16) & 0xffff
                kind = stat.S_IFMT(mode)
                if (row.flag_bits & 1 or row.compress_type not in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED)
                        or kind not in (0, stat.S_IFREG, stat.S_IFDIR)
                        or (row.is_dir() and kind == stat.S_IFREG)
                        or (not row.is_dir() and kind == stat.S_IFDIR)):
                    raise BundleError("unsafe_archive_member")
                if row.is_dir():
                    directories.add(path.casefold())
                    continue
                total += row.file_size
                if row.file_size > MAX_ENTRY or total > MAX_UNPACKED:
                    raise BundleError("expanded_limit")
                files[path] = row
            # A file cannot also be an ancestor, even across case variants.
            folded = {path.casefold() for path in files}
            for path in names:
                if any("/".join(path.split("/")[:i]) in folded for i in range(1, len(path.split("/")))):
                    raise BundleError("path_collision")
            if "manifest.json" not in files:
                raise BundleError("missing_manifest")
            meta = _manifest(archive.read(files["manifest.json"]), files)
            dest = Path(extract) if extract is not None else None
            if dest is not None and any(dest.iterdir()):
                raise BundleError("nonempty_extract")
            for path, row in files.items():
                # Read to verify CRC, size and decompression before reporting valid.
                with archive.open(row) as source:
                    content = source.read(MAX_ENTRY + 1)
                if len(content) != row.file_size:
                    raise BundleError("size_mismatch")
                if dest is not None:
                    target = dest.joinpath(*path.split("/"))
                    target.parent.mkdir(parents=True, exist_ok=True)
                    with target.open("xb") as f:
                        f.write(content)
            return dict(meta, sha256=hashlib.sha256(data).hexdigest(), bytes=len(data),
                        expandedBytes=total)
    except (OSError, RuntimeError, TypeError, AttributeError, UnicodeError, KeyError,
            RecursionError, zipfile.BadZipFile, NotImplementedError, OverflowError, ValueError) as exc:
        if isinstance(exc, BundleError):
            raise
        raise BundleError("invalid_archive") from None

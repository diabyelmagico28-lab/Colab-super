"""Private, digest-bound MCP extension manager. No install ever enables code."""
import asyncio
import base64
import hashlib
import json
import itertools
import os
import re
import secrets
import sqlite3
import stat
import tempfile
import time
from pathlib import Path

from .plugin_bundle import BundleError, MAX_BUNDLE, inspect_bundle, text
from .plugin_remote import PluginError, public_url
from .plugin_runtime import execute, sandbox_root
from .plugin_schema import validate_arguments
from . import plugin_registry

TTL = 600
MAX_OWNER_BYTES = 32 * 1024 * 1024
MAX_CHUNK = 32 * 1024
MAX_PLUGINS = 32
MAX_SERVER_BYTES = 128 * 1024 * 1024
HTTP_EXECUTION = 24


class PluginStore:
    def __init__(self, host, epoch, database=":memory:", *, runner=execute):
        self.host, self.epoch = host, epoch
        self.runner = runner
        self.import_root = None
        path = ":memory:"
        if str(database) != ":memory:":
            path = Path(database).with_name(Path(database).name + ".extensions.sqlite3")
            fd = os.open(path, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
            os.close(fd)
            self.import_root = path.with_suffix(".imports")
        self.db = sqlite3.connect(path)
        self.db.execute("""CREATE TABLE IF NOT EXISTS extension(
            owner TEXT NOT NULL, id TEXT NOT NULL, meta TEXT NOT NULL, content BLOB,
            PRIMARY KEY(owner,id))""")
        self.db.execute("""CREATE TABLE IF NOT EXISTS extension_receipt(
            owner TEXT NOT NULL, fingerprint TEXT NOT NULL, receipt TEXT NOT NULL,
            state TEXT NOT NULL, PRIMARY KEY(owner,fingerprint))""")
        self.db.commit()
        self.pending = {}
        self.busy = set()
        self.catalog_busy = set()

    def close(self):
        self.pending.clear()
        self.db.close()

    def namespace(self, key):
        if not isinstance(key, str) or not re.fullmatch(r"[0-9a-f]{64}", key):
            raise PluginError("profile_key_required")
        return hashlib.sha256(("extensions|" + self.host + "|" + key).encode()).hexdigest()

    def _get(self, owner, key, *, verify=True):
        if not isinstance(key, str) or not re.fullmatch(r"[0-9a-f]{32}", key):
            raise PluginError("invalid_id")
        row = self.db.execute("SELECT meta,content FROM extension WHERE owner=? AND id=?",
                              (owner, key)).fetchone()
        if row is None:
            raise PluginError("extension_not_found")
        meta, content = json.loads(row[0]), row[1]
        if not isinstance(meta,dict) or not isinstance(meta.get("origin"),str):
            raise PluginError("invalid_extension_record")
        if not verify:
            return meta, content
        if meta.get("kind") == "bundle":
            if not isinstance(content,bytes) or len(content)>MAX_BUNDLE or hashlib.sha256(content).hexdigest() != meta.get("sha256"):
                raise PluginError("bundle_checksum_mismatch")
        elif meta.get("kind") == "remote":
            if hashlib.sha256(public_url(meta.get("url")).encode()).hexdigest() != meta.get("sha256"):
                raise PluginError("remote_digest_mismatch")
        else:
            raise PluginError("invalid_extension_record")
        return meta, content

    @staticmethod
    def _identity(row, data):
        if (data.get("expectedDigest") != row["sha256"]
                or data.get("expectedRevision") != row["revision"]):
            raise PluginError("extension_revision_changed")

    def _receipt(self, owner, fingerprint):
        row = self.db.execute("SELECT receipt,state FROM extension_receipt WHERE owner=? AND fingerprint=?",
                              (owner,fingerprint)).fetchone()
        if row is None:
            return None
        return {"id":row[0], "state":"unknown" if row[1]=="pending" else row[1]}

    def _record(self, owner, fingerprint, receipt, state):
        with self.db:
            self.db.execute("INSERT OR REPLACE INTO extension_receipt VALUES(?,?,?,?)",
                            (owner,fingerprint,receipt,state))

    def _list(self, owner):
        return [json.loads(row[0]) for row in self.db.execute(
            "SELECT meta FROM extension WHERE owner=? ORDER BY id", (owner,))]

    def _save(self, owner, row, data):
        with self.db:
            self.db.execute("INSERT OR REPLACE INTO extension VALUES(?,?,?,?)",
                            (owner, row["id"], json.dumps(row, ensure_ascii=False), data))

    def _prune(self):
        now = time.monotonic()
        self.pending = {key: val for key, val in self.pending.items() if val["expires"] > now}

    def _new(self, owner, kind, **fields):
        if len(self.pending) >= 16 or sum(x["owner"] == owner for x in self.pending.values()) >= 4:
            raise PluginError("too_many_pending_requests")
        key = secrets.token_hex(16)
        self.pending[key] = dict(owner=owner, kind=kind, expires=time.monotonic() + TTL, **fields)
        return key

    def _pending(self, owner, key, kind, *, consume=False):
        if not isinstance(key, str):
            raise PluginError("invalid_ticket")
        row = self.pending.get(key)
        if row is None or (row["owner"], row["kind"]) != (owner, kind):
            raise PluginError("invalid_or_expired_ticket")
        if consume:
            del self.pending[key]
        return row

    @staticmethod
    def _lineage(origin):
        # Stable registry publisher/server across releases; local phone/server,
        # factory, and registry provenance cannot silently replace one another.
        if not isinstance(origin,str):
            raise PluginError("invalid_extension_record")
        if origin.startswith("registry:"):
            return origin.rsplit("@",1)[0]
        return "manual" if origin in ("manual","server") else origin

    def _preview_bundle(self, owner, data, origin="manual", expected=None):
        meta = inspect_bundle(data)
        if expected is not None and not secrets.compare_digest(expected, meta["sha256"]):
            raise PluginError("bundle_checksum_mismatch")
        meta.update(kind="bundle", origin=origin, lineage=self._lineage(origin), permissions=["sandbox-no-network", "explicit-tool-call"])
        key = self._new(owner, "install", meta=meta, data=data)
        return {"preview": meta, "ticket": key}

    def _preview_remote(self, owner, name, url, origin="manual"):
        name, url = text(name, 128), public_url(url)
        digest = hashlib.sha256(url.encode()).hexdigest()
        meta = dict(kind="remote", name=name, displayName=name, url=url, origin=origin, lineage=self._lineage(origin),
                    sha256=digest, signature="unverified", permissions=[
                        "public-https", "explicit-tool-call", "send-approved-arguments"],
                    runnable=True, reason=None)
        key = self._new(owner, "install", meta=meta, data=None)
        return {"preview": meta, "ticket": key}

    def _install(self, owner, ticket, approval, replace=None, expected=None):
        pending = self._pending(owner, ticket, "install")
        meta = pending["meta"]
        if approval != meta["sha256"]:
            raise PluginError("approval_required")
        others = self._list(owner)
        old = None
        if replace is not None:
            old, _ = self._get(owner, replace)
            self._identity(old, expected or {})
            if old.get("lineage",self._lineage(old["origin"])) != meta["lineage"]:
                raise PluginError("origin_conflict")
            if (old["kind"] != meta["kind"] or old["name"] != meta["name"]
                    or (owner, replace) in self.busy):
                raise PluginError("update_conflict")
        if any(r["name"] == meta["name"] and r["kind"] == meta["kind"]
               and r["id"] != replace for r in others):
            raise PluginError("extension_already_installed")
        total_count, total_bytes = self.db.execute(
            "SELECT COUNT(*), COALESCE(SUM(LENGTH(content)),0) FROM extension").fetchone()
        if total_count >= 512 and old is None:
            raise PluginError("server_plugin_limit")
        if total_bytes - (old or {}).get("bytes", 0) + meta.get("bytes", 0) > MAX_SERVER_BYTES:
            raise PluginError("server_storage_limit")
        if len(others) >= MAX_PLUGINS and old is None:
            raise PluginError("plugin_limit")
        current_bytes = sum(r.get("bytes", 0) for r in others if r["id"] != replace)
        if current_bytes + meta.get("bytes", 0) > MAX_OWNER_BYTES:
            raise PluginError("plugin_storage_limit")
        row = dict(meta, id=replace or secrets.token_hex(16), enabled=False,
                   tools=[], allowedTools=[], revision=secrets.token_hex(16))
        # Atomic replacement; an invalid update never deletes the prior package.
        self._save(owner, row, pending["data"])
        self._pending(owner, ticket, "install", consume=True)
        return {"extension": row}

    def _import_dir(self, owner):
        if self.import_root is None:
            raise PluginError("server_import_unavailable")
        self.import_root.mkdir(mode=0o700, exist_ok=True)
        if self.import_root.is_symlink():
            raise PluginError("server_import_unavailable")
        folder = self.import_root / owner
        folder.mkdir(mode=0o700, exist_ok=True)
        if folder.is_symlink():
            raise PluginError("server_import_unavailable")
        return folder

    async def handle(self, data):
        self._prune()
        if data.get("epoch") != self.epoch:
            raise PluginError("runtime_changed")
        owner = self.namespace(data.get("profileKey"))
        action = data.get("action")
        if action == "list":
            return {"extensions": self._list(owner), "sandboxConfigured": sandbox_root() is not None,
                    "maxBundleBytes": MAX_BUNDLE, "serverImport": self.import_root is not None}
        if action in ("registry_search", "registry_preview"):
            if owner in self.catalog_busy or len(self.catalog_busy) >= 2:
                raise PluginError("server_busy")
            self.catalog_busy.add(owner)
            try:
                if action == "registry_search":
                    cursor = None
                    if data.get("catalog") is not None:
                        prior = self._pending(owner, data.get("catalog"), "catalog")
                        cursor = prior["next"]
                        if not cursor or prior["query"] != data.get("query"):
                            raise PluginError("invalid_catalog_cursor")
                    query = data.get("query")
                    rows, next_cursor = await plugin_registry.search(query, cursor)
                    # Only the latest catalog ticket per owner is valid.
                    self.pending = {k:v for k,v in self.pending.items()
                                    if not (v["owner"] == owner and v["kind"] == "catalog")}
                    ticket = self._new(owner, "catalog", rows=rows, query=query, next=next_cursor)
                    return {"catalog":ticket, "results":rows, "hasMore":bool(next_cursor)}
                catalog = self._pending(owner, data.get("catalog"), "catalog")
                index, option = data.get("index"), data.get("option")
                if (type(index) is not int or type(option) is not int
                        or not 0 <= index < len(catalog["rows"])):
                    raise PluginError("invalid_catalog_selection")
                item = catalog["rows"][index]
                if not 0 <= option < len(item["options"]):
                    raise PluginError("unsupported_catalog_option")
                candidate = item["options"][option]
                origin = "registry:" + item["name"] + "@" + item["version"]
                if candidate["kind"] == "remote":
                    return self._preview_remote(owner, item["name"], candidate["url"], origin=origin)
                content = await plugin_registry.download(candidate)
                return self._preview_bundle(owner, content, origin, candidate["sha256"])
            finally:
                self.catalog_busy.discard(owner)
        if action == "factory_preview":
            content = plugin_registry.make_template(data.get("name"), data.get("version"), data.get("tool"))
            return self._preview_bundle(owner, content, "factory")
        if action == "server_files":
            folder = self._import_dir(owner)
            files = []
            for file in itertools.islice(folder.iterdir(), 1000):
                if len(files) >= 100:
                    break
                if re.fullmatch(r"[A-Za-z0-9_.-]{1,120}\.mcpb", file.name):
                    if file.is_file() and not file.is_symlink():
                        size = file.stat(follow_symlinks=False).st_size
                        if 0 < size <= MAX_BUNDLE:
                            files.append({"name": file.name, "bytes": size})
            return {"files": sorted(files, key=lambda r:r["name"]), "folder": str(folder)}
        if action == "server_preview":
            name = data.get("name")
            if not isinstance(name, str) or not re.fullmatch(r"[A-Za-z0-9_.-]{1,120}\.mcpb", name):
                raise PluginError("invalid_bundle_filename")
            fd = os.open(self._import_dir(owner) / name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
            with os.fdopen(fd, "rb") as f:
                if not stat.S_ISREG(os.fstat(f.fileno()).st_mode):
                    raise PluginError("invalid_bundle_file")
                return self._preview_bundle(owner, f.read(MAX_BUNDLE + 1), "server")
        if action == "upload_begin":
            size = data.get("bytes")
            digest = data.get("sha256")
            if (type(size) is not int or not 0 < size <= MAX_BUNDLE
                    or not isinstance(digest, str) or not re.fullmatch(r"[0-9a-f]{64}", digest)):
                raise PluginError("invalid_upload")
            return {"upload": self._new(owner, "upload", size=size, sha256=digest, content=bytearray())}
        if action in ("upload_chunk", "upload_finish", "upload_cancel"):
            key = data.get("upload")
            pending = self._pending(owner, key, "upload", consume=action == "upload_cancel")
            if action == "upload_cancel":
                return {"cancelled": True}
            content = pending["content"]
            if action == "upload_finish":
                if (len(content) != pending["size"]
                        or hashlib.sha256(content).hexdigest() != pending["sha256"]):
                    raise PluginError("upload_incomplete_or_mismatch")
                self._pending(owner, key, "upload", consume=True)
                return self._preview_bundle(owner, bytes(content), expected=pending["sha256"])
            try:
                chunk = base64.b64decode(data.get("content", ""), validate=True)
            except (ValueError, TypeError):
                raise PluginError("invalid_chunk") from None
            offset = data.get("offset")
            if (type(offset) is not int or not chunk or len(chunk) > MAX_CHUNK
                    or not 0 <= offset <= len(content) or offset + len(chunk) > pending["size"]):
                raise PluginError("invalid_chunk")
            # A lost response may be retried without duplicating the bytes.
            if offset < len(content):
                if content[offset:offset+len(chunk)] != chunk:
                    raise PluginError("chunk_conflict")
            else:
                content.extend(chunk)
            return {"received": len(content)}
        if action == "preview_remote":
            return self._preview_remote(owner, data.get("name"), data.get("url"))
        if action == "install":
            return self._install(owner, data.get("ticket"), data.get("approval"), data.get("replace"), data)
        if action == "cancel_preview":
            self._pending(owner, data.get("ticket"), "install", consume=True)
            return {"cancelled": True}
        if action == "cancel_call":
            self._pending(owner, data.get("call"), "call", consume=True)
            return {"cancelled": True}
        row, bundle = self._get(owner, data.get("id"), verify=action not in ("disable","remove"))
        if action in ("enable","disable","remove","scopes","prepare_call","export_bundle"):
            self._identity(row, data)
        key = owner, row["id"]
        if key in self.busy:
            raise PluginError("extension_busy")
        if action == "export_bundle":
            if row["kind"] != "bundle" or not bundle or data.get("approval") != row["sha256"]:
                raise PluginError("approval_required")
            verified = inspect_bundle(bundle)
            if any(verified[k] != row.get(k) for k in ("name","version","sha256","entry")):
                raise PluginError("bundle_checksum_mismatch")
            folder = self._import_dir(owner)
            name = row["name"] + "-" + row["version"] + ".mcpb"
            if not re.fullmatch(r"[A-Za-z0-9_.-]{1,120}\.mcpb", name):
                # Version build metadata may include a plus. Use digest-based
                # filename independent of publisher-controlled path strings.
                name = row["sha256"][:24] + ".mcpb"
            with tempfile.NamedTemporaryFile(dir=folder,prefix=".export-",delete=False) as tmp:
                scratch = Path(tmp.name)
                try:
                    tmp.write(bundle)
                    tmp.flush()
                    os.fsync(tmp.fileno())
                    os.link(scratch, folder / name, follow_symlinks=False)
                except FileExistsError:
                    raise PluginError("export_already_exists") from None
                finally:
                    scratch.unlink(missing_ok=True)
            return {"name":name,"sha256":row["sha256"],"folder":str(folder)}
        if action == "remove":
            if data.get("approval") != row["sha256"]:
                raise PluginError("approval_required")
            with self.db:
                self.db.execute("DELETE FROM extension WHERE owner=? AND id=?", key)
            return {"removed": True}
        if action == "disable":
            row.update(enabled=False, allowedTools=[], revision=secrets.token_hex(16))
            self._save(owner, row, bundle)
            return {"extension": row}
        if action == "enable":
            if data.get("approval") != row["sha256"]:
                raise PluginError("approval_required")
            if not row["runnable"]:
                raise PluginError("unsupported_runtime_or_permissions")
            if len(self.busy) >= 2:
                raise PluginError("server_busy")
            row.update(enabled=False, allowedTools=[], tools=[], revision=secrets.token_hex(16))
            self._save(owner, row, bundle)
            self.busy.add(key)
            try:
                tools = await self.runner(row, bundle)
                if not any(t.get("supported",True) for t in tools):
                    raise PluginError("no_supported_tools")
                row.update(enabled=True, tools=tools)
                self._save(owner, row, bundle)
                return {"extension": row}
            finally:
                self.busy.discard(key)
        if not row["enabled"]:
            raise PluginError("extension_disabled")
        if action == "scopes":
            proposed = data.get("tools")
            if (data.get("approval") != row["sha256"] or not isinstance(proposed, list)
                    or not all(isinstance(n, str) for n in proposed)
                    or len(set(proposed)) != len(proposed)
                    or set(proposed) - {t["name"] for t in row["tools"] if t.get("supported", True)}):
                raise PluginError("invalid_approved_scopes")
            row["allowedTools"] = proposed
            row["revision"] = secrets.token_hex(16)
            self._save(owner, row, bundle)
            return {"extension": row}
        if action == "prepare_call":
            name, args = data.get("tool"), data.get("arguments")
            if name not in row["allowedTools"] or not isinstance(args, dict):
                raise PluginError("tool_permission_required")
            encoded = json.dumps(args, ensure_ascii=False, allow_nan=False, sort_keys=True).encode()
            if len(encoded) > 16384:
                raise PluginError("arguments_too_large")
            tool = next(t for t in row["tools"] if t["name"] == name)
            validate_arguments(args, tool["inputSchema"])
            fingerprint = hashlib.sha256(json.dumps([row["id"],row["sha256"],name,args],
                                                    ensure_ascii=False,sort_keys=True).encode()).hexdigest()
            prior = self._receipt(owner,fingerprint)
            if prior and data.get("repeatReceipt") != prior["id"]:
                return {"prior":prior, "destination":row.get("url","local isolated process"),
                        "digest":row["sha256"], "tool":name}
            if not prior and data.get("repeatReceipt") is not None:
                raise PluginError("call_approval_invalid")
            approval = hashlib.sha256(json.dumps([row["id"], row["sha256"], row["tools"], name, args],
                                                 ensure_ascii=False, sort_keys=True).encode()).hexdigest()
            ticket = self._new(owner, "call", id=row["id"], digest=row["sha256"],
                               tools=row["tools"], name=name, args=args, approval=approval, revision=row["revision"],
                               fingerprint=fingerprint, prior=prior["id"] if prior else None)
            return {"call": ticket, "approval": approval, "tool": name, "arguments": args,
                    "destination":row.get("url","local isolated process"), "digest":row["sha256"],
                    "revision":row["revision"]}
        if action == "call":
            call = self._pending(owner, data.get("call"), "call")
            if ((call["id"], call["digest"], call["tools"]) != (row["id"], row["sha256"], row["tools"])
                    or call["revision"] != row["revision"] or call["name"] not in row["allowedTools"]
                    or data.get("approval") != call["approval"]):
                raise PluginError("call_approval_invalid")
            if len(self.busy) >= 2:
                raise PluginError("server_busy")
            prior = self._receipt(owner,call["fingerprint"])
            if (prior["id"] if prior else None) != call["prior"]:
                raise PluginError("call_already_attempted")
            if not prior and (self.db.execute("SELECT COUNT(*) FROM extension_receipt").fetchone()[0] >= 4096
                    or self.db.execute("SELECT COUNT(*) FROM extension_receipt WHERE owner=?",(owner,)).fetchone()[0] >= 512):
                raise PluginError("receipt_limit")
            self._pending(owner, data.get("call"), "call", consume=True)
            receipt = secrets.token_hex(16)
            # Commit before dispatch. A process crash leaves durable pending
            # (reported unknown), never a silently repeatable operation.
            self._record(owner, call["fingerprint"], receipt, "pending")
            self.busy.add(key)
            try:
                result = await self.runner(row, bundle, expected=row["tools"],
                                           name=call["name"], arguments=call["args"])
                self._record(owner,call["fingerprint"],receipt,"completed")
                return {"result": result, "receipt":receipt}
            except PluginError as e:
                if str(e) == "tools_changed":
                    row.update(enabled=False, tools=[], allowedTools=[], revision=secrets.token_hex(16))
                    self._save(owner, row, bundle)
                    self._record(owner,call["fingerprint"],receipt,"blocked")
                    raise
                self._record(owner,call["fingerprint"],receipt,"unknown")
                raise PluginError("tool_outcome_unknown") from None
            except Exception:
                self._record(owner,call["fingerprint"],receipt,"unknown")
                raise PluginError("tool_outcome_unknown") from None
            finally:
                self.busy.discard(key)
        raise PluginError("unknown_action")

"""Resumable text snapshots, bound to a server epoch and client-generated ID."""
import asyncio
import hashlib
import json
import re
import time
import sqlite3
from collections import deque

from aiohttp import web

from .chat_stream import stream_text
from .pool import Channel

MAX_BYTES = 36000


def validate(data):
    if set(data) != {"epoch", "provider", "model", "messages"}:
        raise web.HTTPBadRequest()
    messages = data["messages"]
    if not isinstance(messages, list) or not 1 <= len(messages) <= 21 or len(messages) % 2 == 0:
        raise web.HTTPBadRequest()
    size = 0
    for i, m in enumerate(messages):
        if (not isinstance(m, dict) or set(m) != {"role", "content"}
                or m["role"] != ("assistant" if i % 2 else "user")
                or not isinstance(m["content"], str) or not m["content"].strip()):
            raise web.HTTPBadRequest()
        size += len(m["content"].encode())
    if size > MAX_BYTES:
        raise web.HTTPBadRequest()
    if not isinstance(data["provider"], str) or not isinstance(data["model"], str):
        raise web.HTTPBadRequest()


class Job(Channel):
    def __init__(self, key, fingerprint, notify=None):
        super().__init__(key)
        self.events = deque(maxlen=1)
        self.fingerprint = fingerprint
        self.text = ""
        self.task = None
        self.finished = None
        self.notify = notify
        self.emit("streaming")

    def read(self, cursor, reset=False):
        packet = super().read(cursor, reset)
        packet["fingerprint"] = self.fingerprint.hex() if self.fingerprint else None
        return packet

    def emit(self, status):
        if self.finished is not None:
            return
        if status != "streaming":
            self.finished = time.monotonic()
        self.publish({"status": status, "text": self.text})
        if self.notify is not None and status in ("done", "failed"):
            self.notify(status)


class ChatJobs:
    def __init__(self, pool, providers, locks, enabled, database=":memory:", notify=None):
        # A committed claim precedes generation. Only opaque identifiers survive
        # snapshot expiry. Never re-run an uncertain job after a process crash.
        self.db = sqlite3.connect(database, timeout=1)
        self.db.execute("CREATE TABLE IF NOT EXISTS claims (host TEXT, id TEXT, digest BLOB, PRIMARY KEY(host,id))")
        self.pool, self.providers, self.locks = pool, providers, locks
        self.enabled = enabled
        self.notify = notify
        self.jobs = {}

    def describe(self, provider):
        return dict(provider.state(), streaming=True,
                    generationEnabled=self.enabled or provider.kind in ("ollama","llama"),
                    maxInputBytes=MAX_BYTES)

    def prune(self):
        for key, job in list(self.jobs.items()):
            if job.finished is not None and time.monotonic() - job.finished > 900:
                del self.jobs[key]

    def claimed(self, key):
        return self.db.execute("SELECT 1 FROM claims WHERE host=? AND id=?",
                               (self.pool.host, key)).fetchone() is not None

    def claim(self, key, digest):
        try:
            with self.db:
                self.db.execute("INSERT INTO claims VALUES (?,?,?)", (self.pool.host, key, digest))
        except sqlite3.IntegrityError:
            raise web.HTTPGone()
        except sqlite3.Error:
            raise web.HTTPServiceUnavailable()

    async def close(self):
        tasks = [j.task for j in self.jobs.values() if j.task and not j.task.done()]
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
        self.db.close()

    def submit(self, key, data, client, stop=False):
        if not re.fullmatch(r"chat-[a-f0-9]{32}", key):
            raise web.HTTPBadRequest()
        if data.get("epoch") != self.pool.epoch:
            raise web.HTTPConflict()
        self.prune()
        old = self.jobs.get(key)
        if not old and len(self.jobs) >= 256:
            raise web.HTTPTooManyRequests(headers={"Retry-After": "15"})
        if stop:
            # Cancellation can arrive before a delayed original POST.
            if old is None:
                self.claim(key, None)
            job = old or Job(key, None, self.notify)
            self.jobs[key] = job
            if job.finished is None:
                job.emit("stopped")
                if job.task:
                    job.task.cancel()
            return job
        validate(data)
        # Fixed property order and compact UTF-8 match the mobile checkpoint.
        canonical = dict(provider=data["provider"], model=data["model"],
                         messages=[dict(role=m["role"], content=m["content"]) for m in data["messages"]])
        digest = hashlib.sha256(json.dumps(canonical, ensure_ascii=False, separators=(",", ":")).encode()).digest()
        if old:
            if old.fingerprint not in (None, digest):
                raise web.HTTPConflict()
            return old
        provider = self.providers.get(data["provider"])
        if not provider or not provider.verified or provider.model != data["model"]:
            raise web.HTTPConflict()
        if not self.describe(provider)["generationEnabled"]:
            raise web.HTTPForbidden()
        self.claim(key, digest)
        job = self.jobs[key] = Job(key, digest, self.notify)
        job.task = asyncio.create_task(self.run(job, provider, client, data["messages"]))
        return job

    async def run(self, job, provider, client, messages):
        lease = None
        try:
            lock = self.locks[provider.kind]
            if lock.locked():
                job.emit("busy")
                return
            async with lock:
                if not provider.verified:
                    job.emit("failed")
                    return
                if provider.kind == "ollama" and self.pool.cards:
                    # Ollama chooses placement itself. Guard all reported devices.
                    try:
                        lease = self.pool.acquire(list(self.pool.cards), duration=200)
                    except RuntimeError:
                        job.emit("busy")
                        return
                last = 0
                async with asyncio.timeout(185):
                    async for text in stream_text(provider, client, messages):
                        if not provider.verified or (lease and lease not in self.pool.claims):
                            raise RuntimeError("device lost")
                        if len(job.text) + len(text) > 64000:
                            raise ValueError("output limit")
                        job.text += text
                        now = time.monotonic()
                        if now - last >= 0.05:
                            job.emit("streaming")
                            last = now
                job.emit("done" if job.text.strip() else "failed")
        except asyncio.CancelledError:
            job.emit("stopped")
            raise
        except Exception:
            # Never pass upstream credentials, request bodies or errors to clients.
            job.emit("failed")
        finally:
            if lease:
                self.pool.release(lease)
            self.pool.publish(provider.kind, self.describe(provider))

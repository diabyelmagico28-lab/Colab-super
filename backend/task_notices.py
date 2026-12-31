"""Optional bounded ntfy event delivery: opt-in server config, generic messages only."""
import asyncio
import contextlib
import os
import re
from urllib.parse import urlsplit

from aiohttp import ClientTimeout

MESSAGES = {
    "done": "A Colab Super task completed.",
    "failed": "A Colab Super task failed.",
    "review": "A Colab Super task is ready for review.",
}


def configured_url(url, token):
    try:
        parsed = urlsplit(url)
        # No credentials, query, fragment or multi-segment manipulation.
        if (parsed.scheme != "https" or not parsed.hostname or parsed.username or parsed.password
                or parsed.query or parsed.fragment or parsed.port not in (None, 443)
                or not re.fullmatch(r"/[A-Za-z0-9_-]{24,128}", parsed.path)
                or not token or not re.fullmatch(r"[A-Za-z0-9._~+-]{12,512}", token)):
            return None
        return url
    except (ValueError, TypeError):
        return None


class TaskPublisher:
    """Never delay a model or retry delivery indefinitely. Disabled by default."""
    def __init__(self, env=None):
        env = os.environ if env is None else env
        self.token = env.get("COLAB_NTFY_TOKEN", "")
        self.url = configured_url(env.get("COLAB_NTFY_URL", ""), self.token)
        self.enabled = env.get("COLAB_NTFY_ENABLED") == "1" and self.url is not None
        self.queue = asyncio.Queue(maxsize=32)
        self.task = None
        self.failed = 0
        self.delivered = 0
        self.dropped = 0

    def start(self, client):
        if self.enabled and self.task is None:
            self.task = asyncio.create_task(self._work(client))

    def enqueue(self, status):
        if not self.enabled or self.task is None or status not in MESSAGES:
            return
        try:
            self.queue.put_nowait(status)
        except asyncio.QueueFull:
            self.dropped += 1

    async def _work(self, client):
        while True:
            status = await self.queue.get()
            try:
                async with client.post(self.url, data=MESSAGES[status].encode(),
                        headers={"Authorization": "Bearer " + self.token, "Content-Type": "text/plain"},
                        timeout=ClientTimeout(total=8), allow_redirects=False) as response:
                    if 200 <= response.status < 300:
                        self.delivered += 1
                    else:
                        self.failed += 1
            except Exception:
                self.failed += 1
            finally:
                self.queue.task_done()

    async def close(self):
        if self.task is not None:
            self.task.cancel()
            with contextlib.suppress(asyncio.CancelledError):
                await self.task
            self.task = None
        while not self.queue.empty():
            self.queue.get_nowait()
            self.queue.task_done()

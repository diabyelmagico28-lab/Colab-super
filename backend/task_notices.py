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
    """Bounded, opt-in delivery; expose ONLY typed, non-secret diagnostics."""
    def __init__(self, env=None):
        env = os.environ if env is None else env
        flag = env.get("COLAB_NTFY_ENABLED", "0")
        self.token = env.get("COLAB_NTFY_TOKEN", "")
        self.url = configured_url(env.get("COLAB_NTFY_URL", ""), self.token)
        self.enabled = flag == "1" and self.url is not None
        self.queue = asyncio.Queue(maxsize=32)
        self.task = None
        self.failed = self.delivered = self.dropped = self.revision = 0
        self.state = ("unavailable" if self.enabled else
                      "disabled" if flag in ("0", "") else "invalid_config")
        self.last_error = "invalid_config" if self.state == "invalid_config" else None

    def snapshot(self):
        # No topic, URL, token, response body, prompt, exception or job ID.
        return dict(state=self.state, lastError=self.last_error, revision=self.revision,
                    delivered=self.delivered, failed=self.failed, dropped=self.dropped)

    def _record(self, state, error=None, *, delivered=0, failed=0, dropped=0):
        self.delivered += delivered
        self.failed += failed
        self.dropped += dropped
        self.state, self.last_error = state, error
        self.revision += 1

    def start(self, client):
        if self.enabled and self.task is None:
            self.task = asyncio.create_task(self._work(client))
            self._record("ready")

    def enqueue(self, status):
        if not self.enabled or status not in MESSAGES:
            return
        if self.task is None or self.task.done():
            self._record("unavailable", "unavailable", dropped=1)
            return
        try:
            self.queue.put_nowait(status)
        except asyncio.QueueFull:
            self._record("queue_full", "queue_full", dropped=1)

    async def _work(self, client):
        while True:
            status = await self.queue.get()
            try:
                async with client.post(self.url, data=MESSAGES[status].encode(),
                        headers={"Authorization": "Bearer " + self.token, "Content-Type": "text/plain"},
                        timeout=ClientTimeout(total=8), allow_redirects=False) as response:
                    code = response.status
                    if 200 <= code < 300:
                        self._record("delivered", delivered=1)
                    else:
                        error = ("auth" if code in (401, 403) else
                                 "rate_limited" if code == 429 else
                                 "redirect" if 300 <= code < 400 else "remote")
                        self._record("delivery_failed", error, failed=1)
            except asyncio.CancelledError:
                self._record("unavailable", "unavailable", dropped=1)
                raise
            except TimeoutError:
                self._record("delivery_failed", "timeout", failed=1)
            except Exception:
                self._record("delivery_failed", "network", failed=1)
            finally:
                self.queue.task_done()

    async def close(self):
        if self.task is not None:
            self.task.cancel()
            with contextlib.suppress(asyncio.CancelledError):
                await self.task
            self.task = None
        remaining = 0
        while not self.queue.empty():
            self.queue.get_nowait()
            self.queue.task_done()
            remaining += 1
        if self.enabled and (remaining or self.state != "unavailable"):
            self._record("unavailable", "unavailable", dropped=remaining)

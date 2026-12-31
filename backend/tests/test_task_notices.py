import asyncio
import unittest
from backend.task_notices import TaskPublisher, configured_url
from backend.chat_jobs import Job

class DummyResponse:
    status = 200
    async def __aenter__(self): return self
    async def __aexit__(self, *_): return False

class Client:
    def __init__(self): self.calls = []
    def post(self, url, **kwargs):
        self.calls.append((url, kwargs))
        return DummyResponse()

class Notices(unittest.IsolatedAsyncioTestCase):
    def env(self):
        return {"COLAB_NTFY_ENABLED": "1", "COLAB_NTFY_URL": "https://notify.example.invalid/" + "x"*32,
                "COLAB_NTFY_TOKEN": "fake-test-token-placeholder"}

    async def test_default_disabled_and_reject_bad_config(self):
        client = Client(); publisher = TaskPublisher({}); publisher.start(client)
        publisher.enqueue("done"); self.assertEqual(client.calls, [])
        self.assertIsNone(configured_url("http://notify.example.invalid/"+"x"*32, "test-placeholder-token"))
        self.assertIsNone(configured_url("https://notify.example.invalid/"+"x"*32+"?secret=x", "test-placeholder-token"))
        self.assertIsNone(configured_url("https://notify.example.invalid/short", "test-placeholder-token"))
        await publisher.close()

    async def test_generic_no_content_and_only_once_per_job(self):
        client = Client(); publisher = TaskPublisher(self.env()); publisher.start(client)
        job = Job("private-job", None, publisher.enqueue); job.text = "private content"
        job.emit("streaming"); job.emit("done"); job.emit("done")
        await asyncio.wait_for(publisher.queue.join(), 1)
        self.assertEqual(len(client.calls), 1)
        _, values = client.calls[0]; self.assertEqual(values["data"], b"A Colab Super task completed.")
        self.assertFalse(values["allow_redirects"]); self.assertEqual(publisher.delivered, 1)
        await publisher.close()

    async def test_bounded_queue(self):
        client = Client(); publisher = TaskPublisher(self.env()); publisher.start(client)
        for _ in range(40): publisher.enqueue("failed")
        self.assertEqual(publisher.queue.qsize(),32); self.assertEqual(publisher.dropped,8)
        await publisher.close(); self.assertEqual(publisher.queue.qsize(),0)

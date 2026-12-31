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

    async def test_status_scoped_codes_and_monotone_counts(self):
        class Response(DummyResponse):
            def __init__(self, status): self.status = status
        class SequenceClient:
            def __init__(self): self.codes = iter((403, 429, 503, 302, 200))
            def post(self, url, **kwargs): return Response(next(self.codes))
        publisher = TaskPublisher(self.env())
        client = SequenceClient()
        publisher.start(client)
        last = publisher.snapshot()["revision"]
        for expected in ("auth", "rate_limited", "remote", "redirect", None):
            publisher.enqueue("done")
            await asyncio.wait_for(publisher.queue.join(), 1)
            state = publisher.snapshot()
            self.assertEqual(state["lastError"], expected)
            self.assertGreater(state["revision"], last)
            last = state["revision"]
            self.assertNotIn("fake-test-token-placeholder", str(state))
        self.assertEqual(publisher.snapshot()["state"], "delivered")
        self.assertEqual((publisher.failed,publisher.delivered),(4,1))
        await publisher.close()

    async def test_invalid_config_vs_disabled_and_queue_drop(self):
        self.assertEqual(TaskPublisher({}).snapshot()["state"],"disabled")
        for env in ({"COLAB_NTFY_ENABLED":"1"}, {"COLAB_NTFY_ENABLED":"invalid"}):
            self.assertEqual(TaskPublisher(env).snapshot()["state"],"invalid_config")
        publisher = TaskPublisher(self.env())
        publisher.start(Client())
        for _ in range(35): publisher.enqueue("done")
        self.assertEqual(publisher.snapshot()["state"],"queue_full")
        self.assertEqual(publisher.snapshot()["dropped"],3)
        await publisher.close()
        self.assertEqual(publisher.snapshot()["dropped"],35)
        self.assertEqual(publisher.snapshot()["state"],"unavailable")

    async def test_timeout_and_connection_failure_do_not_leak_error(self):
        class ErrorClient:
            def __init__(self): self.errors=iter((TimeoutError("private-url"),OSError("secret-token")))
            def post(self,*args,**kwargs): raise next(self.errors)
        publisher=TaskPublisher(self.env())
        publisher.start(ErrorClient())
        for code in ("timeout","network"):
            publisher.enqueue("failed")
            await asyncio.wait_for(publisher.queue.join(),1)
            data=publisher.snapshot()
            self.assertEqual(data["lastError"],code)
            self.assertNotIn("private-url",str(data))
            self.assertNotIn("secret-token",str(data))
        self.assertEqual(publisher.failed,2)
        await publisher.close()

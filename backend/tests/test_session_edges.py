import unittest
from unittest.mock import AsyncMock, patch
from aiohttp import web
from backend.tests import test_account74 as fixture


class SessionEdges(unittest.IsolatedAsyncioTestCase):
    asyncSetUp = fixture.Account.asyncSetUp
    call = fixture.Account.call

    async def test_invalid_ttl_never_installs_access(self):
        for ttl in (True, 0, -1, 1.5, "bad"):
            with self.subTest(ttl=ttl):
                result = await self.f.handle(dict(self.meta, op="githubDevice"), None)
                self.handle = result["handle"]
                session = self.f.accounts.sessions[self.handle]
                session.next = 0
                data = dict(token_type="bearer", access_token="fixture", expires_in=ttl)
                with patch("backend.github_account.exchange", AsyncMock(return_value=data)):
                    with self.assertRaises(web.HTTPConflict):
                        await self.call("poll")
                    self.assertIsNone(session.access)

    async def test_epoch_rotates_during_device(self):
        async def rotate(*args):
            self.a.jobs.pool.epoch = "changed"
            return await self.cloud.oauth(*args)
        with patch("backend.github_account.exchange", rotate):
            with self.assertRaises(web.HTTPConflict):
                await self.f.handle(dict(self.meta, op="githubDevice"), None)
        self.assertFalse(self.f.accounts.sessions)

    async def test_epoch_rotates_during_poll(self):
        reply = await self.f.handle(dict(self.meta, op="githubDevice"), None)
        self.handle = reply["handle"]
        session = self.f.accounts.sessions[self.handle]
        session.next = 0

        async def rotate(*args):
            self.a.jobs.pool.epoch = "changed"
            return await self.cloud.oauth(*args)
        with patch("backend.github_account.exchange", rotate):
            with self.assertRaises(web.HTTPConflict):
                await self.call("poll")
        self.assertIsNone(session.access)

    async def test_stale_logic_result(self):
        from backend.logic_repair import repair

        def rotate(*args):
            result = repair(*args)
            self.a.jobs.pool.epoch = "changed"
            return result

        with patch("backend.factory.repair", rotate), self.assertRaises(web.HTTPConflict):
            await self.f.handle(dict(self.meta, op="githubLogic", source="def f(n):\n return n > 1",
                                     examples=[[0, False], [1, True], [2, True]]), None)

    async def test_epoch_rotates_during_identity(self):
        async def rotate(*args):
            self.a.jobs.pool.epoch = "changed"
            return dict(id=5, login="tester")
        with patch.object(self.s, "get", rotate), self.assertRaises(web.HTTPConflict):
            await self.call("poll")
        self.assertIsNone(self.s.access)

    async def test_bad_device_timing(self):
        reply = await self.cloud.oauth(None, "/login/device/code", {})
        for field, value in (("interval", True), ("expires_in", 1.5), ("device_code", "")):
            with self.subTest(field=field), patch("backend.github_account.exchange",
                    AsyncMock(return_value=dict(reply, **{field: value}))), self.assertRaises(web.HTTPConflict):
                await self.f.handle(dict(self.meta, op="githubDevice"), None)

    select = fixture.Account.select
    stage = fixture.Account.stage

    async def test_rotation_after_approval_blocks_write(self):
        await self.select()
        await self.stage("two.py", "x=3")
        plan = await self.call("preview")
        delivery = self.s.workspace.delivery
        original = delivery.check_head

        async def rotate(client):
            await original(client)
            self.a.jobs.pool.epoch = "changed"

        with patch.object(delivery, "check_head", rotate):
            with self.assertRaises(web.HTTPConflict):
                await self.call("send", **{k: plan[k] for k in ("request", "push", "build")})
        self.assertEqual(self.cloud.calls, [])
        self.assertIsNone(self.s.access)

    async def test_rotation_during_workspace_read(self):
        await self.select()
        original = self.s.workspace.call

        async def rotate(*args):
            response = await original(*args)
            self.a.jobs.pool.epoch = "changed"
            return response

        with patch.object(self.s.workspace, "call", rotate), self.assertRaises(web.HTTPConflict):
            await self.call("open", path="two.py")
        self.assertIsNone(self.s.access)

    async def test_provider_slow_down_interval_is_respected(self):
        result = await self.f.handle(dict(self.meta, op="githubDevice"), None)
        self.handle = result["handle"]
        session = self.f.accounts.sessions[self.handle]
        session.next = 0
        with patch("backend.github_account.exchange", AsyncMock(
                return_value=dict(error="slow_down", interval=25))) as exchange:
            self.assertGreaterEqual((await self.call("poll"))["wait"], 25)
            await self.call("poll")
            exchange.assert_awaited_once()

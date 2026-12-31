import unittest
from unittest.mock import AsyncMock, patch
from pathlib import Path
from aiohttp import web
from backend.tests import test_account74 as accounts
from backend.tests.test_release import FakeGitHub
from backend.logic_repair import repair
from backend.github_installation import Installation


class Logic(unittest.TestCase):
    def test_repair_two_faults_without_executing_source(self):
        text = "def fare(age, count):\n    cost = count + 5\n    if age > 18:\n        return cost\n    return 0\n"
        r = repair(text, [[12, 1, 0], [17, 2, 0], [18, 3, 15], [19, 4, 20], [24, 2, 10]])
        self.assertEqual(r["source"], text.replace("+", "*").replace("> ", ">= "))
        self.assertEqual((r["before"], r["after"]), (3, 0))

    def test_dart_guard_and_cost_repair(self):
        code = "int fare(int age, int count) { if (age > 18) return count + 5; return 0; }"
        result = repair(code, [[10, 1, 0], [17, 3, 0], [18, 2, 10], [25, 3, 15], [50, 7, 35]])
        self.assertEqual(result["source"], code.replace("> 18", ">= 18").replace("+ 5", "* 5"))
        self.assertEqual(result["edits"], 2)

    def test_short_circuit_protects_zero(self):
        from backend.logic_repair import interpret
        import ast

        expr = ast.parse("x != 0 and 20 // x > 1", mode="eval").body
        self.assertIs(interpret(expr, {"x": 0}), False)

    def test_no_python_execution_even_unreachable(self):
        with self.assertRaises(web.HTTPUnprocessableEntity):
            repair(
                "def f(x):\n if x < 0: return __import__('os')\n return x > 1",
                [[0, False], [1, True], [2, True]],
            )


class Cycle(unittest.IsolatedAsyncioTestCase):
    asyncSetUp = accounts.Account.asyncSetUp
    call = accounts.Account.call
    select = accounts.Account.select
    stage = accounts.Account.stage

    async def test_no_failed_job_is_diagnosed_from_another_request(self):
        await self.select()
        with self.assertRaises(web.HTTPConflict):
            await self.call("diagnose", request="b" * 32)

    async def test_failed_push_repair_preview_and_retest(self):
        self.cloud.files[".github/workflows/build-ipa.yml"] = Path(
            ".github/workflows/build-ipa.yml"
        ).read_text()
        await self.select()
        await self.stage("limit.py", "if True\n    pass\n")
        fake = FakeGitHub(self.cloud.sha)
        failing = True

        async def provider(instance, client, path, *args, **kw):
            r = await fake.request(client, path, *args, **kw)
            if not failing and path == "/graphql":
                fake.head = "e" * 40
                r["data"]["createCommitOnBranch"]["commit"]["oid"] = fake.head
            if failing and path.endswith("/runs/42"):
                r["conclusion"] = "failure"
            if failing and path.endswith("/jobs"):
                r["jobs"][0]["conclusion"] = "failure"
            return r

        with patch.object(Installation, "request", provider):
            plan = await self.call("preview")
            g = {k: plan[k] for k in ("request", "push", "build")}
            await self.call("send", **g)
            self.cloud.files["limit.py"] = "if True\n    pass\n"
            self.cloud.sha = fake.head
            self.key = (await self.call("refresh"))["workspace"]
            status = await self.call("status", request=g["request"])
            self.assertEqual(status["state"], "failed")
            with patch(
                "backend.factory_ci.fetch", AsyncMock(return_value="limit.py:1: error: ignored private text")
            ):
                result = await self.call("diagnose", request=g["request"])
                self.assertNotIn("private text", str(result))
                fix = await self.call("correct", request=g["request"], path="limit.py", line=1)
                self.assertEqual(fix["source"], "if True:\n    pass\n")
                self.assertEqual(fix["after"], 0)
                self.assertEqual(fake.commits, 1)
                self.assertFalse(self.s.workspace.changes)
                await self.call("stage", path="limit.py", source=fix["source"], version=fix["version"])
                p = await self.call("preview")
                self.assertIn("+if True:", p["diff"])
                self.assertNotEqual(p["push"], g["push"])
                with self.assertRaises(web.HTTPForbidden):
                    await self.call("send", request=p["request"], push=p["push"], build=g["build"])
                self.assertEqual(fake.commits, 1)
                self.assertEqual(fake.dispatches, 0)
                failing = False
                p = await self.call("preview")
                accepted = await self.call("send", **{k: p[k] for k in ("request", "push", "build")})
                self.assertEqual(accepted["state"], "waiting")
                self.assertEqual(accepted["sha"], "e" * 40)
                result = await self.call("status", request=p["request"])
                self.assertEqual(result["state"], "success")
                data = await self.call("download", request=p["request"], offset=0)
                self.assertEqual(data["sha"], "e" * 40)
                self.assertEqual((fake.commits, fake.runs, fake.dispatches), (2, 2, 0))


class ResponseGuards(unittest.IsolatedAsyncioTestCase):
    async def test_log_run_mismatch_before_redirect(self):
        from backend.factory_ci import fetch
        from unittest.mock import MagicMock

        client = MagicMock()
        r = client.get.return_value.__aenter__.return_value
        r.status = 200
        r.json = AsyncMock(
            return_value=dict(id=1, run_id=19, head_sha="a" * 40, head_branch="main", conclusion="failure")
        )
        with self.assertRaises(web.HTTPConflict):
            await fetch(client, "lab/fixture", "1", "main", "a" * 40, "fixture", run=20)
        self.assertEqual(client.get.call_count, 1)

    async def test_malformed_job_is_rejected(self):
        from backend.factory_ci import fetch
        from unittest.mock import MagicMock

        client = MagicMock()
        r = client.get.return_value.__aenter__.return_value
        r.status = 200
        r.json = AsyncMock(return_value=None)
        with self.assertRaises(web.HTTPBadGateway):
            await fetch(client, "lab/fixture", "1", "main", "a" * 40, "fixture", run=20)

    def test_logic_return_none_is_not_fallthrough(self):
        # An early bare return must never get evaluated as a fall-through to another statement.
        with self.assertRaises(web.HTTPUnprocessableEntity):
            repair("def f(x):\\n if x < 0: return\\n return x > 1", [[0, False], [1, True], [2, True]])

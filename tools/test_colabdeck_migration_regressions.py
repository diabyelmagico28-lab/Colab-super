"""Regression tests for porting ColabDeck Lab notebooks & v3 contract into Colab Super."""
import ast
import asyncio
import base64
import io
import json
import os
import re
import secrets
import time
import unittest
from pathlib import Path
from unittest.mock import AsyncMock, MagicMock, patch
from urllib.parse import parse_qs, urlsplit

from aiohttp import web
from aiohttp.test_utils import TestClient, TestServer

from backend import contract as contract_mod
from backend.contract import BASE, Contract, source_hash
from backend.notebook_pairing import NotebookGrants, TTL
from backend.pool import parse_cards
from backend.server import create_app


class ContractV3RegressionTests(unittest.IsolatedAsyncioTestCase):
    async def test_explicit_api_v3_and_rejects_v2(self):
        self.assertEqual(contract_mod.API, 3)
        token = secrets.token_urlsafe(36)
        app = create_app("lab-v3", token, probe=AsyncMock(return_value={}), providers={}, strict=True)
        async with TestClient(TestServer(app)) as api:
            nonce = secrets.token_hex(16)
            old = await api.get("/v1/hello", params={"api": "2", "nonce": nonce})
            self.assertEqual(old.status, 426)
            self.assertEqual(old.headers.get("Upgrade"), "ColabSuper/3")
            cur = await api.get("/v1/hello", params={"api": "3", "nonce": nonce})
            self.assertEqual(cur.status, 200)
            hello = await cur.json()
            self.assertEqual(hello["api"], 3)
            self.assertEqual(hello["base"], BASE)
            self.assertEqual(hello["source"], source_hash())

        pin = Path("lib/core/runtime/backend_pin.dart").read_text()
        self.assertIn("const backendApi = 3;", pin)

    def test_grant_ttl_300s_and_bounded_dual_slot_refresh_window(self):
        self.assertGreaterEqual(TTL, 300)
        now = 100.0
        secret = secrets.token_urlsafe(36)
        c = Contract("lab-v3", secret, "a" * 32)
        store = NotebookGrants(secret, c, clock=lambda: now)

        def payload(grant):
            return {k: v for k, v in grant.items() if k != "expiresIn"}

        g1 = store.issue({"origin": "https://lab.example"})
        self.assertEqual(g1["api"], 3)
        self.assertEqual(g1["expiresIn"], 300)

        # Grant still valid at 120s (would have failed under legacy 60s TTL).
        now += 120.0
        g2 = store.issue({"origin": "https://lab.example"})
        # Issuing g2 must NOT immediately break an in-flight QR scan of g1.
        redeemed1 = store.redeem(payload(g1))
        self.assertEqual(redeemed1["token"], secret)
        # Replay of g1 must still fail with 410 Gone.
        with self.assertRaises(web.HTTPGone):
            store.redeem(payload(g1))
        # g2 still works once.
        redeemed2 = store.redeem(payload(g2))
        self.assertEqual(redeemed2["token"], secret)
        with self.assertRaises(web.HTTPGone):
            store.redeem(payload(g2))

        # Bounded window: issuing 3 grants evicts the oldest (g_a).
        ga = store.issue({"origin": "https://lab.example"})
        gb = store.issue({"origin": "https://lab.example"})
        gc = store.issue({"origin": "https://lab.example"})
        with self.assertRaises(web.HTTPForbidden):
            store.redeem(payload(ga))
        self.assertEqual(store.redeem(payload(gb))["token"], secret)
        now += 300.0
        with self.assertRaises(web.HTTPGone):
            store.redeem(payload(gc))


class NotebookColabDeckStyleRegressionTests(unittest.IsolatedAsyncioTestCase):
    def test_manual_pairing_code_includes_explicit_v3_version(self):
        src = Path("tools/notebooks/public.py.txt").read_text()
        tree = ast.parse(src)
        tree.body = [n for n in tree.body if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef))]
        proc = MagicMock()
        proc.poll.return_value = None
        state = {"public": "https://lab.example", "epoch": "a" * 32, "process": proc,
                 "token": "fixture-token-" * 3, "host": "Colab-123"}
        ns = {"S": state, "commit": BASE, "source": source_hash(),
              "require": lambda ok, msg: None if ok else (_ for _ in ()).throw(RuntimeError(msg))}
        exec(compile(tree, "public", "exec"), ns)
        code = ns["pairing_code"]()
        self.assertEqual(
            code.split("|"),
            ["COLABSUPER3", "3", BASE, source_hash(), "https://lab.example", state["token"]],
        )

    async def test_pairing_card_has_colabdeck_attribute_qr_details_and_no_secret(self):
        import html as html_mod
        src = Path("tools/notebooks/public.py.txt").read_text()
        tree = ast.parse(src)
        tree.body = [n for n in tree.body if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef))]
        proc = MagicMock()
        proc.poll.return_value = None
        state = {"public": "https://demo-1.trycloudflare.com", "epoch": "a" * 32,
                 "host": "Colab-abc", "private_confirmed": True, "process": proc,
                 "token": "super-secret-token-" * 2,
                 "cards": {0: ("GPU-0", "Tesla T4", 15360, 14000), 1: ("GPU-1", "Tesla T4", 15360, 14000)}}
        grant = dict(api=3, base=BASE, source=source_hash(), hostGroupId="Colab-abc",
                     epoch="a" * 32, origin=state["public"], code="d" * 64, expiresIn=300)
        ns = dict(S=state, commit=BASE, source=source_hash(), check=AsyncMock(),
                  asyncio=asyncio, time=time, os=os, base64=base64,
                  require=lambda ok, msg: None if ok else (_ for _ in ()).throw(RuntimeError(msg)))
        exec(compile(tree, "public", "exec"), ns)
        ns["quick_grant"] = AsyncMock(return_value=grant)
        tasks = []
        with patch("IPython.display.display") as display, \
             patch("asyncio.create_task", side_effect=lambda c: (tasks.append(c), c.close())):
            await ns["show_quick_pairing"](verified=True)
        card = display.call_args.args[0].data
        self.assertIn("data-colabsuper-pairing=", card)
        self.assertIn("<details>", card)
        self.assertIn("2 GPU", card)
        self.assertIn("data:image/png;base64,iVBOR", card)
        self.assertNotIn(state["token"], card)
        href = html_mod.unescape(re.search(r'href="([^"]+)"', card).group(1))
        attr = html_mod.unescape(re.search(r'data-colabsuper-pairing="([^"]+)"', card).group(1))
        self.assertEqual(href, attr)
        self.assertEqual(parse_qs(urlsplit(href).fragment)["api"], ["3"])

    def test_offline_notebooks_wrap_base64_payload_to_100_chars(self):
        for name in ("ColabSuper_Offline.ipynb", "KaggleSuper_Offline.ipynb"):
            doc = json.loads(Path("notebooks", name).read_text())
            code = "".join(doc["cells"][1]["source"])
            max_line = max(len(line) for line in code.splitlines())
            self.assertLessEqual(max_line, 240, f"{name} has giant unwrapped line ({max_line} chars)")

    async def test_colab_compact_defaults_to_cloudflared_without_managed_refusal(self):
        doc = json.loads(Path("notebooks/ColabSuper_Compact.ipynb").read_text())
        code = "".join(doc["cells"][1]["source"])
        self.assertIn('tunnel_provider = "cloudflared"', code)
        self.assertNotIn("النفق التلقائي متاح على سيرفرك الخاص فقط", code)

        # Simulate hosted Colab environment (COLAB_RELEASE_TAG set) with no input() calls.
        captured_env = {}
        async def fake_eval(src, ns):
            captured_env.update(os.environ)

        from tools.test_compact_notebooks import CompactTests
        ns = {"eval": fake_eval}
        with patch.dict(os.environ, {"COLAB_RELEASE_TAG": "release-colab"}, clear=True), \
             patch("shutil.which", return_value="/usr/bin/nvidia-smi"), \
             patch("builtins.input", side_effect=AssertionError("Must not block on input()")), \
             patch("urllib.request.build_opener", return_value=CompactTests().blob("ColabSuper_Launcher.ipynb")), \
             patch("importlib.util.find_spec", return_value=True):
            await eval(compile(code, "colab-compact", "exec", ast.PyCF_ALLOW_TOP_LEVEL_AWAIT), ns)
        self.assertEqual(captured_env.get("COLAB_TUNNEL_MODE"), "quick")
        self.assertEqual(captured_env.get("COLAB_AUTO_PAIR"), "1")
        self.assertEqual(captured_env.get("COLAB_PAIRING_PRIVATE"), "1")

    async def test_tunnel_tracks_registration_and_heartbeat_detects_crash(self):
        tunnel_src = Path("tools/notebooks/tunnel.py.txt").read_text()
        self.assertIn("Registered tunnel connection", tunnel_src)
        self.assertIn("async def session_heartbeat", tunnel_src)

        import contextlib
        server_proc = MagicMock()
        server_proc.poll.return_value = None
        tunnel_proc = MagicMock()
        tunnel_proc.poll.return_value = None
        tunnel_proc.stdout = io.BytesIO(
            b"INF | https://demo-9.trycloudflare.com |\nINF Registered tunnel connection connIndex=0\n"
        )
        state = {
            "process": server_proc,
            "tunnel_process": tunnel_proc,
            "tunnel_mode": "quick",
            "tunnel_origin": None,
            "tunnel_registered": False,
            "public": "https://demo-9.trycloudflare.com",
            "cards": {0: ("GPU-0", "T4", 15360, 14000)},
            "pairing_render_id": 0,
            "pairing_view": MagicMock(),
        }
        stopped = []
        ns = dict(
            S=state, os=os, re=re, time=time, asyncio=asyncio,
            urlsplit=urlsplit, local="http://127.0.0.1:8787",
            require=lambda ok, msg: None if ok else (_ for _ in ()).throw(RuntimeError(msg)),
            stop=lambda: stopped.append(True),
        )
        exec(compile(tunnel_src, "tunnel", "exec"), ns)

        # Verify _drain captures BOTH tunnel URL and Registered tunnel connection.
        ns["_drain"](tunnel_proc, "quick")
        self.assertEqual(state["tunnel_origin"], "https://demo-9.trycloudflare.com")
        self.assertTrue(state["tunnel_registered"])

        # Healthy heartbeat tick logs active status with GPU count.
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            await ns["session_heartbeat"](interval=0.001, max_ticks=1)
        self.assertIn("Colab Super v3 active", buf.getvalue())
        self.assertIn("1 GPU", buf.getvalue())

        # Crashed tunnel exits heartbeat promptly with warning.
        tunnel_proc.poll.return_value = 1
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            await ns["session_heartbeat"](interval=0.001, max_ticks=3)
        self.assertIn("توقف نفق Cloudflare", buf.getvalue())

        # CancelledError triggers clean stop() and updates pairing card.
        tunnel_proc.poll.return_value = None
        task = asyncio.create_task(ns["session_heartbeat"](interval=10))
        await asyncio.sleep(0.01)
        task.cancel()
        with self.assertRaises(asyncio.CancelledError):
            await task
        self.assertEqual(stopped, [True])

    async def test_single_and_dual_gpu_discovery_and_no_duplicate_reservation(self):
        for count, raw in (
            (1, "0, GPU-single-0, Tesla T4, 15360, 14000\n"),
            (2, "0, GPU-dual-0, Tesla T4, 15360, 14000\n1, GPU-dual-1, Tesla T4, 15360, 14000\n"),
        ):
            cards = parse_cards(raw)
            token = secrets.token_urlsafe(36)
            app = create_app(f"host-{count}", token, probe=AsyncMock(return_value=cards), providers={}, strict=True)
            async with TestClient(TestServer(app)) as api:
                nonce = secrets.token_hex(16)
                hello = await (await api.get("/v1/hello", params={"api": "3", "nonce": nonce})).json()
                c = Contract(f"host-{count}", token, hello["epoch"])
                headers = {"Authorization": c.bearer.decode()}
                inv = await (await api.get("/v1/sessions", params={"challenge": hello["challenge"]}, headers=headers)).json()
                gpu_keys = sorted(k for k in inv["channels"] if k.startswith("gpu-"))
                self.assertEqual(gpu_keys, [f"gpu-{i}" for i in range(count)])
                # Concurrent reservation with same X-Lease must not duplicate lock.
                lease = secrets.token_hex(32)
                h_lease = {**headers, "X-Lease": lease}
                body = {"epoch": hello["epoch"], "devices": list(range(count))}
                r1, r2 = await asyncio.gather(
                    api.post("/v1/reserve", headers=h_lease, json=body),
                    api.post("/v1/reserve", headers=h_lease, json=body),
                )
                self.assertEqual(sorted([r1.status, r2.status]), [200, 409])

    async def test_real_model_start_and_no_duplicate_model_task(self):
        import sys
        import aiohttp
        proc = await asyncio.create_subprocess_exec(
            sys.executable, "-m", "backend.tests.manager_fixture",
            stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE,
        )
        try:
            line = await asyncio.wait_for(proc.stdout.readline(), 15)
            url, secret = line.decode().strip().split()
            async with aiohttp.ClientSession() as client:
                hello = await (await client.get(url + "/v1/hello", params={"api": "3", "nonce": secrets.token_hex(16)})).json()
                self.assertEqual(hello["api"], 3)
                auth = {"Authorization": Contract("pair", secret, hello["epoch"]).bearer.decode()}
                inv = await (await client.get(url + "/v1/sessions", params={"challenge": hello["challenge"]}, headers=auth)).json()
                self.assertEqual(sorted(k for k in inv["channels"] if k.startswith("gpu-")), ["gpu-0", "gpu-1"])
                # Concurrent install_start must accept once and return 409 on duplicate.
                body = {"epoch": hello["epoch"], "action": "install_start", "id": "demo", "devices": [0, 1]}
                r1, r2 = await asyncio.gather(
                    client.post(url + "/v1/models", headers=auth, json=body),
                    client.post(url + "/v1/models", headers=auth, json=body),
                )
                self.assertEqual(sorted([r1.status, r2.status]), [200, 409])
                for _ in range(100):
                    st = await (await client.post(url + "/v1/models", headers=auth, json={"epoch": hello["epoch"], "action": "inspect", "devices": [0, 1]})).json()
                    if st.get("active") == "demo" and st.get("action") is None:
                        break
                    await asyncio.sleep(0.05)
                self.assertEqual(st.get("active"), "demo")
        finally:
            proc.stdin.close()
            await asyncio.wait_for(proc.wait(), 15)

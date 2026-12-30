import unittest
from unittest.mock import AsyncMock

from aiohttp.test_utils import AioHTTPTestCase

from backend.pool import Pool, parse_cards
from backend.providers import Provider, ProviderError
from backend.server import create_app

SAMPLE = '0, GPU-first, Tesla T4, 15360, 15360\n1, GPU-second, Tesla T4, 15360, 15000'
TOKEN = 'test' * 10
AUTH = {"Authorization": "Bearer " + TOKEN}


class PoolTests(unittest.TestCase):
    def test_detection(self):
        self.assertEqual(list(parse_cards(SAMPLE)), [0, 1])
        for bad in ("0, GPU-1, T4, 1, 2", SAMPLE.replace("second", "first"),
                    SAMPLE.replace("1, GPU-second", "0, GPU-second")):
            with self.assertRaises(ValueError):
                parse_cards(bad)

    def test_all_or_nothing_expiry_and_disconnect(self):
        now = [1]
        pool = Pool("test", lambda: now[0])
        cards = parse_cards(SAMPLE)
        pool.update(cards)
        pool.acquire([1])
        with self.assertRaises(RuntimeError):
            pool.acquire([0, 1])
        self.assertEqual(pool.occupied(), {1})
        now[0] += 61
        pool.update(cards)
        pool.acquire([0, 1])
        self.assertEqual(pool.occupied(), {0, 1})
        pool.update({0: cards[0]})
        self.assertFalse(pool.occupied())
        self.assertEqual(pool.channels['gpu-1'].events[-1]['state']['status'], 'offline')
        pool.update(None)
        self.assertFalse(pool.probe_ok)
        self.assertFalse(pool.cards)

    def test_replay_window_and_epoch(self):
        pool = Pool('node')
        for i in range(180):
            pool.publish('gpu-0', {'value': i})
        channel = pool.channels['gpu-0']
        self.assertEqual(len(channel.events), 128)
        self.assertTrue(channel.read(1)['reset'])
        self.assertTrue(channel.read(250)['reset'])
        self.assertEqual(channel.read(180)['events'], [])
        self.assertEqual([e['id'] for e in channel.read(178)['events']], [179, 180])


class Sessions(AioHTTPTestCase):
    async def get_application(self):
        self.gemini = Provider("gemini", "test-secret", "test-model")
        self.gemini.request = AsyncMock(return_value={
            "name": "models/test-model", "supportedGenerationMethods": ["generateContent"]})
        return create_app('test', TOKEN, probe=AsyncMock(return_value=parse_cards(SAMPLE)),
                          providers={"gemini": self.gemini})

    async def test_auth_and_validation(self):
        for path in ('sessions', 'gpu-0/ws', 'gpu-0/events'):
            self.assertEqual((await self.client.get('/v1/' + path)).status, 401)
        r = await self.client.get('/v1/sessions', headers=AUTH)
        self.assertNotIn('test-secret', await r.text())
        self.assertNotIn(TOKEN, await r.text())
        for devices in ([], [0, 0], [False], ['0']):
            r = await self.client.post('/v1/reserve', headers=AUTH, json={'devices': devices})
            self.assertEqual(r.status, 400)

    async def test_lease_capability_epoch_and_owner(self):
        epoch = (await (await self.client.get('/v1/sessions', headers=AUTH)).json())['epoch']
        owner = {**AUTH, "X-Lease": "a"*64}
        peer = {**AUTH, "X-Lease": "b"*64}

        async def post(path, headers, **body):
            return await self.client.post('/v1/' + path, headers=headers, json={"epoch": epoch, **body})

        response = await post('reserve', owner, devices=[0])
        self.assertEqual(await response.json(), {"held": True, "ttlSeconds": 60})
        self.assertEqual((await post('reserve', owner, devices=[1])).status, 409)
        self.assertEqual((await post('release', owner, epoch='old')).status, 409)
        await post('release', peer)
        self.assertFalse((await (await post('reserve', peer, check=True)).json())['held'])
        self.assertTrue((await (await post('reserve', owner, check=True)).json())['held'])
        self.assertEqual((await post('reserve', peer, devices=[0])).status, 409)
        await post('release', owner)
        self.assertEqual((await post('reserve', peer, devices=[0])).status, 200)
        await post('release', owner)
        self.assertTrue((await (await post('reserve', peer, check=True)).json())['held'])

    async def test_websocket_to_polling_and_resume(self):
        info = await (await self.client.get('/v1/sessions', headers=AUTH)).json()
        epoch = info['epoch']
        path = '/v1/gpu-0/{}?epoch=' + epoch + '&lastEventId='
        ws = await self.client.ws_connect(path.format('ws')+'1', headers=AUTH)
        self.assertEqual((await ws.receive_json())['events'], [])
        res = await self.client.post('/v1/reserve', headers=AUTH, json={'devices': [0]})
        ticket = (await res.json())['ticket']
        event = (await ws.receive_json(timeout=2))['events'][0]
        self.assertEqual((event['id'], event['state']['status']), (2, 'busy'))
        await ws.close()
        self.assertEqual((await self.client.post(
            '/v1/reserve', headers=AUTH, json={'devices': [0, 1]})).status, 409)
        await self.client.post('/v1/release', headers=AUTH, json={'ticket': ticket})
        update = await (await self.client.get(path.format('events')+'2', headers=AUTH)).json()
        self.assertEqual([e['id'] for e in update['events']], [3])
        one = await self.client.get('/v1/gpu-1/events?epoch='+epoch+'&lastEventId=1', headers=AUTH)
        self.assertEqual((await one.json())['events'], [])
        restart = await self.client.get('/v1/gpu-0/events?epoch=other&lastEventId=3', headers=AUTH)
        self.assertTrue((await restart.json())['reset'])

    async def test_verify_without_generation(self):
        url = '/v1/providers/gemini/'
        r = await self.client.post(url+'verify', headers=AUTH)
        self.assertEqual((await r.json())['status'], 'ready')
        r = await self.client.post(url+'generate', headers=AUTH, json={'prompt':'test'})
        self.assertEqual(r.status, 403)
        self.gemini.request.assert_awaited_once()
        self.gemini.request.side_effect = ProviderError('test-secret')
        r = await self.client.post(url+'verify', headers=AUTH)
        self.assertEqual(r.status, 502)
        self.assertNotIn('test-secret', await r.text())


class Providers(unittest.IsolatedAsyncioTestCase):
    async def test_gemini(self):
        p = Provider('gemini', 'dummy', 'test')
        p.request = AsyncMock(side_effect=[
            {'name':'models/test','supportedGenerationMethods':['generateContent']},
            {'candidates':[{'content':{'parts':[{'text':'private','thought':True}, {'text':'نجاح'}]}}]}])
        await p.verify(None)
        self.assertEqual(await p.generate(None, 'مرحبا'), 'نجاح')
        self.assertEqual(p.request.await_args.args[1], ':generateContent')

    async def test_openrouter(self):
        p = Provider('openrouter', 'dummy', 'org/model:free')
        p.request = AsyncMock(side_effect=[
            {'data':{}}, {'data':[{'id':'org/model:free'}]},
            {'choices':[{'message':{'content':'ok'}}]}])
        await p.verify(None)
        self.assertEqual(await p.generate(None, 'hello'), 'ok')
        self.assertEqual(p.request.await_args.args[2]['model'], 'org/model:free')
        self.assertFalse(p.request.await_args.args[2]['provider']['allow_fallbacks'])

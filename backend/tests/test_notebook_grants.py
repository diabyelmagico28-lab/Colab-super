import asyncio
import secrets
import unittest
from unittest.mock import AsyncMock
from aiohttp import web
from aiohttp.test_utils import TestClient, TestServer
from backend.contract import Contract
from backend.notebook_pairing import NotebookGrants, trusted_origin, TTL, MAX_FAILURES
from backend.server import create_app


class NotebookGrantTests(unittest.TestCase):
    def setUp(self):
        self.now=100.;self.secret=secrets.token_urlsafe(36)
        self.contract=Contract('fixture',self.secret,'a'*32)
        self.store=NotebookGrants(self.secret,self.contract,clock=lambda:self.now)
    def data(self,grant,**change):
        return {k:v for k,v in {**grant,**change}.items() if k!='expiresIn'}
    def test_one_use_replay_expiry_and_reissue(self):
        first=self.store.issue({'origin':'https://fixture.invalid/'})
        self.assertNotIn('token',first)
        self.assertNotIn(self.secret,str(first))
        self.assertEqual(first['expiresIn'],TTL)
        self.assertEqual(self.store.redeem(self.data(first))['token'],self.secret)
        with self.assertRaises(web.HTTPGone):self.store.redeem(self.data(first))
        second=self.store.issue({'origin':'https://fixture.invalid'})
        third=self.store.issue({'origin':'https://fixture.invalid'})
        fourth=self.store.issue({'origin':'https://fixture.invalid'})
        with self.assertRaises(web.HTTPForbidden):self.store.redeem(self.data(second))
        self.assertEqual(self.store.redeem(self.data(third))['token'],self.secret)
        self.now+=TTL
        with self.assertRaises(web.HTTPGone):self.store.redeem(self.data(fourth))
    def test_binding_wrong_origin_identity_version_and_rate_limit(self):
        grant=self.store.issue({'origin':'https://fixture.invalid:8443'})
        for fields in ({'origin':'https://other.invalid'},{'hostGroupId':'different'}, {'epoch':'b'*32}, {'source':'c'*64},{'api':2}):
            with self.assertRaises(web.HTTPForbidden):self.store.redeem(self.data(grant,**fields))
        for _ in range(MAX_FAILURES-5):
            with self.assertRaises(web.HTTPForbidden):self.store.redeem(self.data(grant,code='0'*64))
        with self.assertRaises(web.HTTPTooManyRequests):self.store.redeem(self.data(grant))
        refreshed=self.store.issue({'origin':'https://fixture.invalid:8443'})
        self.assertEqual(self.store.redeem(self.data(refreshed))['token'],self.secret)
    def test_https_canonical_origin_validation(self):
        self.assertEqual(trusted_origin('https://FiXtUrE.invalid:443/'),'https://fixture.invalid')
        self.assertEqual(trusted_origin('https://[::1]:8443'),'https://[::1]:8443')
        for value in ('http://fixture.invalid','https://x@y.invalid','https://fixture.invalid/a','https://fixture.invalid?key=x','https://fixture.invalid/#x','https://fixture.invalid:0','https://fixture.invalid:99999','https://%66ixture.invalid'):
            with self.subTest(value=value),self.assertRaises(web.HTTPBadRequest):trusted_origin(value)


class GrantHttp(unittest.IsolatedAsyncioTestCase):
    async def test_actual_http_exchange_single_use_normal_signed_handshake(self):
        token=secrets.token_urlsafe(36)
        app=create_app('fixture',token,providers={},probe=AsyncMock(return_value={}),strict=True)
        async with TestClient(TestServer(app)) as api:
            nonce=secrets.token_hex(16)
            hello=await api.get('/v1/hello',params={'api':'3','nonce':nonce});info=await hello.json()
            auth={'Authorization':Contract('fixture',token,info['epoch']).bearer.decode()}
            issue='/v1/notebook/pair/issue';redeem='/v1/notebook/pair/redeem'
            self.assertEqual((await api.post(issue,json={'origin':'https://fixture.invalid'})).status,401)
            self.assertNotEqual((await api.post(issue,json={'origin':'https://fixture.invalid'},headers={'Authorization':'Bearer '+token})).status,200)
            grant=(await (await api.post(issue,json={'origin':'https://fixture.invalid'},headers=auth)).json())
            body={k:v for k,v in grant.items() if k!='expiresIn'}
            self.assertNotIn(token,str(grant))
            self.assertEqual((await api.post(redeem,json=body,headers={'Origin':'https://other.invalid'})).status,403)
            self.assertEqual((await api.get('/v1/sessions')).status,401)
            replies=await asyncio.gather(api.post(redeem,json=body),api.post(redeem,json=body))
            self.assertEqual(sorted(r.status for r in replies),[200,410])
            data=await next(r for r in replies if r.status==200).json()
            self.assertEqual(data['token'],token)
            self.assertEqual(data['epoch'],info['epoch'])
            self.assertEqual((await api.get('/v1/sessions',headers=auth)).status,200)

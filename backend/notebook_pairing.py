"""Single-use notebook pairing grants. No public tunnel or long-lived URL token."""
import hashlib
import hmac
import re
import secrets
import time
from urllib.parse import urlsplit

from aiohttp import web

TTL = 300
MAX_FAILURES = 12
MAX_ACTIVE_GRANTS = 2


def trusted_origin(value):
    if not isinstance(value, str) or len(value)>512 or re.search(r"[\s\\@?#]",value):
        raise web.HTTPBadRequest()
    try:
        u=urlsplit(value)
        if (u.scheme!="https" or not u.hostname or u.username is not None or u.password is not None
                or u.path not in ("","/") or u.query or u.fragment or
                (u.port is not None and not 1<=u.port<=65535)):
            raise ValueError()
    except (ValueError,TypeError):
        raise web.HTTPBadRequest() from None
    host=u.hostname.lower()
    if not re.fullmatch(r"[A-Za-z0-9.:-]+",host):
        raise web.HTTPBadRequest()
    if ":" in host:
        host="["+host+"]"
    return "https://"+host+(f":{u.port}" if u.port not in (None,443) else "")


class NotebookGrants:
    """Only an authenticated controller may issue; redeem is a bounded bearer
    exchange using a one-time code over an explicitly trusted HTTPS origin.
    The server secret never appears in a deep link. A grant is consumed before
    returning the secret, even when the client drops the response.
    """
    def __init__(self, token, contract, *, clock=time.monotonic):
        self.token=token
        self.contract=contract
        self.clock=clock
        self.grants=[]
        self.consumed={}
        self.invalid_since=0.0
        self.invalid=0

    def _prune(self, now):
        self.grants=[g for g in self.grants if g[2]>now]
        self.consumed={k:v for k,v in self.consumed.items() if v>now}

    def issue(self,data):
        if not isinstance(data,dict) or set(data)!={"origin"}:
            raise web.HTTPBadRequest()
        origin=trusted_origin(data["origin"])
        code=secrets.token_hex(32)
        now=self.clock()
        self._prune(now)
        self.invalid_since=now;self.invalid=0
        self.grants.append((hashlib.sha256(code.encode()).digest(),origin,now+TTL))
        if len(self.grants)>MAX_ACTIVE_GRANTS:
            self.grants=self.grants[-MAX_ACTIVE_GRANTS:]
        return dict(code=code,origin=origin,expiresIn=TTL,**self.contract.info)

    def redeem(self,data):
        now=self.clock()
        if now-self.invalid_since>=TTL:
            self.invalid_since=now;self.invalid=0
        if self.invalid>=MAX_FAILURES:
            raise web.HTTPTooManyRequests()
        if not isinstance(data,dict) or set(data)!={"code","origin","hostGroupId","epoch","api","base","source"}:
            raise web.HTTPBadRequest()
        code=data["code"]
        if not isinstance(code,str) or not re.fullmatch(r"[0-9a-f]{64}",code):
            raise web.HTTPBadRequest()
        origin=trusted_origin(data["origin"])
        self._prune(now)
        candidate=hashlib.sha256(code.encode()).digest()
        if candidate in self.consumed:
            self.invalid+=1
            raise web.HTTPGone()
        if not self.grants:
            self.invalid+=1
            raise web.HTTPGone()
        match_index=None
        for idx,(digest,expected,_) in enumerate(self.grants):
            if (origin==expected and all(data[key]==self.contract.info[key] for key in self.contract.info)
                    and hmac.compare_digest(candidate,digest)):
                match_index=idx
                break
        if match_index is None:
            self.invalid+=1;raise web.HTTPForbidden()
        # No await between validation and consume: concurrent claims cannot both win.
        digest,_,expiry=self.grants.pop(match_index)
        self.consumed[digest]=expiry
        if len(self.consumed)>64:
            oldest=next(iter(self.consumed))
            self.consumed.pop(oldest,None)
        self.invalid=0
        return dict(token=self.token,origin=origin,**self.contract.info)

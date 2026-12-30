import hashlib
import hmac
from pathlib import Path

API = 2
BASE = "87b7b49e69b6bc55c1879aeb91470fd44aec6d14"


def source_hash():
    root = Path(__file__).parent
    digest = hashlib.sha256()
    for path in sorted([*root.glob("*.py"), root / "requirements.txt"]):
        digest.update(path.name.encode() + b"\0" + hashlib.sha256(path.read_bytes()).digest())
    return digest.hexdigest()


class Contract:
    def __init__(self, host, token, epoch):
        self.info = dict(hostGroupId=host, epoch=epoch, api=API, base=BASE, source=source_hash())
        self.scope = f"{API}|{host}|{epoch}|{self.info['source']}"
        self.key = token.encode()
        self.bearer = ("Bearer " + self.sign("session|" + self.scope)).encode()

    def sign(self, value):
        return hmac.new(self.key, value.encode(), hashlib.sha256).hexdigest()

    def hello(self, nonce):
        return dict(**self.info, proof=self.sign("hello|" + nonce + "|" + self.scope))

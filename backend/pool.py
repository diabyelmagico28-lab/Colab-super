"""One process per physical server. All pool mutations run on one event loop."""
import asyncio
import csv
import secrets
import time
from collections import deque


def parse_cards(output):
    cards = {}
    for row in csv.reader(output.splitlines(), skipinitialspace=True):
        if not row:
            continue
        index, uuid, name, total, free = row
        index, total, free = int(index), int(total), int(free)
        if (index < 0 or not uuid.startswith("GPU-") or not 0 <= free <= total
                or not total or index in cards or any(x["uuid"] == uuid for x in cards.values())):
            raise ValueError("invalid GPU inventory")
        cards[index] = dict(deviceIndex=index, uuid=uuid, name=name,
                            totalMiB=total, freeMiB=free)
    return cards


async def discover():
    proc = await asyncio.create_subprocess_exec(
        "nvidia-smi", "--query-gpu=index,uuid,name,memory.total,memory.free",
        "--format=csv,noheader,nounits", stdout=asyncio.subprocess.PIPE,
        stderr=asyncio.subprocess.DEVNULL)
    try:
        out, _ = await asyncio.wait_for(proc.communicate(), 4)
    finally:
        if proc.returncode is None:
            proc.kill()
            await proc.wait()
    if proc.returncode:
        raise OSError("GPU probe failed")
    return parse_cards(out.decode())


class Channel:
    """Every event is a full per-device snapshot. Bounded replay on either transport."""
    def __init__(self, key):
        self.key = key
        self.events = deque(maxlen=128)
        self.changed = asyncio.Event()

    def publish(self, state):
        if self.events and self.events[-1]["state"] == state:
            return
        seq = self.events[-1]["id"] + 1 if self.events else 1
        self.events.append(dict(id=seq, state=state))
        self.changed.set()
        self.changed = asyncio.Event()

    def read(self, cursor, reset=False):
        reset = reset or cursor < self.events[0]["id"] - 1 or cursor > self.events[-1]["id"]
        return dict(channel=self.key, reset=reset,
                    events=[self.events[-1]] if reset else [
                        e for e in self.events if e["id"] > cursor])


class Pool:
    def __init__(self, host, clock=time.monotonic):
        self.host = host
        self.epoch = secrets.token_hex(16)
        self.channels = {}
        self.cards = {}
        self.claims = {}
        self.clock = clock
        self.probe_ok = False
        self.inventory_revision = 0

    def publish(self, key, state):
        if key not in self.channels:
            self.channels[key] = Channel(key)
        self.channels[key].publish(dict(hostGroupId=self.host, **state))

    def update(self, cards):
        self.probe_ok = cards is not None
        previous, self.cards = self.cards, cards or {}
        if ({i: c["uuid"] for i, c in previous.items()} !=
                {i: c["uuid"] for i, c in self.cards.items()}):
            self.inventory_revision += 1
        for idx, old in previous.items():
            if idx not in self.cards:
                self.publish(f"gpu-{idx}", dict(old, status="offline"))
        for ticket, (devices, expiry) in list(self.claims.items()):
            if expiry <= self.clock() or any(
                    self.cards.get(i, {}).get("uuid") != uuid for i, uuid in devices.items()):
                del self.claims[ticket]
        self.refresh()

    def occupied(self):
        return {i for devices, _ in self.claims.values() for i in devices}

    def refresh(self):
        busy = self.occupied()
        for idx, card in self.cards.items():
            status = "busy" if idx in busy or card["freeMiB"] * 100 <= card["totalMiB"] * 15 else "ready"
            self.publish(f"gpu-{idx}", dict(card, status=status))

    def acquire(self, indices, duration=60, *, ticket=None):
        # All requested cards or none. A failed acquisition never partially locks a host.
        if not indices or len(indices) != len(set(indices)):
            raise ValueError("duplicate or empty request")
        self.update(self.cards if self.probe_ok else None)
        for i in indices:
            if i not in self.cards or self.channels[f"gpu-{i}"].events[-1]["state"]["status"] != "ready":
                raise RuntimeError("unavailable")
        ticket = ticket or secrets.token_urlsafe(24)
        devices = {i: self.cards[i]["uuid"] for i in indices}
        self.claims[ticket] = devices, self.clock() + duration
        self.refresh()
        return ticket

    def release(self, ticket):
        self.claims.pop(ticket, None)
        self.refresh()

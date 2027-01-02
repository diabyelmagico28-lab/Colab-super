"""Device authorization for GitHub Apps. Only opaque, epoch-bound handles leave this server."""

import json
import os
import re
import secrets
import time
from urllib.parse import quote

from aiohttp import web, ClientError, BasicAuth
from .github_installation import bounded, check
from .github_workspace import Workspace

PRIMARY = "diabyelmagico28-lab/colab-super"
_REPO_RE = re.compile(r"^[A-Za-z0-9_-]+/[A-Za-z0-9_-][A-Za-z0-9_.-]*$")


async def exchange(client, path, data, auth=None):
    method = "DELETE" if auth else "POST"
    base = "https://api.github.com" if auth else "https://github.com"
    async with client.request(
        method,
        base + path,
        json=data,
        auth=auth,
        headers={"Accept": "application/json"},
        allow_redirects=False,
    ) as r:
        if auth and r.status == 204:
            return {}
        if r.status != 200 or auth:
            raise web.HTTPBadGateway()
        return json.loads(await bounded(r, 32000))


class Accounts:
    def __init__(self, agent):
        self.agent = agent
        self.sessions = {}
        self.client_id = os.getenv("COLAB_GITHUB_CLIENT_ID", "")
        self.secret = os.getenv("COLAB_GITHUB_CLIENT_SECRET", "")

    def prune(self, close=False):
        now = time.monotonic()
        for key, s in list(self.sessions.items()):
            if close or s.expiry <= now or s.epoch != self.agent.jobs.pool.epoch:
                s.clear()
                self.sessions.pop(key, None)

    def check_epoch(self, epoch):
        if epoch != self.agent.jobs.pool.epoch:
            self.prune()
            raise web.HTTPConflict()

    async def ensure_pat_workspace(self, client, *, repo_override=None):
        """Open or reuse an epoch-scoped PAT workspace on a separate public repo."""
        self.prune()
        pat = os.getenv("COLAB_GITHUB_PAT", "").strip()
        if not pat:
            return None, None
        build_repo = (repo_override or os.getenv("COLAB_GITHUB_BUILD_REPO", "")).strip()
        if not build_repo:
            return None, "build_repo_not_set"
        if (
            not _REPO_RE.fullmatch(build_repo)
            or build_repo.lower() == PRIMARY
            or build_repo.lower() == os.getenv("COLAB_GITHUB_REPO", "").lower()
        ):
            return None, "build_repo_must_be_separate"
        epoch = self.agent.jobs.pool.epoch
        for handle, existing in list(self.sessions.items()):
            ws = existing.workspace
            if (
                existing.is_pat
                and not existing.revoking
                and existing.epoch == epoch
                and ws is not None
                and ws.repo.lower() == build_repo.lower()
                and existing.access == pat
            ):
                return handle, None
        if len(self.sessions) >= 8:
            return None, "pat_connection_failed"
        session = Session.from_pat(self, pat, epoch)
        try:
            await session.identity(client)
        except (web.HTTPGone, web.HTTPForbidden, web.HTTPBadGateway, ClientError, ValueError, TypeError, KeyError, AttributeError):
            return None, "pat_invalid_or_insufficient_scope"
        try:
            info = await session.get(client, "/repos/" + build_repo)
        except web.HTTPNotFound:
            return None, "build_repo_not_found"
        except (web.HTTPGone, web.HTTPForbidden):
            return None, "pat_invalid_or_insufficient_scope"
        except (ClientError, ValueError, TypeError, KeyError, AttributeError, web.HTTPException):
            return None, "pat_connection_failed"
        if (
            info.get("private") is not False
            or info.get("visibility") != "public"
            or info.get("archived") is not False
            or info.get("permissions", {}).get("push") is not True
        ):
            return None, "build_repo_not_public_writable"
        branch = os.getenv("COLAB_GITHUB_BUILD_BRANCH", "").strip() or str(info.get("default_branch") or "main")
        try:
            ref = await session.get(client, f"/repos/{info['full_name']}/branches/{quote(branch, safe='')}")
        except web.HTTPNotFound:
            return None, "build_repo_empty_init_readme"
        except (ClientError, ValueError, TypeError, KeyError, AttributeError, web.HTTPException):
            return None, "pat_connection_failed"
        try:
            head_sha = ref["commit"]["sha"]
            check(isinstance(head_sha, str) and re.fullmatch(r"[0-9a-f]{40}", head_sha))
            ws = Workspace(session, info, branch, head_sha)
            ws.installation, ws.page = 0, 1
            await ws.open(client)
            session.workspace = ws
            self.check_epoch(epoch)
            for old_key, old_sess in list(self.sessions.items()):
                if old_sess.is_pat and old_sess.workspace and old_sess.workspace.repo.lower() == info["full_name"].lower():
                    old_sess.clear()
                    self.sessions.pop(old_key, None)
            handle = secrets.token_hex(32)
            self.sessions[handle] = session
            return handle, None
        except (ClientError, ValueError, TypeError, KeyError, AttributeError, web.HTTPException):
            session.clear()
            return None, "pat_connection_failed"

    async def call(self, d, client):
        self.prune()
        if d["op"] == "githubPat":
            pat = os.getenv("COLAB_GITHUB_PAT", "").strip()
            if not pat:
                return dict(connected=False, error="pat_not_configured")
            handle, err = await self.ensure_pat_workspace(client, repo_override=d.get("repo"))
            if err or not handle:
                return dict(connected=False, error=err or "pat_connection_failed")
            session = self.sessions[handle]
            user = await session.identity(client)
            return dict(
                connected=True,
                handle=handle,
                login=user["login"],
                user=user["user"],
                workspace=session.workspace.summary(),
                mode="pat",
            )
        if d["op"] == "githubAccount":
            key = d.get("handle")
            if isinstance(key, str) and key in self.sessions and self.sessions[key].is_pat:
                session = self.sessions[key]
                try:
                    if d["verb"] == "disconnect":
                        session.revoking = True
                        session.clear()
                        self.sessions.pop(key, None)
                        return dict(disconnected=True)
                    if session.revoking:
                        raise web.HTTPForbidden()
                    result = await session.call(d, client)
                    self.check_epoch(session.epoch)
                    return result
                except (ClientError, ValueError, TypeError, KeyError, AttributeError, IndexError, RecursionError):
                    raise web.HTTPBadGateway() from None
        if not re.fullmatch("[A-Za-z0-9_.-]{4,100}", self.client_id) or not self.secret:
            raise web.HTTPServiceUnavailable()
        try:
            if d["op"] == "githubDevice":
                if len(self.sessions) >= 8:
                    raise web.HTTPTooManyRequests()
                reply = await exchange(client, "/login/device/code", dict(client_id=self.client_id))
                self.check_epoch(d["epoch"])
                check(
                    isinstance(reply.get("device_code"), str)
                    and reply["device_code"].strip()
                    and type(reply.get("interval")) is int
                    and type(reply.get("expires_in")) is int
                    and reply["verification_uri"] == "https://github.com/login/device"
                    and re.fullmatch("[A-Z0-9]{4}-[A-Z0-9]{4}", reply["user_code"])
                    and 0 < reply["expires_in"] <= 900
                    and 1 <= reply["interval"] <= 60
                )
                handle = secrets.token_hex(32)
                self.sessions[handle] = Session(self, reply, d["epoch"])
                return dict(
                    handle=handle,
                    code=reply["user_code"],
                    url=reply["verification_uri"],
                    seconds=reply["expires_in"],
                    interval=reply["interval"],
                )
            key = d.get("handle")
            if not isinstance(key, str) or key not in self.sessions:
                raise web.HTTPGone()
            session = self.sessions[key]
            if d["verb"] == "disconnect":
                session.revoking = True
                session.clear(keep_access=True)
                if session.access:
                    await exchange(
                        client,
                        "/applications/" + self.client_id + "/token",
                        dict(access_token=session.access),
                        BasicAuth(self.client_id, self.secret),
                    )
                session.clear()
                self.sessions.pop(key, None)
                return dict(disconnected=True)
            if session.revoking:
                raise web.HTTPForbidden()
            result = await session.call(d, client)
            self.check_epoch(session.epoch)
            return result
        except (ClientError, ValueError, TypeError, KeyError, AttributeError, IndexError, RecursionError):
            raise web.HTTPBadGateway() from None


class Session:
    api_base = "https://api.github.com"

    def __init__(self, accounts, reply, epoch):
        self.accounts = accounts
        self.epoch = epoch
        self.device = reply["device_code"]
        self.expiry = time.monotonic() + reply["expires_in"]
        self.interval = reply["interval"]
        self.next = time.monotonic() + self.interval
        self.access = None
        self.user = None
        self.workspace = None
        self.revoking = False
        self.is_pat = False

    @classmethod
    def from_pat(cls, accounts, token, epoch):
        session = cls(accounts, {"device_code": None, "expires_in": 28800, "interval": 5}, epoch)
        session.access = token
        session.is_pat = True
        return session

    def clear(self, keep_access=False):
        if self.workspace:
            self.workspace.tokens.clear()
            self.workspace.delivery.pending.clear()
            self.workspace.delivery.cache = None
            self.workspace.changes.clear()
        self.workspace = None
        self.device = None
        if not keep_access:
            self.access = None

    async def get(self, client, path):
        headers = {
            "Accept": "application/vnd.github+json",
            "Authorization": "Bearer " + self.access,
            "X-GitHub-Api-Version": "2026-03-10",
        }
        async with client.get(self.api_base + path, headers=headers, allow_redirects=False) as r:
            if r.status == 401:
                self.expiry = 0
                raise web.HTTPGone()
            if r.status != 200:
                raise {
                    403: web.HTTPForbidden,
                    404: web.HTTPNotFound,
                    409: web.HTTPConflict,
                    429: web.HTTPTooManyRequests,
                }.get(r.status, web.HTTPBadGateway)()
            return json.loads(await bounded(r, 4_000_000))

    async def poll(self, client):
        if self.access:
            return
        now = time.monotonic()
        if now < self.next:
            return
        self.next = now + self.interval
        data = await exchange(
            client,
            "/login/oauth/access_token",
            dict(
                client_id=self.accounts.client_id,
                device_code=self.device,
                grant_type="urn:ietf:params:oauth:grant-type:device_code",
            ),
        )
        self.accounts.check_epoch(self.epoch)
        if data.get("error") == "slow_down":
            interval = data.get("interval", self.interval + 5)
            check(type(interval) is int and 0 < interval <= 86400)
            self.interval = max(interval, self.interval + 5)
            self.next = time.monotonic() + self.interval
            return
        if data.get("error") == "authorization_pending":
            return
        if data.get("error"):
            self.expiry = 0
            raise web.HTTPForbidden()
        ttl = data.get("expires_in", 28800)
        check(
            type(ttl) is int and ttl > 0
            and now + min(ttl, 28800) > time.monotonic()
            and data["token_type"].lower() == "bearer"
            and isinstance(data["access_token"], str)
            and data["access_token"]
            and self.expiry > time.monotonic()
        )
        self.access = data["access_token"]
        self.device = None
        self.expiry = now + min(28800, ttl)

    async def identity(self, client):
        info = await self.get(client, "/user")
        self.accounts.check_epoch(self.epoch)
        check(type(info["id"]) is int and isinstance(info["login"], str))
        if self.user and self.user != info["id"]:
            self.expiry = 0
            raise web.HTTPForbidden()
        self.user = info["id"]
        return dict(login=info["login"], user=self.user)

    async def permitted(self, client, installation, page, repo, number):
        if self.is_pat:
            info = await self.get(client, "/repos/" + repo)
            ok = (
                info.get("id") == number
                and info.get("full_name") == repo
                and info.get("private") is False
                and info.get("visibility") == "public"
                and info.get("archived") is False
                and info.get("permissions", {}).get("push") is True
            )
            if not ok:
                if self.workspace:
                    self.workspace.delivery.pending.clear()
                raise web.HTTPForbidden()
            return
        check(type(installation) is int and type(page) is int and 1 <= page <= 10000)
        path = "/user/installations/%d/repositories?per_page=50&page=%d" % (installation, page)
        rows = (await self.get(client, path))["repositories"]
        if not any(x["id"] == number and x["full_name"] == repo for x in rows):
            if self.workspace:
                self.workspace.delivery.pending.clear()
            raise web.HTTPForbidden()

    async def call(self, d, client):
        verb = d["verb"]
        if verb == "poll":
            await self.poll(client)
            if not self.access:
                return dict(wait=max(1, int(self.next - time.monotonic()) + 1))
        if not self.access:
            raise web.HTTPForbidden()
        user = await self.identity(client)
        if verb == "poll":
            return user
        page = d.get("page", 1)
        check(type(page) is int and 1 <= page <= 10000)
        query = "?per_page=50&page=" + str(page)
        if verb == "installations":
            rows = (await self.get(client, "/user/installations" + query))["installations"]
            return dict(
                rows=[
                    dict(id=x["id"], name=x["account"]["login"]) for x in rows if not x.get("suspended_at")
                ],
                more=len(rows) == 50,
            )
        if verb == "repos":
            check(type(d["installation"]) is int)
            rows = (
                await self.get(client, "/user/installations/%d/repositories" % d["installation"] + query)
            )["repositories"]
            return dict(rows=[dict(id=x["id"], name=x["full_name"]) for x in rows], more=len(rows) == 50)
        if verb in ("branches", "select"):
            repo = d["repo"]
            check(re.fullmatch(r"[a-zA-Z0-9_-]+/[a-zA-Z0-9_-][a-zA-Z0-9_.-]*", repo))
            await self.permitted(client, d["installation"], d["repoPage"], repo, d["repoId"])
            path = "/repos/" + repo
            info = await self.get(client, path)
            check(info["id"] == d["repoId"] and info["full_name"] == repo)
            if verb == "branches":
                rows = await self.get(client, path + "/branches" + query)
                return dict(
                    rows=[dict(name=x["name"], sha=x["commit"]["sha"]) for x in rows], more=len(rows) == 50
                )
            self.workspace = None
            branch = d["branch"]
            check(
                isinstance(branch, str)
                and 0 < len(branch) <= 240
                and not any(p in ("", ".", "..") for p in branch.split("/"))
                and not re.search(r"[\x00-\x20\\?#\u202a-\u202e\u2066-\u2069]", branch)
            )
            ws = Workspace(self, info, branch, d["sha"])
            ws.installation, ws.page = d["installation"], d["repoPage"]
            response = await ws.open(client)
            self.workspace = ws
            return response
        check(self.workspace and d["workspace"] == self.workspace.key)
        ws = self.workspace
        await self.permitted(client, ws.installation, ws.page, ws.repo, int(ws.number))
        return await ws.call(d, client)

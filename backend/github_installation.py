"""One administrator-pinned GitHub App installation per review server."""

import asyncio
import json
import os
import re
from urllib.parse import urlsplit

from aiohttp import ClientError, web


def check(condition):
    if not condition:
        raise web.HTTPConflict()


async def bounded(response, limit):
    buf = bytearray()
    async for chunk in response.content.iter_chunked(65536):
        buf.extend(chunk)
        if len(buf) > limit:
            raise web.HTTPBadGateway()
    return bytes(buf)


class Installation:
    def __init__(self):
        self.repo = os.getenv("COLAB_GITHUB_REPO", "")
        self.owner = os.getenv("COLAB_GITHUB_OWNER_ID", "")
        self.number = os.getenv("COLAB_GITHUB_REPO_ID", "")
        self.tokens = {
            name: os.getenv("COLAB_GITHUB_APP_" + name.upper(), "")
            for name in ("read", "contents", "actions")
        }
        self.tokens = {k: v for k, v in self.tokens.items() if v}
        self.base = "/repos/" + self.repo

    async def request(self, client, path, role="read", method="GET", body=None, archive=False):
        if role not in self.tokens:
            raise web.HTTPForbidden()
        headers = {
            "Authorization": "Bearer " + self.tokens[role],
            "X-GitHub-Api-Version": "2026-03-10",
            "Accept": "application/vnd.github+json",
        }
        try:
            async with client.request(
                method, "https://api.github.com" + path, headers=headers, allow_redirects=False, json=body
            ) as r:
                if archive:
                    url = r.headers.get("Location", "")
                    u = urlsplit(url)
                    check(
                        r.status == 302
                        and u.scheme == "https"
                        and u.username is None
                        and u.port in (443, None)
                        and not u.fragment
                        and "\\" not in url
                        and (u.hostname or "").endswith(
                            (".blob.core.windows.net", ".actions.githubusercontent.com")
                        )
                    )
                elif r.status == 204 and method == "DELETE":
                    return {}
                elif r.status == 200:
                    result = json.loads(await bounded(r, 2_000_000))
                    check(isinstance(result, dict) and not result.get("errors"))
                    return result
                else:
                    raise {
                        401: web.HTTPForbidden,
                        403: web.HTTPForbidden,
                        404: web.HTTPNotFound,
                        409: web.HTTPConflict,
                        422: web.HTTPUnprocessableEntity,
                        429: web.HTTPTooManyRequests,
                    }.get(r.status, web.HTTPBadGateway)()
            async with client.get(url, allow_redirects=False) as r:
                check(r.status == 200)
                return await bounded(r, 96 << 20)
        except (ValueError, ClientError, RecursionError, asyncio.TimeoutError):
            raise web.HTTPBadGateway() from None

    async def identify(self, client):
        if (
            not re.fullmatch(r"[a-zA-Z0-9_-]+/[a-zA-Z0-9_-][a-zA-Z0-9_.-]*", self.repo)
            or not self.owner.isdecimal()
            or not self.number.isdecimal()
            or "read" not in self.tokens
            or len(set(self.tokens.values())) != len(self.tokens)
        ):
            raise web.HTTPServiceUnavailable()
        for role in self.tokens:
            data = await self.request(client, "/installation/repositories", role)
            check(data["total_count"] == 1 and len(data["repositories"]) == 1)
            repo = data["repositories"][0]
            check(
                str(repo["id"]) == self.number
                and str(repo["owner"]["id"]) == self.owner
                and repo["full_name"] == self.repo
                and repo["owner"]["login"] == self.repo.split("/")[0]
            )
        return dict(account=self.owner, repoId=self.number, repo=self.repo, permissions=list(self.tokens))

    async def revoke(self, client):
        failed = False
        for role in list(self.tokens):
            try:
                await self.request(client, "/installation/token", role, "DELETE")
                del self.tokens[role]
            except web.HTTPException:
                failed = True
        if failed:
            raise web.HTTPBadGateway()
        return dict(revoked=True)

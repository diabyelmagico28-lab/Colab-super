"""Server-only public HTTPS MCP transport; no credentials, redirects or cookies."""
import asyncio
import ipaddress
import json
import re
import socket
from urllib.parse import urlsplit

from aiohttp import ClientSession, ClientTimeout, DummyCookieJar, TCPConnector, ClientError
from aiohttp.resolver import ThreadedResolver

MAX_REPLY = 256 * 1024
PROTOCOLS = {"2025-11-25", "2025-06-18", "2025-03-26"}


class PluginError(ValueError):
    pass


def public_url(value):
    if not isinstance(value, str) or len(value) > 1024 or not value.startswith("https://"):
        raise PluginError("public_https_required")
    try:
        u = urlsplit(value)
        if (u.username or u.password or u.port not in (None, 443) or u.query
                or u.fragment or not u.path.startswith("/")
                or not re.fullmatch(r"[a-z0-9-]+(?:\.[a-z0-9-]+)+", u.hostname or "")
                or not re.fullmatch(r"[a-z]{2,63}", u.hostname.split(".")[-1])
                or not re.fullmatch(r"/[a-zA-Z0-9._~/-]*", u.path)
                or set(u.path.split("/")) & {".", ".."}
                or u.netloc not in (u.hostname, (u.hostname or "") + ":443")
                or any(not re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", label)
                       for label in u.hostname.split("."))):
            raise PluginError("public_https_required")
        try:
            ipaddress.ip_address(u.hostname)
        except ValueError:
            # Legacy dotted/octal/hex forms may bypass a connector's DNS resolver.
            try:
                socket.inet_aton(u.hostname)
            except OSError:
                return value
        raise PluginError("public_https_required")
    except ValueError as exc:
        if isinstance(exc, PluginError):
            raise
        raise PluginError("public_https_required") from None


class PublicResolver(ThreadedResolver):
    async def resolve(self, *args, **kwargs):
        answers = await super().resolve(*args, **kwargs)
        if not answers:
            raise OSError("dns unavailable")
        for answer in answers:
            ip = ipaddress.ip_address(answer["host"])
            if (not ip.is_global or ip.is_multicast or ip.is_reserved
                    or getattr(ip, "ipv4_mapped", None)
                    or (isinstance(ip, ipaddress.IPv6Address)
                        and (ip not in ipaddress.ip_network("2000::/3")
                             or ip in ipaddress.ip_network("2001::/23")
                             or ip in ipaddress.ip_network("2002::/16")
                             or ip.packed[8:12] in (b"\x00\x00\x5e\xfe", b"\x02\x00\x5e\xfe")))) :
                raise OSError("nonpublic address")
        return answers


def public_client():
    return ClientSession(
        connector=TCPConnector(resolver=PublicResolver(), use_dns_cache=False),
        cookie_jar=DummyCookieJar(), trust_env=False,
        auto_decompress=False,
        timeout=ClientTimeout(total=8),
        headers={"Accept-Encoding": "identity"},
    )


async def bounded_response(response, maximum):
    if response.headers.get("Content-Encoding", "identity").lower() != "identity":
        raise PluginError("unsupported_encoding")
    data = bytearray()
    async for chunk in response.content.iter_chunked(16384):
        data.extend(chunk)
        if len(data) > maximum:
            raise PluginError("response_too_large")
    return bytes(data)


def checked_result(payload, request_id):
    if (not isinstance(payload, dict) or payload.get("jsonrpc") != "2.0"
            or payload.get("id") != request_id or "method" in payload
            or ("result" in payload) == ("error" in payload)):
        raise PluginError("invalid_rpc_response")
    if "error" in payload:
        raise PluginError("mcp_error")
    return payload["result"]


async def read_rpc(response, request_id):
    if response.headers.get("Content-Encoding", "identity").lower() != "identity":
        raise PluginError("unsupported_encoding")
    if response.content_type == "application/json":
        try:
            payload = json.loads(await bounded_response(response, MAX_REPLY))
            return checked_result(payload, request_id)
        except (ValueError, RecursionError) as e:
            if isinstance(e, PluginError):
                raise
            raise PluginError("invalid_rpc_response") from None
    if response.content_type != "text/event-stream":
        raise PluginError("unsupported_transport")
    # Bounded parsing of a request-scoped SSE transport. Never execute any
    # server-initiated callbacks; close at the matching response.
    seen, lines = 0, []
    async for line in response.content:
        seen += len(line)
        if seen > MAX_REPLY:
            raise PluginError("response_too_large")
        line = line.rstrip(b"\r\n")
        if line.startswith(b"data:"):
            lines.append(line[5:].lstrip(b" "))
        elif not line and lines:
            try:
                message = json.loads(b"\n".join(lines))
            except (ValueError, RecursionError):
                raise PluginError("invalid_rpc_response") from None
            lines = []
            if not isinstance(message, dict):
                raise PluginError("invalid_rpc_response")
            if "method" in message and "id" in message:
                raise PluginError("server_requests_forbidden")
            if message.get("id") == request_id:
                return checked_result(message, request_id)
    raise PluginError("response_missing")


class Remote:
    def __init__(self, address, client):
        self.url = public_url(address)
        self.client = client
        self.session = None
        self.protocol = None
        self.counter = 0

    def headers(self):
        headers = {"Accept": "application/json, text/event-stream"}
        if self.protocol:
            headers["MCP-Protocol-Version"] = self.protocol
        if self.session:
            headers["Mcp-Session-Id"] = self.session
        return headers

    async def rpc(self, method, params=None, *, notification=False):
        self.counter += 1
        payload = {"jsonrpc": "2.0", "method": method}
        if params is not None:
            payload["params"] = params
        request_id = self.counter
        if not notification:
            payload["id"] = request_id
        try:
            async with self.client.post(self.url, json=payload, headers=self.headers(),
                                        allow_redirects=False) as response:
                if response.status in (401, 403):
                    raise PluginError("remote_auth_required")
                if notification:
                    if response.status not in (200, 202, 204):
                        raise PluginError("notification_failed")
                    return None
                if response.status != 200:
                    raise PluginError("remote_http_error")
                session = response.headers.get("Mcp-Session-Id")
                if session is not None:
                    if not re.fullmatch(r"[!-~]{1,256}", session) or (
                        self.session is not None and self.session != session
                    ):
                        raise PluginError("invalid_session_id")
                    self.session = session
                return await read_rpc(response, request_id)
        except (ClientError, OSError, TimeoutError):
            raise PluginError("remote_unreachable") from None

    async def close(self):
        if not self.session:
            return
        try:
            async with asyncio.timeout(1):
                async with self.client.delete(self.url, headers=self.headers(),
                                              allow_redirects=False):
                    pass
        except (ClientError, OSError, TimeoutError):
            pass


async def initialize(rpc):
    result = await rpc.rpc("initialize", {"protocolVersion": "2025-11-25",
                                         "capabilities": {},
                                         "clientInfo": {"name": "Colab Super", "version": "1"}})
    if not isinstance(result, dict) or result.get("protocolVersion") not in PROTOCOLS:
        raise PluginError("unsupported_protocol")
    if not isinstance(result.get("capabilities"), dict) or "tools" not in result["capabilities"]:
        raise PluginError("no_tools_capability")
    if isinstance(rpc, Remote):
        rpc.protocol = result["protocolVersion"]
    await rpc.rpc("notifications/initialized", notification=True)

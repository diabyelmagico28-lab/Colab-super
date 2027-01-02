"""Server-only model store preflight. Metadata is not evidence of a successful load."""

import asyncio
import hashlib
import json
import os
import re
from urllib.parse import quote, urljoin, urlsplit

import aiohttp

from .gpu_compat import estimate_gguf_required_mib, evaluate_compatibility
from .hub import _model_response, _trusted_model_url

_SHA = re.compile(r"[0-9a-f]{64}")
_LAYER_DIGEST = re.compile(r"sha256:[0-9a-f]{64}")
_OLLAMA_TAG = re.compile(r"(?:(hf\.co)/)?([a-zA-Z0-9_.-]+(?:/[a-zA-Z0-9_.-]+)?)(?::([A-Za-z0-9_.-]+))?")
_DISK_RESERVE = 2**26
_FIT = {"optimal", "tight", "multi_gpu"}


def plan(pool, allowed, size, disk_free, received=0, required=None, *, installed=False):
    """Use live same-host cards, reserved headroom and real server disk only."""
    required = required or estimate_gguf_required_mib(size)
    result = evaluate_compatibility(pool, required, allowed)
    remaining = 0 if installed else max(0, size - received) + _DISK_RESERVE
    fits_disk = installed or disk_free >= remaining
    fits_vram = result["compatibility"] in _FIT
    return dict(
        **result,
        size=size,
        diskRequiredBytes=remaining,
        diskFreeBytes=disk_free,
        diskFits=fits_disk,
        resourcesFit=fits_disk and fits_vram,
        installed=installed,
    )


async def verify_gguf_source(client, entry):
    """Check every complete pinned file's origin, length and GGUF header.

    A bounded 4-byte range request is never a model installation. Actual SHA256
    is independently checked by the existing downloader when the full data arrives.
    """
    files = entry["files"]
    if not 1 <= len(files) <= 128 or any(
        not _SHA.fullmatch(f.get("sha256", "")) for f in files
    ):
        raise ValueError("unverified_model_files")
    source, repo, revision = entry.get("source", "huggingface"), entry["repo"], entry["revision"]
    headers = {"Range": "bytes=0-3", "Accept-Encoding": "identity"}
    if source == "huggingface" and os.getenv("HF_TOKEN", "").strip():
        headers["Authorization"] = "Bearer " + os.environ["HF_TOKEN"].strip()
    semaphore = asyncio.Semaphore(4)

    async def verify(file):
        remote = quote(file.get("remotePath") or file["name"], safe="/")
        if source == "modelscope":
            url = f"https://modelscope.cn/models/{repo}/resolve/{revision}/{remote}"
        else:
            url = f"https://huggingface.co/{repo}/resolve/{revision}/{remote}"
        async with semaphore:
            async with _model_response(client, url, headers, 12, source=source) as response:
                if response.status in (401, 403, 404):
                    raise ValueError("model_source_unavailable")
                if response.status != 206 or response.headers.get("Content-Range") != f"bytes 0-3/{file['size']}":
                    raise ValueError("unverified_model_files")
                if await response.content.readexactly(4) != b"GGUF":
                    raise ValueError("unverified_model_files")

    try:
        # A failed shard must cancel siblings, not leak background requests.
        async with asyncio.timeout(23):
            tasks = [asyncio.create_task(verify(file)) for file in files]
            try:
                await asyncio.gather(*tasks)
            finally:
                for task in tasks:
                    if not task.done():
                        task.cancel()
                await asyncio.gather(*tasks, return_exceptions=True)
    except ValueError:
        raise
    except (TimeoutError, OSError, aiohttp.ClientError, asyncio.IncompleteReadError) as exc:
        raise ValueError("model_source_unreachable") from exc


def registry_manifest_url(tag):
    """Public Ollama/HF registries only; no user-selected registry host/port."""
    if not isinstance(tag, str) or len(tag) > 180 or ".." in tag:
        raise ValueError("invalid_ollama_tag")
    match = _OLLAMA_TAG.fullmatch(tag)
    if not match:
        raise ValueError("unsupported_ollama_registry")
    hf, name, version = match.groups()
    version = version or "latest"
    if version.lower().endswith("cloud") or version.lower() == "remote":
        raise ValueError("invalid_ollama_tag")
    if hf and "/" not in name:
        raise ValueError("invalid_ollama_tag")
    if not hf and "/" in name:
        namespace = name.split("/", 1)[0]
        if "." in namespace or namespace.lower() == "localhost":
            raise ValueError("unsupported_ollama_registry")
    if "/" not in name:
        name = "library/" + name
    host = "huggingface.co" if hf else "registry.ollama.ai"
    return f"https://{host}/v2/{name}/manifests/{quote(version, safe='')}"


async def ollama_manifest(client, tag):
    """Resolve the actual manifest and confirm its referenced layers on registry.

    The digest is retained for checking the installed manifest before any load.
    Unsupported manifest lists are explicit rather than guessed-size models.
    """
    url = registry_manifest_url(tag)
    root = url.rsplit("/manifests/", 1)[0]
    try:
        async with asyncio.timeout(23):
            async with client.get(
                url, allow_redirects=False, timeout=12,
                headers={"Accept": "application/vnd.docker.distribution.manifest.v2+json"},
            ) as response:
                if response.status in (401, 403, 404):
                    raise ValueError("model_source_unavailable")
                if response.status != 200:
                    raise ValueError("model_source_unreachable")
                data = bytearray()
                async for chunk in response.content.iter_chunked(16 * 1024):
                    data.extend(chunk)
                    if len(data) > 2**20:
                        raise ValueError("unverified_model_files")
                raw = bytes(data)
            manifest = json.loads(raw)
            layers = manifest.get("layers")
            config = manifest.get("config")
            if manifest.get("schemaVersion") != 2 or not isinstance(layers, list) or not isinstance(config, dict):
                raise ValueError("unsupported_model_manifest")
            if not 1 <= len(layers) <= 128 or not any(
                isinstance(row, dict) and row.get("mediaType") == "application/vnd.ollama.image.model"
                for row in layers
            ):
                raise ValueError("unsupported_model_manifest")
            unique = {}
            for row in [config, *layers]:
                if not isinstance(row, dict) or not _LAYER_DIGEST.fullmatch(str(row.get("digest", ""))):
                    raise ValueError("unverified_model_files")
                size = row.get("size")
                if type(size) is not int or not 0 < size <= 2**50:
                    raise ValueError("unverified_model_files")
                if row["digest"] in unique and unique[row["digest"]] != size:
                    raise ValueError("unverified_model_files")
                unique[row["digest"]] = size
            sem = asyncio.Semaphore(4)

            async def verify(digest, size):
                async with sem:
                    endpoint = root + "/blobs/" + digest
                    for _ in range(4):
                        parsed = urlsplit(endpoint)
                        trusted = (_trusted_model_url(endpoint) if root.startswith("https://huggingface.co/")
                                   else parsed.scheme == "https" and parsed.hostname in {"registry.ollama.ai", "ollama.com"}
                                   and parsed.port in (None, 443) and not parsed.username and not parsed.password
                                   and not parsed.fragment)
                        if not trusted:
                            raise ValueError("unverified_model_files")
                        async with client.head(endpoint, allow_redirects=False, timeout=10) as resp:
                            if resp.status == 200:
                                if resp.headers.get("Content-Length") == str(size):
                                    return
                                raise ValueError("unverified_model_files")
                            if resp.status in (301, 302, 303, 307, 308):
                                target = resp.headers.get("Location")
                                if not target:
                                    raise ValueError("unverified_model_files")
                                endpoint = urljoin(endpoint, target)
                                continue
                            if resp.status in (401, 403, 404):
                                raise ValueError("model_source_unavailable")
                            raise ValueError("model_source_unreachable")
                    raise ValueError("unverified_model_files")

            tasks = [asyncio.create_task(verify(digest, size)) for digest, size in unique.items()]
            try:
                await asyncio.gather(*tasks)
            finally:
                for task in tasks:
                    if not task.done():
                        task.cancel()
                await asyncio.gather(*tasks, return_exceptions=True)
            return {"size": sum(unique.values()), "digest": hashlib.sha256(raw).hexdigest(), "layerCount": len(unique)}
    except ValueError:
        raise
    except (TimeoutError, OSError, aiohttp.ClientError, TypeError, AttributeError, KeyError) as exc:
        raise ValueError("model_source_unreachable") from exc

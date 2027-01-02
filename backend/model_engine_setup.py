"""Opt-in installation of the official llama.cpp release, never at startup.

Only the pinned public Linux x86_64 assets are accepted. The CPU entry is a
diagnostics/test option and is not advertised as a CUDA engine.
"""
import hashlib
import os
import platform
import re
import shutil
import subprocess
import tarfile
import tempfile
import urllib.request
from pathlib import Path, PurePosixPath
from urllib.parse import urlsplit

_RELEASE = "b13876"
_BASE = f"https://github.com/ggml-org/llama.cpp/releases/download/{_RELEASE}/"
ASSETS = {
    "cpu": (
        ("llama-b13876-bin-ubuntu-x64.tar.gz", 24930494,
         "c6d9e1fc078b2e0de8321f014c93356b2495ccc4522482e255e5f45b161c4fe5"),
    ),
    "cuda": (
        ("llama-b13876-bin-ubuntu-cuda-12.8-x64.tar.gz", 245424681,
         "f54478ce2ab76cf019bb6d8d429c843f1700733fcb59b04d0b813c4c36e4850d"),
        ("cudart-llama-b13876-bin-ubuntu-cuda-12.8-x64.tar.gz", 594373581,
         "797eb5c6c1e6923860259a089980f8cc43ccfb6fc7594331f1d2fefc78d65490"),
    ),
}
_HOSTS = {"github.com", "release-assets.githubusercontent.com",
          "objects.githubusercontent.com", "github-releases.githubusercontent.com"}


def _safe_url(url):
    u = urlsplit(url)
    return u.scheme == "https" and u.hostname in _HOSTS and not u.username and not u.password and u.port in (None, 443)


class _ReleaseRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if not _safe_url(newurl):
            raise ValueError("unsafe_release_redirect")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def _sha(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def _verified(path, asset):
    _, size, sha = asset
    if path.is_symlink() or not path.is_file() or path.stat().st_size != size or _sha(path) != sha:
        raise ValueError("engine_archive_integrity")


def _download(asset, folder):
    name, size, _ = asset
    dest = folder / name
    opener = urllib.request.build_opener(_ReleaseRedirect())
    request = urllib.request.Request(_BASE + name, headers={"User-Agent": "ColabSuper-verified-engine", "Accept-Encoding": "identity"})
    with opener.open(request, timeout=60) as r, dest.open("xb") as out:
        if r.status != 200 or not _safe_url(r.geturl()):
            raise ValueError("engine_download_failed")
        written = 0
        while block := r.read(1024 * 1024):
            written += len(block)
            if written > size:
                raise ValueError("engine_archive_size")
            out.write(block)
    _verified(dest, asset)
    return dest


def _relative(name):
    p = PurePosixPath(name)
    if not p.parts or p.is_absolute() or ".." in p.parts or "\\" in name:
        raise ValueError("unsafe_engine_archive_path")
    return p


def _unpack(archive, dest):
    """No archive-provided permissions, absolute paths, hard links or devices."""
    dest.mkdir(mode=0o700, parents=True, exist_ok=False)
    links = []
    total = 0
    with tarfile.open(archive, "r:gz") as tar:
        for i, entry in enumerate(tar):
            if i >= 4096:
                raise ValueError("engine_archive_members")
            p = _relative(entry.name)
            target = dest.joinpath(*p.parts)
            if entry.isdir():
                target.mkdir(mode=0o700, parents=True, exist_ok=True)
            elif entry.isfile():
                total += entry.size
                if total > 4 * 1024**3 or entry.size < 0:
                    raise ValueError("engine_archive_expansion")
                target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
                with tar.extractfile(entry) as src, target.open("xb") as out:
                    shutil.copyfileobj(src, out, 1024 * 1024)
                target.chmod(0o700 if entry.mode & 0o100 else 0o600)
            elif entry.issym():
                # Release shared-library symlinks point to sibling files only.
                link = _relative(entry.linkname)
                if len(link.parts) != 1:
                    raise ValueError("unsafe_engine_archive_link")
                links.append((target, link.name))
            else:
                raise ValueError("unsupported_engine_archive_member")
    # Materialize links only after all files/dirs. No file was written through a link.
    for target, link in links:
        target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        target.symlink_to(link)
    for target, _ in links:
        if not target.resolve(strict=True).is_file() or not target.resolve().is_relative_to(dest):
            raise ValueError("unsafe_engine_archive_link")


def prepare(parent, *, mode="cuda", cached=None):
    """Return checked engine path/digest/library path; caller explicitly invokes.

    An incomplete stage is removed in finally. Existing host engines are not
    overwritten; a fresh private directory is used instead.
    """
    if mode not in ASSETS or platform.system() != "Linux" or platform.machine() not in ("x86_64", "AMD64"):
        raise ValueError("unsupported_engine_platform")
    if mode == "cuda":
        check = subprocess.run(["nvidia-smi", "--query-gpu=driver_version", "--format=csv,noheader"],
                               capture_output=True, text=True, timeout=10, check=True)
        versions = [int(v.split(".")[0]) for v in check.stdout.splitlines() if re.fullmatch(r"\d+(?:\.\d+)+", v.strip())]
        if not versions or min(versions) < 525:
            raise ValueError("cuda_driver_unsupported")
    parent = Path(parent).resolve()
    parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    assets = ASSETS[mode]
    if shutil.disk_usage(parent).free < sum(a[1] for a in assets) + (3 * 1024**3 if mode == "cuda" else 128 * 1024**2):
        raise ValueError("insufficient_engine_disk")
    stage = Path(tempfile.mkdtemp(prefix=".llama-setup-", dir=parent))
    ready = False
    try:
        dirs = []
        for i, asset in enumerate(assets):
            archive = Path(cached[asset[0]]) if cached and asset[0] in cached else _download(asset, stage)
            _verified(archive, asset)
            part = stage / f"part-{i}"
            _unpack(archive, part)
            dirs.append(part)
            if archive.parent == stage:
                archive.unlink()
        binaries = [p for p in dirs[0].rglob("llama-server") if p.is_file() and not p.is_symlink()]
        if len(binaries) != 1:
            raise ValueError("engine_binary_missing")
        binary = binaries[0]
        lib_dirs = sorted({str(p.parent) for d in dirs for p in d.rglob("*.so*") if p.is_file()})
        # Colab's NVIDIA driver (including NVML used by nvidia-smi) may live
        # outside the default linker paths. Keep the host paths, ahead of the
        # pinned CUDA bundle, without introducing empty/relative entries.
        host_dirs = [p for p in os.environ.get("LD_LIBRARY_PATH", "").split(":")
                     if p.startswith("/")] if mode == "cuda" else []
        library = ":".join(dict.fromkeys(host_dirs + lib_dirs))
        env = {k: os.environ[k] for k in ("PATH", "HOME") if k in os.environ}
        env["LD_LIBRARY_PATH"] = library
        check = subprocess.run([str(binary), "--version"], env=env, capture_output=True,
                               timeout=30, check=True)
        # The checked bundle must provide the intended release, even if the CLI
        # exits successfully with a different binary version.
        if _RELEASE[1:].encode() not in check.stdout + check.stderr:
            raise ValueError("engine_version_mismatch")
        digest = _sha(binary)
        ready = True
        return {"COLAB_LLAMA_BIN": str(binary), "COLAB_LLAMA_SHA256": digest,
                "LD_LIBRARY_PATH": library}
    finally:
        if not ready:
            shutil.rmtree(stage)

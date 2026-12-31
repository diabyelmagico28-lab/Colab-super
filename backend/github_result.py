"""Allow only the pinned workflow and its exact run, tests and IPA."""

import asyncio
import base64
import hashlib
import io
import time
import zipfile
import zlib
from datetime import datetime

from aiohttp import web
from .github_installation import check

WORKFLOW = ".github/workflows/build-ipa.yml"
IPA = "ColabSuper-unsigned.ipa"
REQUIRED = {
    "Verify server, launchers and integration prerequisites",
    "Run unit and widget tests",
    "Build unsigned iOS app",
    "Upload IPA artifact",
}


async def track(gh, client, item):
    path = gh.base + "/actions/runs/" + str(item["run"])
    r = await gh.request(client, path)
    check(
        type(r["id"]) is int
        and r["id"] == item["run"]
        and r["path"] == WORKFLOW
        and r["head_branch"] == item["branch"]
        and r["head_sha"] == item["sha"]
        and type(r["run_attempt"]) is int
        and r["run_attempt"] == 1
        and r["event"] == ("push" if item["auto"] else "workflow_dispatch")
        and all(
            str(r[k]["id"]) == item["repoId"] and r[k]["full_name"] == item["repo"]
            for k in ("repository", "head_repository")
        )
    )
    item.update(state="waiting", steps=[])
    jobs = await gh.request(client, path + "/attempts/1/jobs")
    if not jobs["total_count"] and r["status"] != "completed":
        return
    check(jobs["total_count"] == len(jobs["jobs"]) == 1)
    job = jobs["jobs"][0]
    check(
        type(job["run_id"]) is int
        and job["run_id"] == item["run"]
        and job.get("head_branch") == item["branch"]
        and type(job.get("run_attempt", r["run_attempt"])) is int
        and job.get("run_attempt", r["run_attempt"]) == r["run_attempt"]
        and (r["status"] != "completed" or job.get("status") == "completed")
        and job["head_sha"] == item["sha"]
        and job["name"] == "build_ios_ipa"
        and type(job["id"]) is int and job["id"] > 0
    )
    item["job"] = job["id"]
    item["steps"] = [
        dict(name=s["name"], ok=s.get("conclusion") == "success")
        for s in job["steps"]
        if s["name"] in REQUIRED
    ]
    if r["status"] == "completed":
        if r["conclusion"] != "success" or job["conclusion"] != "success":
            item["state"] = "failed"
            return
        check(
            len(item["steps"]) == len(REQUIRED) and {s["name"] for s in item["steps"] if s["ok"]} == REQUIRED
        )
        item["state"] = "success"


def verify(raw, sha, digest):
    check(digest == "sha256:" + hashlib.sha256(raw).hexdigest())
    try:
        with zipfile.ZipFile(io.BytesIO(raw)) as z:
            check(len(z.infolist()) == 3 and set(z.namelist()) == {IPA, IPA + ".sha256", "source-commit.txt"})
            for entry in z.infolist():
                check(
                    entry.file_size <= ((96 << 20) if entry.filename == IPA else 256)
                    and entry.compress_type in (0, 8)
                    and not entry.flag_bits & 1
                )
            check(z.read("source-commit.txt").strip() == sha.encode())
            data = z.read(IPA)
            checksum = hashlib.sha256(data).hexdigest()
            check(z.read(IPA + ".sha256").split() == [checksum.encode(), IPA.encode()])
        with zipfile.ZipFile(io.BytesIO(data)) as ipa:
            names = ipa.namelist()
            check(
                len(names) == len(set(names)) <= 20000
                and "Payload/Runner.app/Info.plist" in names
                and "Payload/Runner.app/Runner" in names
                and ipa.getinfo("Payload/Runner.app/Runner").file_size > 0
                and ipa.getinfo("Payload/Runner.app/Info.plist").file_size > 0
                and all(
                    n.startswith("Payload/") and ".." not in n.split("/") and "\\" not in n for n in names
                )
                and sum(e.file_size for e in ipa.infolist()) <= 512 << 20
                and ipa.testzip() is None
            )
        return data, checksum
    except (zipfile.BadZipFile, RuntimeError, OSError, EOFError, zlib.error):
        raise web.HTTPConflict() from None


async def download(delivery, client, item, offset):
    check(type(offset) is int and offset >= 0)
    gh = delivery.gh
    path = gh.base + "/actions/runs/" + str(item["run"]) + "/artifacts"
    results = await gh.request(client, path)
    check(type(results["total_count"]) is int and results["total_count"] == len(results["artifacts"]) == 1)
    artifact = results["artifacts"][0]
    run = artifact["workflow_run"]
    expires = datetime.fromisoformat(artifact["expires_at"].replace("Z", "+00:00"))
    check(
        expires.tzinfo
        and expires.timestamp() > time.time()
        and artifact["expired"] is False
        and artifact["name"] == "ColabSuper-unsigned-ipa"
        and type(artifact["id"]) is int
        and artifact["id"] > 0
        and type(run["id"]) is int
        and run["id"] == item["run"]
        and str(run["repository_id"]) == item["repoId"]
        and run["head_branch"] == item["branch"]
        and run["head_sha"] == item["sha"]
    )
    key = (item["request"], artifact["id"], artifact["digest"])
    if not delivery.cache or delivery.cache[0] != key or delivery.cache[1] <= time.monotonic():
        delivery.cache = None
        raw = await gh.request(
            client, gh.base + "/actions/artifacts/" + str(artifact["id"]) + "/zip", archive=True
        )
        data, checksum = await asyncio.to_thread(verify, raw, item["sha"], artifact["digest"])
        delivery.cache = key, time.monotonic() + 180, data, checksum
    _, _, data, checksum = delivery.cache
    check(offset < len(data) and expires.timestamp() > time.time())
    return dict(
        request=item["request"],
        sha=item["sha"],
        offset=offset,
        size=len(data),
        sha256=checksum,
        bytes=base64.b64encode(data[offset : offset + (2 << 20)]).decode(),
    )

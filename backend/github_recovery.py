"""Bind diagnostics and checked proposals to a failed, previously requested run."""

from aiohttp import web
from . import factory_ci
from .agent_tasks import digest
from .github_installation import check
from .repair_checks import fix_dart, dart_check


async def recover(ws, d, client):
    key = d["request"]
    status = dict(op="githubStatus", epoch=d["epoch"], project=d["project"], request=key)
    current = await ws.delivery.call(status, client)

    async def revalidate():
        await ws.pin(d)
        latest = await ws.delivery.call(status, client)
        check(all(latest[k] == current[k] for k in (
            "request", "repoId", "repo", "user", "branch", "sha", "run", "job", "state"
        )))
        await ws.delivery.check_head(client)
        await ws.pin(d)

    check(
        current["request"] == key
        and current["state"] == "failed"
        and current["sha"] == ws.review.commit
        and current["branch"] == ws.review.branch
        and current["repo"] == ws.repo
        and current["user"] == ws.session.user
        and type(current.get("job")) is int
    )
    await ws.delivery.check_head(client)
    log = await factory_ci.fetch(
        client,
        ws.repo,
        str(current["job"]),
        ws.review.branch,
        ws.review.commit,
        ws.session.access,
        run=current["run"],
    )
    issues = [x for x in factory_ci.diagnoses(log) if x["path"] in ws.entries]
    failed = [s["name"] for s in current["steps"] if not s["ok"]]
    if d["verb"] == "diagnose":
        await revalidate()
        return dict(request=key, issues=issues, failed=failed, sha=current["sha"], job=current["job"])
    path, line = d["path"], d["line"]
    check(type(line) is int and dict(path=path, line=line) in issues and path not in ws.changes)
    view = await ws.call(dict(d, verb="open"), client)
    source = view["source"]
    check(source and 1 <= line <= len(source.splitlines()))
    if path.endswith(".py"):
        result = factory_ci.fix_python(source, line)
        compile(result, "<check>", "exec", dont_inherit=True)
        kind = "Python"
    elif path.endswith(".dart"):
        result = await fix_dart(source, line)
        check(await dart_check(result) is None)
        kind = "Dart"
    else:
        raise web.HTTPUnprocessableEntity()
    await revalidate()
    # Retry returns the same unapproved draft. Two distinct corrections per failed request.
    fingerprint = digest([path, line, source, result])
    with ws.db:
        ws.db.execute(
            "CREATE TABLE IF NOT EXISTS run_fixes(scope TEXT,request TEXT,change TEXT,PRIMARY KEY(scope,request,change))"
        )
        seen = ws.db.execute(
            "SELECT change FROM run_fixes WHERE scope=? AND request=?", (ws.delivery.scope, key)
        ).fetchall()
        if (fingerprint,) not in seen:
            if len(seen) >= 2:
                raise web.HTTPTooManyRequests()
            ws.db.execute("INSERT INTO run_fixes VALUES (?,?,?)", (ws.delivery.scope, key, fingerprint))
    return dict(view, source=result, request=key, sha=current["sha"], check=kind, before=1, after=0)

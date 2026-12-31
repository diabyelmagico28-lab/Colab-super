"""Offline transfer of an approved template into a simulated GitHub repo. No remote calls."""

import base64
from pathlib import Path
from backend.tests.test_account74 import Cloud
from backend.tests.test_release import FakeGitHub
from backend.repair_checks import dart_check


class ProjectCloud(Cloud):
    def __init__(self, outputs):
        super().__init__()
        self.outputs = Path(outputs)
        self.files = {}
        self.fake = FakeGitHub(self.sha)
        self.fault = None

    async def get(self, client, path):
        if not self.files and path == "/user":
            (root,) = self.outputs.iterdir()
            self.files = {
                p.relative_to(root).as_posix(): p.read_text() for p in root.rglob("*") if p.is_file()
            }
            assert "lib/main.dart" in self.files and "test/app_test.dart" in self.files
            self.files[".github/workflows/build-ipa.yml"] = Path(
                ".github/workflows/build-ipa.yml"
            ).read_text()
        return await super().get(client, path)

    async def log(self, client, repo, job, branch, commit, token, *, run):
        assert self.fault and repo == "lab/fixture" and job == "43" and run == 42 and commit == self.sha
        return f"lib/main.dart:{self.fault[0]}: error: expected semicolon"

    async def request(self, client, path, *args, **kwargs):
        second = self.fake.commits == 2
        route = path.replace("/runs/52", "/runs/42") if second else path
        data = await self.fake.request(client, route, *args, **kwargs)
        if path == "/graphql":
            assert self.fake.commits <= 2 and self.fake.file["path"] == "lib/main.dart"
            self.files["lib/main.dart"] = base64.b64decode(self.fake.file["contents"]).decode()
            self.fault = await dart_check(self.files["lib/main.dart"])
            assert bool(self.fault) == (self.fake.commits == 1)
            self.sha = self.fake.head = ("d" if self.fault else "e") * 40
            data["data"]["createCommitOnBranch"]["commit"]["oid"] = self.sha
        elif "/runs?" in path and second:
            data["workflow_runs"][0]["id"] = 52
        elif route.endswith("/runs/42"):
            data.update(id=52 if second else 42, conclusion="failure" if self.fault else "success")
        elif route.endswith("/jobs"):
            job = data["jobs"][0]
            job.update(run_id=52 if second else 42, id=53 if second else 43)
            if self.fault:
                job["conclusion"] = "failure"
                job["steps"][1]["conclusion"] = "failure"
        elif route.endswith("/artifacts"):
            assert self.fake.commits == self.fake.runs == 2 and not self.fake.dispatches
            data["artifacts"][0]["workflow_run"]["id"] = 52
        return data

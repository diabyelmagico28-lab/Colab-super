import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from aiohttp import web
from backend.github_delivery import Delivery
from backend.github_workspace import Batch

WORKFLOWS = Path('.github/workflows')

class WorkflowTrust(unittest.IsolatedAsyncioTestCase):
    def git(self, root, *args):
        return subprocess.check_output(['git', '-C', str(root), *args], stderr=subprocess.DEVNULL).decode().strip()

    async def test_local_all_reviewed_workflows_accepted(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp); shutil.copytree(WORKFLOWS,root/WORKFLOWS)
            self.git(root,'init','-q');self.git(root,'add','.')
            self.git(root,'-c','user.name=Test','-c','user.email=test@example.invalid','commit','-qm','fixture')
            delivery=Delivery.__new__(Delivery)
            delivery.a=SimpleNamespace(review=SimpleNamespace(root=str(root)))
            delivery.meta={'base':self.git(root,'rev-parse','HEAD')}
            self.assertTrue(await delivery.workflow({'action':'push'}))
            p=root/WORKFLOWS/'build-apk.yml'; p.write_text(p.read_text()+'\n# tamper\n');self.git(root,'add','.');self.git(root,'-c','user.name=Test','-c','user.email=test@example.invalid','commit','-qm','tamper')
            delivery.meta={'base':self.git(root,'rev-parse','HEAD')}
            with self.assertRaises(web.HTTPException): await delivery.workflow({'action':'push'})

    async def test_batch_accepts_only_pinned_workflows(self):
        contents={str(p):p.read_text() for p in WORKFLOWS.glob('*.yml')}
        async def read(_,path,entries): return contents[path]
        batch=Batch.__new__(Batch);batch.client=None
        batch.a=SimpleNamespace(entries={p:None for p in contents},read=read)
        self.assertTrue(await batch.workflow({'action':'push'}))
        contents['.github/workflows/security-review.yml']+='\n# tamper'
        with self.assertRaises(web.HTTPException): await batch.workflow({'action':'push'})
        contents['.github/workflows/security-review.yml']=Path('.github/workflows/security-review.yml').read_text()
        batch.a.entries['.github/workflows/unknown.yml']=None
        with self.assertRaises(web.HTTPException): await batch.workflow({'action':'push'})

"""External Linux-only Flutter verification worker. Not imported by server.

Requires an administrator-provided trusted SDK and populated offline pub cache.
Runs fixed commands in outer user/network/mount/PID namespaces plus inner
bubblewrap with no capabilities, no host workspace, and isolated loopback only.
If unavailable, fail closed; do not fall back to executing generated code.
"""
import base64
import hashlib
import io
import json
import os
import re
from pathlib import Path
import shutil
import signal
import subprocess
import tempfile
import zipfile

from backend.project_verifier import digest, _BASE_FILES, _TEST_FILE, safe_analysis_issues
from backend.flutter_sdk_knowledge import verify_installed_sdk, safe_sdk_migration

# Runs before inner bwrap solely inside a NEW user/network namespace; the
# only interface set UP is lo for Flutter's harness. No host configuration,
# external routes, network proxies or credentials. Fail closed on a probe.
_LOOPBACK = r"""
import os,sys,socket,fcntl,struct
if os.readlink('/proc/self/ns/net')==sys.argv[1]:
    raise SystemExit('refuse host network namespace')
s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM)
try:
    flags=struct.unpack('16sh14x',fcntl.ioctl(s,0x8913,struct.pack('16sh14x',b'lo',0)))[1]
    fcntl.ioctl(s,0x8914,struct.pack('16sh14x',b'lo',flags|1))
finally:s.close()
if os.path.isdir('/sys/class/net') and set(os.listdir('/sys/class/net'))-{'lo'}:
    raise SystemExit('unexpected external interface')
external=socket.socket();external.settimeout(1)
try:
    if external.connect_ex(('192.0.2.1',443))==0:
        raise SystemExit('unexpected external reachability')
finally:external.close()
os.execv(sys.argv[2],sys.argv[2:])
"""
_ALLOWED = {
    "pub-get": ["pub","get","--offline"],
    "analyze": ["analyze","--no-pub"],
    "visible": ["test","--no-pub","--machine","test/app_test.dart"],
    "independent": ["test","--no-pub","--machine",_TEST_FILE],
}


def count_tests(log):
    """Flutter machine output includes JSON arrays/events; count real tests."""
    count=skip=0;done=False
    for line in log.splitlines():
        try: row=json.loads(line)
        except ValueError:continue
        if not isinstance(row,dict):continue
        if row.get("type")=="done":done=True
        if row.get("type")=="testDone" and not row.get("hidden",False):
            count+=1;skip+=int(bool(row.get("skipped",False)))
    return (count,skip) if done else (0,skip)


def machine_success(log):
    """A zero process exit also needs an explicit successful done report."""
    done=[];results=[]
    for line in log.splitlines():
        try:row=json.loads(line)
        except ValueError:continue
        if not isinstance(row,dict):continue
        if row.get("type")=="done":done.append(row.get("success"))
        if row.get("type")=="testDone" and not row.get("hidden",False):
            results.append(row.get("result")=="success" and row.get("skipped") is False)
    return done==[True] and bool(results) and all(results)


def source_analyzer_issues(log):
    """Extract bounded source-only diagnostic codes, never message text."""
    rows=[]
    for line in log.splitlines()[:2000]:
        m=re.search(r"^\s*(?:error|warning|info)\s+•[^\n]*•\s+lib/main\.dart:(\d{1,5}):(\d{1,5})\s+•\s+([a-z_]{1,80})\s*$",line)
        if m:rows.append({"path":"lib/main.dart","line":int(m[1]),"column":int(m[2]),"code":m[3]})
        if len(rows)==32:break
    return safe_analysis_issues(rows)


def _extract(bundle,work):
    raw=base64.b64decode(bundle["bytes"],validate=True)
    paths=_BASE_FILES|{_TEST_FILE}
    if len(raw)!=bundle["size"] or len(raw)>82000 or digest(raw)!=bundle["sha256"] or set(bundle["files"])!=paths:
        raise ValueError("verification_bundle_integrity")
    with zipfile.ZipFile(io.BytesIO(raw)) as z:
        rows=z.infolist()
        if len(rows)!=5 or {r.filename for r in rows}!=paths:
            raise ValueError("verification_bundle_paths")
        for row in rows:
            if not 0<row.file_size<=16000 or row.is_dir() or ((row.external_attr>>16)&0o170000) not in (0,0o100000):
                raise ValueError("verification_bundle_member")
            data=z.read(row)
            if digest(data)!=bundle["files"][row.filename]:raise ValueError("verification_file_integrity")
            p=work/row.filename;p.parent.mkdir(mode=0o700,parents=True,exist_ok=True);p.write_bytes(data)
    if digest((work/_TEST_FILE).read_bytes())!=bundle["independentSha"]:raise ValueError("independent_hash")
    # Verify the four-file source snapshot itself, not a client-declared hash.
    from backend.project_builder import seal
    original=seal({p:(work/p).read_bytes().decode() for p in _BASE_FILES})
    if original["sha256"]!=bundle["sourceSha"]:raise ValueError("source_hash")


def _sandbox(sdk,pub,root,work,command):
    host_net=os.readlink("/proc/self/ns/net")
    args=["/usr/bin/unshare","--user","--map-root-user","--net","--mount","--pid","--fork",
          "--kill-child","--mount-proc","--","/usr/bin/python3","-c",_LOOPBACK,host_net,
          "/usr/bin/bwrap","--unshare-user","--unshare-pid","--unshare-ipc","--unshare-uts",
          "--disable-userns","--die-with-parent","--cap-drop","ALL","--clearenv",
          "--ro-bind","/usr","/usr","--symlink","usr/bin","/bin",
          "--ro-bind-try","/lib","/lib","--ro-bind-try","/lib64","/lib64",
          "--ro-bind-try","/etc/ld.so.cache","/etc/ld.so.cache","--ro-bind-try","/etc/fonts","/etc/fonts",
          "--ro-bind-try","/etc/alternatives","/etc/alternatives","--proc","/proc","--dev","/dev","--tmpfs","/tmp",
          # Preserve SDK/cache absolute paths expected by Flutter's prebuilt
          # package_config; only these explicit tool paths are mounted.
          "--ro-bind",str(sdk),str(sdk),"--bind",str(root/"cache"),str(sdk/"bin/cache"),
          "--bind",str(root/"pub"),str(pub),"--bind",str(root/"home"),"/home/verify",
          "--bind",str(work),"/work","--ro-bind",str(work/"lib"),"/work/lib",
          "--ro-bind",str(work/"test"),"/work/test","--ro-bind",str(work/"pubspec.yaml"),"/work/pubspec.yaml",
          "--ro-bind",str(work/"README.md"),"/work/README.md",
          "--setenv","PATH",str(sdk/"bin")+":/usr/bin:/bin","--setenv","HOME","/home/verify",
          "--setenv","XDG_CONFIG_HOME","/home/verify/.config","--setenv","PUB_CACHE",str(pub),
          "--setenv","CI","true","--setenv","FLUTTER_SUPPRESS_ANALYTICS","true","--setenv","LANG","C.UTF-8",
          "--chdir","/work","--",str(sdk/"bin/flutter"),"--no-version-check",*command]
    return args


def _dart_fix_command(sdk,pub,root,work,*,apply):
    args=_sandbox(sdk,pub,root,work,[])
    last=len(args)-1-args[::-1].index("--")
    args=args[:last+1]+[str(sdk/"bin/dart"),"fix","--apply" if apply else "--dry-run","--code=undefined_getter"]
    if apply:
        # Only this fresh scratch source directory is writable. Production
        # verification uses the original read-only sandbox unmodified.
        match=["--ro-bind",str(work/"lib"),"/work/lib"]
        idx=[i for i in range(len(args)-2) if args[i:i+3]==match]
        if len(idx)!=1:raise RuntimeError("compiler_sandbox_layout")
        args[idx[0]]="--bind"
    return args


_PROBE = r"""
import errno,os,pathlib,socket
lines=pathlib.Path('/proc/self/status').read_text().splitlines()
assert 'CapEff:\t0000000000000000' in lines
assert 'NoNewPrivs:\t1' in lines
try:
    pathlib.Path('/work/lib/.write-probe').write_text('unexpected')
except OSError as e:
    assert e.errno in (errno.EROFS,errno.EACCES,errno.EPERM)
else:
    raise SystemExit('source unexpectedly writable')
assert not pathlib.Path('/root/.ssh').exists()
server=socket.socket();server.bind(('127.0.0.1',0));server.listen()
client=socket.socket();client.settimeout(1);client.connect(server.getsockname())
peer,_=server.accept();peer.close();client.close();server.close()
external=socket.socket();external.settimeout(1)
assert external.connect_ex(('192.0.2.1',443))!=0
external.close()
print('capabilities=0; no new privileges; source readonly; loopback local; external unavailable')
"""

def _probe_command(sdk,pub,root,work):
    args=_sandbox(sdk,pub,root,work,[])
    last=len(args)-1-args[::-1].index("--")
    return args[:last+1]+["/usr/bin/python3","-c",_PROBE]


def run_bundle(bundle, sdk, pub, evidence, *, timeout=90):
    """Run one exact bundle in a fresh isolated worker, return typed evidence.
    SDK and pub directories must be trusted administrator inputs, not model paths.
    """
    sdk=Path(sdk).resolve(strict=True);pub=Path(pub).resolve(strict=True)
    evidence=Path(evidence);evidence.mkdir(mode=0o700,parents=True,exist_ok=False)
    if not (sdk/"bin/flutter").is_file() or not (sdk/"bin/cache").is_dir() or not pub.is_dir():
        raise RuntimeError("trusted_flutter_sdk_or_cache_missing")
    if not verify_installed_sdk(sdk):raise RuntimeError("factory_sdk_version_or_catalog_mismatch")
    if not all(Path(p).is_file() for p in ("/usr/bin/unshare","/usr/bin/bwrap","/usr/bin/python3")):
        raise RuntimeError("sandbox_unavailable")
    with tempfile.TemporaryDirectory(prefix="colab-flutter-verify-") as d:
        root=Path(d);work=root/"project";work.mkdir(mode=0o700)
        _extract(bundle,work)
        shutil.copytree(sdk/"bin/cache",root/"cache",symlinks=True)
        shutil.copytree(pub,root/"pub",symlinks=True)
        (root/"home").mkdir(mode=0o700)
        probe=_probe_command(sdk,pub,root,work)
        (evidence/"sandbox.command").write_text(" ".join(probe)+"\n")
        with (evidence/"sandbox.log").open("wb") as log:
            process=subprocess.Popen(probe,env={"PATH":"/usr/bin:/bin"},stdout=log,stderr=subprocess.STDOUT,start_new_session=True)
            try:probe_rc=process.wait(timeout=15)
            except subprocess.TimeoutExpired:
                os.killpg(process.pid,signal.SIGKILL);process.wait();probe_rc=124
        (evidence/"sandbox.exit").write_text(f"exit={probe_rc}\n")
        if probe_rc!=0:raise RuntimeError("sandbox_probe_failed")
        exits={}
        for key,args in _ALLOWED.items():
            if key!="pub-get" and exits["pub-get"]!=0:
                exits[key]=125;continue
            cmd=_sandbox(sdk,pub,root,work,args)
            (evidence/(key+".command")).write_text(" ".join(cmd)+"\n")
            with (evidence/(key+".log")).open("wb") as log:
                proc=subprocess.Popen(cmd,env={"PATH":"/usr/bin:/bin"},stdout=log,stderr=subprocess.STDOUT,start_new_session=True)
                try:rc=proc.wait(timeout=timeout)
                except subprocess.TimeoutExpired:
                    os.killpg(proc.pid,signal.SIGKILL);proc.wait();rc=124
            exits[key]=rc if 0<=rc<=255 else 125
            (evidence/(key+".exit")).write_text(f"exit={exits[key]}\n")
        for path,expected in bundle["files"].items():
            if digest((work/path).read_bytes())!=expected:raise RuntimeError("verification_input_changed")
        visible=(evidence/"visible.log").read_text(errors="replace") if (evidence/"visible.log").is_file() else ""
        independent=(evidence/"independent.log").read_text(errors="replace") if (evidence/"independent.log").is_file() else ""
        v,vs=count_tests(visible);h,hs=count_tests(independent)
        for group,log in (("visible",visible),("independent",independent)):
            if exits[group]==0 and not machine_success(log):
                exits[group]=125
                (evidence/(group+".guard")).write_text("machine_report_mismatch: actual exit 0, effective verification failure 125\n")
        result=dict(runner="isolated_lab",sourceSha=bundle["sourceSha"],independentSha=bundle["independentSha"],
                      analyzeExit=exits["analyze"],visibleExit=exits["visible"],independentExit=exits["independent"],
                      visibleTests=v,independentTests=h,skipped=vs+hs)
        if exits["analyze"]!=0 and (evidence/"analyze.log").is_file():
            issues=source_analyzer_issues((evidence/"analyze.log").read_text(errors="replace"))
            if issues:result["analysisIssues"]=issues
        (evidence/"result.json").write_text(json.dumps(result,indent=2))
        return result



def propose_dart_fix(bundle,sdk,pub,evidence,*,timeout=90):
    """Trusted offline worker returns a source-only candidate, never a PASS.

    A fresh scratch project has a writable lib for the fixed Dart CLI only;
    tests, dependencies, README, SDK and host credentials remain inaccessible
    or read-only. Original verification must run again on any candidate.
    """
    sdk=Path(sdk).resolve(strict=True);pub=Path(pub).resolve(strict=True)
    evidence=Path(evidence);evidence.mkdir(mode=0o700,parents=True,exist_ok=False)
    if not verify_installed_sdk(sdk):raise RuntimeError("factory_sdk_version_or_catalog_mismatch")
    if not all(Path(p).is_file() for p in ("/usr/bin/unshare","/usr/bin/bwrap","/usr/bin/python3")):
        raise RuntimeError("sandbox_unavailable")
    if not 1<=timeout<=180:raise ValueError("compiler_timeout")
    def execute(key,args):
        (evidence/(key+".command")).write_text(" ".join(args)+"\n")
        with (evidence/(key+".log")).open("wb") as log:
            p=subprocess.Popen(args,env={"PATH":"/usr/bin:/bin"},stdout=log,
                               stderr=subprocess.STDOUT,start_new_session=True)
            try:rc=p.wait(timeout=timeout)
            except subprocess.TimeoutExpired:
                os.killpg(p.pid,signal.SIGKILL);p.wait();rc=124
        (evidence/(key+".exit")).write_text(f"exit={rc}\n")
        return rc
    with tempfile.TemporaryDirectory(prefix="colab-dart-fix-") as d:
        root=Path(d);work=root/"project";work.mkdir(mode=0o700)
        _extract(bundle,work)
        original={p:(work/p).read_bytes() for p in bundle["files"]}
        shutil.copytree(sdk/"bin/cache",root/"cache",symlinks=True)
        shutil.copytree(pub,root/"pub",symlinks=True)
        (root/"home").mkdir(mode=0o700)
        if execute("sandbox",_probe_command(sdk,pub,root,work))!=0:
            raise RuntimeError("sandbox_probe_failed")
        if execute("pub-get",_sandbox(sdk,pub,root,work,_ALLOWED["pub-get"]))!=0:return None
        if execute("dry-run",_dart_fix_command(sdk,pub,root,work,apply=False))!=0:return None
        if any((work/p).read_bytes()!=value for p,value in original.items()):
            raise RuntimeError("compiler_dry_run_changed_source")
        # Prove the apply sandbox still protects tests and external network while
        # allowing writes only to the isolated source copy.
        apply_args=_dart_fix_command(sdk,pub,root,work,apply=True)
        boundary=len(apply_args)-1-apply_args[::-1].index("--")
        probe=_PROBE.replace(
            "try:\n    pathlib.Path('/work/lib/.write-probe').write_text('unexpected')",
            "marker=pathlib.Path('/work/lib/.write-probe');marker.write_text('scratch');marker.unlink()\ntry:\n    pathlib.Path('/work/test/.write-probe').write_text('unexpected')"
        ).replace("source unexpectedly writable","tests unexpectedly writable").replace("source readonly","tests readonly; scratch writable")
        if execute("apply-sandbox",apply_args[:boundary+1]+["/usr/bin/python3","-c",probe])!=0:
            raise RuntimeError("compiler_apply_sandbox_probe_failed")
        if execute("apply",apply_args)!=0:return None
        lib=work/"lib"
        if lib.is_symlink() or set(p.name for p in lib.iterdir())!={"main.dart"} or (lib/"main.dart").is_symlink():
            raise RuntimeError("compiler_unexpected_source_path")
        for path,old in original.items():
            if path!="lib/main.dart" and ((work/path).is_symlink() or (work/path).read_bytes()!=old):
                raise RuntimeError("compiler_changed_protected_input")
        p=lib/"main.dart"
        if p.stat().st_size>16000:return None
        before=original["lib/main.dart"].decode()
        after=p.read_text()
        if not safe_sdk_migration(before,after):return None
        import difflib
        (evidence/"source.patch").write_text("".join(difflib.unified_diff(
            before.splitlines(keepends=True),after.splitlines(keepends=True),
            fromfile="a/lib/main.dart",tofile="b/lib/main.dart")))
        return after



def compiler_adapter(sdk,pub,evidence_root):
    """Administrator-owned adapter, opt-in only; not an HTTP endpoint.

    Supply as create_app(factory_compiler_fix=compiler_adapter(...)) on a
    trusted worker with the pinned SDK, offline cache, and sandbox. Default
    server deployments (including notebooks without SDK) never execute Dart.
    """
    import asyncio
    import uuid
    root=Path(evidence_root).resolve(strict=True)
    sdk=Path(sdk).resolve(strict=True);pub=Path(pub).resolve(strict=True)
    if not verify_installed_sdk(sdk):raise RuntimeError("factory_sdk_version_or_catalog_mismatch")
    async def worker(bundle):
        return await asyncio.to_thread(propose_dart_fix,bundle,sdk,pub,root/uuid.uuid4().hex,timeout=40)
    return worker

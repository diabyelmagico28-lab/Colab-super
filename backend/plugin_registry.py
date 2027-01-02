"""Official MCP Registry metadata and a bounded, deterministic plugin factory."""
import hashlib
import io
import json
import re
import zipfile

from aiohttp import ClientError
from .plugin_bundle import MAX_BUNDLE, NAME, VERSION, inspect_bundle
from .plugin_remote import PluginError, public_client, public_url, bounded_response

REGISTRY = "https://registry.modelcontextprotocol.io/v0.1/servers"


def _safe_display(value, length):
    if not isinstance(value, str):
        return ""
    return "".join(
        " " if ord(c) < 32 else c for c in value
        if ord(c) != 127 and not 0x202A <= ord(c) <= 0x202E and not 0x2066 <= ord(c) <= 0x2069
    )[:length]


def catalog(document):
    if not isinstance(document, dict) or not isinstance(document.get("servers"), list):
        raise PluginError("invalid_registry_response")
    result = []
    for item in document["servers"][:30]:
        if not isinstance(item, dict):
            continue
        server, meta = item.get("server"), item.get("_meta")
        if not isinstance(server, dict) or not isinstance(meta, dict):
            continue
        info = meta.get("io.modelcontextprotocol.registry/official")
        if not isinstance(info, dict) or info.get("status") != "active":
            continue
        name, version = server.get("name"), server.get("version")
        if (not isinstance(name, str) or not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", name)
                or len(name) > 128 or not isinstance(version,str)
                or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.+~-]{0,79}",version)):
            continue
        title = _safe_display(server.get("title"), 128) or name
        options, blocked = [], []
        remotes, packages = server.get("remotes", []), server.get("packages", [])
        for remote in remotes[:10] if isinstance(remotes,list) else []:
            if not isinstance(remote,dict):
                continue
            try:
                if remote.get("type") != "streamable-http" or remote.get("headers") or remote.get("variables"):
                    raise PluginError("unsupported_remote")
                url = public_url(remote.get("url"))
                options.append({"kind":"remote","url":url,"label":"Remote MCP"})
            except PluginError:
                blocked.append("remote_auth_or_transport")
        for package in packages[:10] if isinstance(packages,list) else []:
            if not isinstance(package,dict):
                continue
            try:
                digest = package.get("fileSha256")
                if (package.get("registryType") != "mcpb" or not isinstance(digest,str)
                        or not re.fullmatch(r"[0-9a-f]{64}",digest)
                        or package.get("runtimeArguments") or package.get("packageArguments")
                        or package.get("environmentVariables")
                        or (package.get("transport") or {}).get("type","stdio") != "stdio"):
                    raise PluginError("unsupported_package")
                url = public_url(package.get("identifier"))
                if not url.lower().endswith(".mcpb"):
                    raise PluginError("unsupported_package")
                pversion = package.get("version")
                if pversion is not None and (not isinstance(pversion,str) or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.+~-]{0,79}",pversion)):
                    raise PluginError("unsupported_package")
                options.append({"kind":"bundle","url":url,"sha256":digest,
                                "label":"MCPB · SHA-256", "packageVersion":pversion})
            except (PluginError, AttributeError):
                blocked.append("unsupported_package")
        result.append({"name":name,"title":title,"version":version,
                       "description":_safe_display(server.get("description"), 700),
                       "options":options, "blocked":sorted(set(blocked)),
                       "status":"metadata_only"})
    return result


async def search(query, cursor=None):
    if (not isinstance(query,str) or len(query) > 100 or any(ord(c) < 32 for c in query)
            or (cursor is not None and (not isinstance(cursor,str) or len(cursor)>1000))):
        raise PluginError("invalid_registry_query")
    params = {"limit":"20","version":"latest"}
    if query.strip():
        params["search"] = query.strip()
    if cursor:
        params["cursor"] = cursor
    try:
        async with public_client() as client:
            async with client.get(REGISTRY, params=params, allow_redirects=False) as response:
                if response.status != 200 or response.content_type != "application/json":
                    raise PluginError("registry_unavailable")
                response_data = json.loads(await bounded_response(response, 1024*1024))
        results = catalog(response_data)
        metadata = response_data.get("metadata",{})
        next_cursor = metadata.get("nextCursor") if isinstance(metadata,dict) else None
        return results, next_cursor if isinstance(next_cursor,str) and len(next_cursor)<=1000 else None
    except (ClientError, OSError, TimeoutError, ValueError, RecursionError):
        raise PluginError("registry_unavailable") from None


async def download(candidate):
    target = public_url(candidate["url"])
    try:
        async with public_client() as client:
            async with client.get(target, allow_redirects=False) as response:
                if response.status in (301,302,303,307,308):
                    # Redirects, including presigned release assets, are not part
                    # of this verified direct-download subset.
                    raise PluginError("package_redirect_unsupported")
                if response.status != 200:
                    raise PluginError("package_unavailable")
                content = await bounded_response(response, MAX_BUNDLE)
        if hashlib.sha256(content).hexdigest() != candidate["sha256"]:
            raise PluginError("bundle_checksum_mismatch")
        meta = inspect_bundle(content)
        if candidate.get("packageVersion") and candidate["packageVersion"] != meta["version"]:
            raise PluginError("registry_version_mismatch")
        return content
    except (ClientError, OSError, TimeoutError):
        raise PluginError("package_unavailable") from None


TEMPLATE = """import json
import sys
import math
from decimal import Decimal, DecimalException

TOOL = {tool}
SCHEMA = {{'type':'object','properties':{{'text':{{'type':'string','maxLength':10000}}}},
          'required':['text'],'additionalProperties':False}}

def unique_object(pairs):
    value={{}}
    for key,item in pairs:
        if key in value:
            raise ValueError('duplicate JSON key')
        value[key]=item
    return value

def integer(raw):
    if len(raw)>80:
        raise ValueError('integer limit')
    value=int(raw)
    if value.bit_length()>256:
        raise ValueError('integer limit')
    return value

def finite_float(raw):
    if len(raw)>80:
        raise ValueError('number limit')
    number=float(raw)
    if not math.isfinite(number):
        raise ValueError('nonfinite number')
    try:
        if Decimal(raw)!=Decimal(str(number)):
            raise ValueError('number would lose precision')
    except DecimalException:
        raise ValueError('invalid number') from None
    return number

def reject_constant(raw):
    raise ValueError('nonfinite number')

def strict_json(raw):
    if len(raw)>32000:
        raise ValueError('input limit')
    value=json.loads(raw,object_pairs_hook=unique_object,parse_int=integer,
                     parse_float=finite_float,parse_constant=reject_constant)
    json.dumps(value,ensure_ascii=False,allow_nan=False).encode('utf-8')
    return value

def run(request):
    method=request.get('method')
    if method=='initialize':
        return {{'protocolVersion':'2025-11-25','capabilities':{{'tools':{{}}}},
                'serverInfo':{{'name':{name},'version':{version}}}}}
    if method=='tools/list':
        return {{'tools':[{{'name':TOOL,'description':'Local text utility','inputSchema':SCHEMA}}]}}
    if method=='tools/call':
        p=request.get('params',{{}})
        a=p.get('arguments',{{}})
        if p.get('name')!=TOOL or set(a)!={{'text'}} or not isinstance(a['text'],str) or len(a['text'])>10000:
            raise ValueError('invalid arguments')
        source=a['text']
        if TOOL=='word_count':
            result=str(len(source.split()))
        elif TOOL=='normalize_text':
            result=' '.join(source.split())
        else:
            result=json.dumps(strict_json(source),ensure_ascii=False,indent=2,allow_nan=False)
        if len(result)>20000:
            raise ValueError('output limit')
        return {{'content':[{{'type':'text','text':result}}]}}
    raise ValueError('unknown method')

while True:
    line=sys.stdin.buffer.readline(32001)
    if not line:
        break
    request_id=None
    try:
        if len(line)>32000:
            raise ValueError('input limit')
        request=strict_json(line)
        if not isinstance(request,dict) or request.get('jsonrpc')!='2.0':
            raise ValueError('invalid request')
        if 'id' not in request:
            continue
        request_id=request['id']
        if type(request_id) not in (int,str):
            raise ValueError('invalid id')
        out={{'jsonrpc':'2.0','id':request_id,'result':run(request)}}
    except (ValueError,KeyError,TypeError,AttributeError,RecursionError):
        out={{'jsonrpc':'2.0','id':request_id if type(request_id) in (int,str) else None,
              'error':{{'code':-32602,'message':'invalid request'}}}}
    print(json.dumps(out,ensure_ascii=False,allow_nan=False),flush=True)
    if len(line)>32000:
        break

"""


def make_template(name, version, tool):
    if (not isinstance(name,str) or not NAME.fullmatch(name)
            or not isinstance(version,str) or not VERSION.fullmatch(version)
            or tool not in ("word_count","normalize_text","json_format")):
        raise PluginError("invalid_factory_template")
    source = TEMPLATE.format(tool=repr(tool), name=repr(name), version=repr(version))
    manifest = {"manifest_version":"0.2","name":name,"version":version,
                "description":"Colab Super local text utility","author":{"name":"Colab Super Factory"},
                "server":{"type":"python","entry_point":"server/main.py",
                          "mcp_config":{"command":"python3","args":["${__dirname}/server/main.py"]}},
                "tools":[{"name":tool,"description":"Local text utility"}]}
    contents = {"manifest.json":json.dumps(manifest,sort_keys=True).encode(),
                "server/main.py":source.encode()}
    archive = io.BytesIO()
    with zipfile.ZipFile(archive,"w",compression=zipfile.ZIP_DEFLATED) as bundle:
        for name, data in contents.items():
            row=zipfile.ZipInfo(name,date_time=(1980,1,1,0,0,0))
            row.compress_type=zipfile.ZIP_DEFLATED
            row.external_attr=0o100644 << 16
            bundle.writestr(row,data)
    result=archive.getvalue()
    inspect_bundle(result)
    return result

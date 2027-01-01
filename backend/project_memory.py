"""Bounded, deterministic retrieval from a trusted pinned project.

No embeddings service, executable indexing, working-tree reads, or untrusted
paths. Context is reference data; callers must not execute source instructions.
"""
import ast
import hashlib
import json
import re
from pathlib import Path

from aiohttp import web
from .agent_review import _files, _git
from .log_redaction import redact

MAX_FILES = 48
MAX_SCAN_BYTES = 192000
MAX_FILE_BYTES = 24000
MAX_CONTEXT_BYTES = 4200
MAX_HITS = 5
MAX_DECISIONS = 5
MAX_SAVED_SPECS = 20

_SENSITIVE = re.compile(r"(?i)(?:kgat_|github_pat_|gh[pousr]_|sk-)[a-z0-9_-]{10,}|-----BEGIN .*PRIVATE KEY-----")

_LITERAL_SECRET = re.compile(
    r"(?im)\b[A-Za-z0-9_]*(?:password|passwd|api[_-]?key|access[_-]?token|auth[_-]?token|"
    r"private[_-]?key|client[_-]?secret|secret)[A-Za-z0-9_]*\s*[:=]\s*['\"][^'\"\r\n]{4,}['\"]"
)


def safe_text(text):
    return (redact(text) == text and not _SENSITIVE.search(text) and not _LITERAL_SECRET.search(text)
            and not re.search(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f\u202a-\u202e\u2066-\u2069]",text))


# Small deterministic bilingual query expansion, no external embedding service.
_CONCEPTS = {
    "تسجيل": {"login", "auth", "signin"}, "الدخول": {"login", "auth"},
    "جلسة": {"session", "epoch"}, "الجلسة": {"session", "epoch"},
    "ذاكرة": {"memory", "storage", "cache"}, "الذاكرة": {"memory", "storage", "cache"},
    "اختبار": {"test", "verify"}, "الاختبارات": {"test", "verify"},
    "نموذج": {"model", "provider"}, "النموذج": {"model", "provider"},
    "مشروع": {"project"}, "المشروع": {"project"},
    "حفظ": {"save", "persist", "storage"}, "ملفات": {"files", "path"},
}


def words(value):
    value = re.sub(r"([a-z0-9])([A-Z])", r"\1 \2", value)
    found={x.casefold() for x in re.findall(r"[^\W_]+", value, re.UNICODE) if len(x)>=2}
    expanded=set(found)
    for token in found:
        expanded.update(_CONCEPTS.get(token,()))
    return expanded


# Generic product/safety words must not make an unrelated prior application
# appear relevant. Source retrieval still permits searches for these concepts.
_DECISION_STOP_WORDS={"the","and","app","application","build","create","offline","online",
    "no","without","user","feature","features","project","local","locally","works",
    "account","network","require","new","first","launch","should","must","please",
    "تطبيق","التطبيق","مشروع","المشروع","محلي","محلية","بدون","جديد"}


def symbols(path, text):
    found, deps = [], []
    if path.endswith(".py"):
        try:
            parsed = ast.parse(text)
            for node in ast.walk(parsed):
                if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)):
                    found.append((node.name, node.lineno))
                elif isinstance(node, ast.Import):
                    deps.extend(alias.name for alias in node.names)
                elif isinstance(node, ast.ImportFrom):
                    deps.append("."*node.level + (node.module or ""))
        except (SyntaxError, ValueError):
            pass
    if not found:
        for line_no, line in enumerate(text.splitlines(), 1):
            match = re.search(r"\b(?:class|enum|interface|struct|def|function|func|fun|mixin|extension)\s+([A-Za-z_][\w]*)", line)
            if not match and path.endswith(".dart"):
                match = re.match(r"\s*(?:Future<[^>]+>|[A-Za-z_]\w*(?:\?)?)\s+([A-Za-z_]\w*)\s*\([^;]*\)\s*(?:async\s*)?(?:\{|=>)", line)
            if match:
                found.append((match.group(1), line_no))
            dependency = re.match(r"\s*(?:import|export|require)\s+['\"]([^'\"]{1,120})['\"]", line)
            if dependency:
                deps.append(dependency.group(1))
    symbols_out = [{"name": name[:80], "line": line}
                   for name, line in sorted(set(found), key=lambda pair: (pair[1],pair[0]))[:40]]
    return symbols_out, list(dict.fromkeys(x[:120] for x in deps if x))[:24]


def excerpt(text, line, cap=520):
    rows = text.splitlines()
    start = max(0, line-2)
    snippet = "\n".join(rows[start:start+5])
    # UTF-8 byte bound; do not split a multibyte character into invalid JSON.
    return snippet.encode()[:cap].decode("utf-8", errors="ignore")


class ProjectMemory:
    def __init__(self, agent):
        self.agent = agent
        self.agent.db.execute(
            "CREATE TABLE IF NOT EXISTS project_memory_specs("
            "scope TEXT NOT NULL, id TEXT NOT NULL, updated INTEGER NOT NULL, data TEXT NOT NULL,"
            "PRIMARY KEY(scope,id))")

    def record_approved(self, plan):
        # Called in the same transaction as explicit approval. Store only the
        # approved specification, never auth, tokens, raw messages or execution grants.
        data={"title":plan["proposal"]["title"],"requirements":plan["proposal"]["requirements"],
              "acceptance":plan["proposal"]["acceptance"],"source":"owner_approved_spec"}
        encoded=json.dumps(data,ensure_ascii=False)
        if len(encoded.encode())>9600 or not safe_text(encoded):
            return False
        self.agent.db.execute("INSERT OR REPLACE INTO project_memory_specs VALUES(?,?,?,?)",
                              (self.agent.scope,plan["id"],plan["updated"],encoded))
        self.agent.db.execute("DELETE FROM project_memory_specs WHERE scope=? AND id NOT IN "
            "(SELECT id FROM project_memory_specs WHERE scope=? ORDER BY updated DESC,id LIMIT ?)",
            (self.agent.scope,self.agent.scope,MAX_SAVED_SPECS))
        return True

    def decisions(self, query):
        terms=words(query)-_DECISION_STOP_WORDS
        found=[]
        for key,updated,raw in self.agent.db.execute(
                "SELECT id,updated,data FROM project_memory_specs WHERE scope=? ORDER BY updated DESC,id LIMIT ?",
                (self.agent.scope,MAX_SAVED_SPECS)):
            if not safe_text(raw):
                continue
            value=json.loads(raw)
            score=len(terms & (words(" ".join([value["title"],*value["requirements"]]))-_DECISION_STOP_WORDS))
            if score:
                found.append(dict(id=key,updated=updated,title=value["title"],
                                  requirements=value["requirements"][:4],score=score,
                                  source="owner_approved_spec",authorization=False))
        return sorted(found,key=lambda x:(-x["score"],-x["updated"],x["id"]))[:MAX_DECISIONS]

    async def search(self, query, *, budget=MAX_CONTEXT_BYTES):
        # The caller has authenticated/pinned the exact project/epoch. The
        # memory cannot choose roots, revisions or destinations from input.
        review = self.agent.review
        if (not isinstance(query,str) or not query.strip() or len(query.encode()) > 3200
                or not safe_text(query) or type(budget) is not int or not 512 <= budget <= MAX_CONTEXT_BYTES):
            raise web.HTTPBadRequest()
        decisions=self.decisions(query)
        selected_decisions=[]
        for decision in decisions:
            if len(json.dumps({"hits":[],"decisions":selected_decisions+[decision]},ensure_ascii=False).encode())>budget//2:
                break
            selected_decisions.append(decision)
        truncated_decisions=len(selected_decisions)<len(decisions)
        if not (review.root and review.branch and review.commit):
            return dict(commit=None, scanned=0, skipped=0, truncated=truncated_decisions,
                        bytes=len(json.dumps({"hits":[],"decisions":selected_decisions},ensure_ascii=False).encode()),
                        hits=[],decisions=selected_decisions,reason="new_project_no_repository")
        root = Path(review.root)
        # Pin was checked before this read. Read exact commit again; name and
        # blob id derive only from the trusted tree, never a model/user path.
        raw = await _git(root, "ls-tree", "-rz", "-l", review.commit)
        candidates = []
        for row in raw.split(b"\0"):
            if not row or not list(_files(row+b"\0")):
                continue
            meta,_,path = row.partition(b"\t")
            parts=meta.split()
            if len(parts)!=4 or not parts[3].isdigit() or not re.fullmatch(rb"[a-f0-9]{40}",parts[2]):
                continue
            name=path.decode("utf-8",errors="replace")
            size=int(parts[3])
            candidates.append((name,parts[2].decode(),size))
        query_words = words(query)
        # Prefer paths/symbol-bearing source over build output/tests; never
        # promise exhaustive coverage when budgets cut the traversal.
        candidates.sort(key=lambda x: (
            -len(words(x[0]) & query_words),
            Path(x[0]).suffix.lower() not in {".py",".dart",".js",".ts",".kt",".swift"},
            x[0],
        ))
        scanned=skipped=used=0
        hits=[]
        for name,oid,size in candidates[:MAX_FILES]:
            if size <= 0 or size>MAX_FILE_BYTES or used+size>MAX_SCAN_BYTES:
                skipped+=1
                continue
            used+=size
            data=await _git(root,"cat-file","blob",oid)
            if len(data)!=size:
                raise web.HTTPConflict()
            scanned+=1
            try:
                source=data.decode("utf-8")
            except UnicodeError:
                skipped+=1
                continue
            if not safe_text(source):
                skipped+=1
                continue
            syms,deps=symbols(name,source)
            path_score=len(query_words & words(name))
            symbol_scores=[(len(query_words & words(x["name"])),x) for x in syms]
            symbol_score=sum(score for score,_ in symbol_scores)
            dep_score=len(query_words & words(" ".join(deps)))
            content_score=len(query_words & words(source))
            score=4*path_score+3*symbol_score+2*dep_score+content_score
            if not score:
                continue
            top=sorted(symbol_scores,key=lambda p:(-p[0],p[1]["line"]))[:3]
            matched_line=top[0][1]["line"] if top and top[0][0] else next(
                (i for i,line in enumerate(source.splitlines(),1) if query_words & words(line)),1)
            row=dict(path=name,sha256=hashlib.sha256(data).hexdigest(),
                     symbols=[item for _,item in top] or syms[:3],
                     dependencies=deps[:6],line=matched_line,
                     excerpt=excerpt(source,matched_line),score=score)
            hits.append(row)
        hits.sort(key=lambda x:(-x["score"],x["path"]))
        output=[]; truncated=truncated_decisions or len(candidates)>MAX_FILES or skipped>0 or len(hits)>MAX_HITS
        for hit in hits[:MAX_HITS]:
            if len(json.dumps({"hits":output+[hit],"decisions":selected_decisions},ensure_ascii=False).encode())>budget:
                truncated=True
                break
            output.append(hit)
        return dict(commit=review.commit, scanned=scanned, skipped=skipped,
                    truncated=truncated,bytes=len(json.dumps({"hits":output,"decisions":selected_decisions},ensure_ascii=False).encode()),
                    hits=output,decisions=selected_decisions,reason=None)

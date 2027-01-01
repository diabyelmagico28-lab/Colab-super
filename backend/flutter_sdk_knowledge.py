"""Small version-bound factory API catalog, not model-generated instructions.

Metadata verified against the installed official Flutter 3.44.0 SDK.
Migration pairs: https://docs.flutter.dev/release/breaking-changes/3-19-deprecations#texttheme
No SDK download, network lookup, private project data, or inference on mobile.
"""
import hashlib
import json
import re
from pathlib import Path

SDK_VERSION = "3.44.0"
DART_VERSION = "3.12.0"
SDK_REVISION = "559ffa3f75e7402d65a8def9c28389a9b2e6fe42"
SDK_FILES = {
    "packages/flutter/lib/src/material/text_theme.dart": "2854de4e67eaad9789c501ebc14525e82b9bc6b1c1df65d242188bb65f0a5b7d",
    "packages/flutter_test/lib/src/finders.dart": "6caf9b9f7e92fad6c5b075136c86f07b1b143d60915b8bcc79f6a9522453bcf0",
    "packages/flutter_test/lib/src/matchers.dart": "23bf388c61369af8e9b90fed53e305a9600815736f54cd055ffe55032a70de68",
}
TEXT_THEME_MIGRATIONS = {
    "headline1":"displayLarge","headline2":"displayMedium","headline3":"displaySmall",
    "headline4":"headlineMedium","headline5":"headlineSmall","headline6":"titleLarge",
    "subtitle1":"titleMedium","subtitle2":"titleSmall","bodyText1":"bodyLarge",
    "bodyText2":"bodyMedium","caption":"bodySmall","button":"labelLarge","overline":"labelSmall",
}


def verify_target_metadata(metadata):
    return (isinstance(metadata,dict) and metadata.get("frameworkVersion")==SDK_VERSION
            and metadata.get("frameworkRevision")==SDK_REVISION
            and metadata.get("dartSdkVersion")==DART_VERSION)


def verify_installed_sdk(sdk):
    """Trusted runner only: reject catalog/version mismatch; no shell."""
    root=Path(sdk)
    try:
        metadata=json.loads((root/"bin/cache/flutter.version.json").read_text())
        if not verify_target_metadata(metadata):
            return False
        for path,expected in SDK_FILES.items():
            with (root/path).open("rb") as f:
                if hashlib.file_digest(f,"sha256").hexdigest()!=expected:return False
    except (OSError,ValueError,TypeError):
        return False
    return True


def guidance(kind, *, source=""):
    """Static trusted guidance, not user-controlled text or proof of validity."""
    if kind not in {"app","test","independent","repair"}:return ""
    prefix=f" Target SDK: Flutter {SDK_VERSION}, Dart {DART_VERSION}; use APIs available in this target, not earlier versions."
    if kind in {"test","independent"}:
        return prefix+" findsOneWidget expects a Finder, not a Widget or Element. Use find.byKey or find.text directly; never pass .evaluate().first.widget to a Finder matcher. For nested text use find.descendant(of: finder, matching: finder, matchRoot: true)."
    if kind=="app":
        pairs=TEXT_THEME_MIGRATIONS.items()
    else:
        # Selection is based on existing source tokens; no source text is
        # injected as instructions, and the bounded map is the sole output.
        pairs=[(old,new) for old,new in TEXT_THEME_MIGRATIONS.items()
               if re.search(r"\btextTheme\s*\.\s*"+old+r"\b",source)]
    migrations="; ".join(f"{old} -> {new}" for old,new in pairs)
    if migrations:
        prefix+=" Removed TextTheme APIs and their supported replacements: "+migrations+". Use the replacements, not old names."
    return prefix


def _code_mask(source):
    """Conservative Dart lexical mask; never consider comments/string data."""
    out=list(source);i=0
    while i<len(source):
        start=i
        if source.startswith("//",i):
            end=source.find("\n",i)
            i=len(source) if end<0 else end
        elif source.startswith("/*",i):
            depth=1;i+=2
            while i<len(source) and depth:
                if source.startswith("/*",i):depth+=1;i+=2
                elif source.startswith("*/",i):depth-=1;i+=2
                else:i+=1
        elif source[i] in ("'",'"'):
            quote=source[i]*3 if source.startswith(source[i]*3,i) else source[i]
            i+=len(quote)
            while i<len(source):
                if source.startswith(quote,i):i+=len(quote);break
                if source[i]=="\\":i+=2
                else:i+=1
        else:i+=1;continue
        for k in range(start,min(i,len(source))):
            if out[k]!="\n":out[k]=" "
    return "".join(out)


def safe_sdk_migration(before,after):
    """Validate a real compiler candidate; never generate a blind replacement."""
    if not isinstance(before,str) or not isinstance(after,str) or before==after or max(len(before),len(after))>16000:
        return False
    pattern=re.compile(r"\btextTheme\s*\.\s*([A-Za-z_]\w*)")
    a=list(pattern.finditer(_code_mask(before)));b=list(pattern.finditer(_code_mask(after)))
    if not a or len(a)!=len(b):return False
    prev_a=prev_b=changes=0
    for x,y in zip(a,b):
        ix,ex=x.span(1);iy,ey=y.span(1)
        if before[prev_a:ix]!=after[prev_b:iy]:return False
        if x[1]!=y[1]:
            if TEXT_THEME_MIGRATIONS.get(x[1])!=y[1]:return False
            changes+=1
        prev_a=ex;prev_b=ey
    return 0<changes<=8 and before[prev_a:]==after[prev_b:]


def invalid_finder_matcher(source):
    """Reject known type-invalid matcher expressions; not a general Dart parser."""
    code=_code_mask(source)
    for start in re.finditer(r"\bexpect(?:Later)?\s*\(",code):
        depth=0;sep=None;end=None
        for i in range(start.end(),min(len(code),start.end()+2000)):
            char=code[i]
            if char in "([{":depth+=1
            elif char in ")]}":
                if char==")" and depth==0:
                    end=i;break
                depth-=1
                if depth<0:break
            elif char=="," and depth==0 and sep is None:sep=i
        if sep is None or end is None:continue
        first=code[start.end():sep]
        second=code[sep+1:end].lstrip()
        if not re.match(r"finds(?:OneWidget|Nothing|Widgets|NWidgets|AtLeastNWidgets|AtMostNWidgets)\b",second):
            continue
        if (re.search(r"\.\s*evaluate\s*\(",first) or
            re.search(r"\.\s*(?:widget|widgetList|element|elementList|state|renderObject)\s*(?:\b|<)",first)):
            return True
    return False

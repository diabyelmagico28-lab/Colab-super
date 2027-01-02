"""Strict bounded JSON Schema subset; no remote references, regex or evaluation."""
import json
import math

from .plugin_remote import PluginError

TYPES = {"object", "array", "string", "boolean", "integer", "number", "null"}
ANNOTATIONS = {"title", "description", "default", "examples", "readOnly", "writeOnly",
               "deprecated", "$schema"}
KEYS = ANNOTATIONS | {"type", "properties", "required", "additionalProperties", "items",
                      "minItems", "maxItems", "minLength", "maxLength",
                      "minProperties", "maxProperties", "minimum", "maximum",
                      "exclusiveMinimum", "exclusiveMaximum", "enum", "const"}


def _finite(value):
    return ((type(value) is int and value.bit_length() <= 256)
            or (type(value) is float and math.isfinite(value)))


def _bad():
    raise PluginError("unsupported_argument_schema")


def check_schema(schema, depth=0):
    if (not isinstance(schema, dict) or depth > 12 or set(schema) - KEYS):
        _bad()
    kind = schema.get("type")
    kinds = kind if isinstance(kind, list) else [kind] if kind is not None else []
    if any(not isinstance(k, str) or k not in TYPES for k in kinds) or len(set(kinds)) != len(kinds):
        _bad()
    props = schema.get("properties", {})
    if not isinstance(props, dict) or len(props) > 128:
        _bad()
    for name, subschema in props.items():
        if not isinstance(name, str) or len(name) > 128:
            _bad()
        check_schema(subschema, depth+1)
    required = schema.get("required", [])
    if (not isinstance(required, list) or not all(isinstance(x, str) for x in required)
            or len(set(required)) != len(required)):
        _bad()
    extra = schema.get("additionalProperties", True)
    if not isinstance(extra, bool):
        check_schema(extra, depth+1)
    if "items" in schema:
        check_schema(schema["items"], depth+1)
    for key in ("minItems","maxItems","minLength","maxLength","minProperties","maxProperties"):
        if key in schema and (type(schema[key]) is not int or not 0 <= schema[key] <= 16384):
            _bad()
    for key in ("minimum", "maximum", "exclusiveMinimum", "exclusiveMaximum"):
        if key in schema and (not _finite(schema[key])):
            _bad()
    if "enum" in schema and (not isinstance(schema["enum"], list) or not 0 < len(schema["enum"]) <= 128):
        _bad()


def _type(value, kind):
    return {"object": type(value) is dict, "array": type(value) is list,
            "string": type(value) is str, "boolean": type(value) is bool,
            "integer": type(value) is int, "number": type(value) in (int,float),
            "null": value is None}[kind]


def _equal(left, right):
    return json.dumps(left, sort_keys=True, allow_nan=False) == json.dumps(right, sort_keys=True, allow_nan=False)


def _valid(value, schema, depth=0):
    if depth > 24:
        return False
    kind = schema.get("type")
    if kind is not None and not any(_type(value,k) for k in ([kind] if isinstance(kind,str) else kind)):
        return False
    if "const" in schema and not _equal(value,schema["const"]):
        return False
    if "enum" in schema and not any(_equal(value,v) for v in schema["enum"]):
        return False
    if isinstance(value, dict):
        props, required = schema.get("properties", {}), schema.get("required", [])
        extra = schema.get("additionalProperties",True)
        if not schema.get("minProperties",0) <= len(value) <= schema.get("maxProperties",16384):
            return False
        if set(required) - value.keys():
            return False
        for k,v in value.items():
            child = props.get(k, extra)
            if child is False or not _valid(v, child if child is not True else {}, depth+1):
                return False
    if isinstance(value, list):
        if not schema.get("minItems",0) <= len(value) <= schema.get("maxItems",16384):
            return False
        if not all(_valid(v, schema.get("items",{}),depth+1) for v in value):
            return False
    if isinstance(value,str):
        if not schema.get("minLength",0) <= len(value) <= schema.get("maxLength",16384):
            return False
    if type(value) in (int,float):
        if not _finite(value):
            return False
        for key, test in (("minimum", lambda b:value>=b), ("maximum", lambda b:value<=b),
                          ("exclusiveMinimum",lambda b:value>b), ("exclusiveMaximum",lambda b:value<b)):
            if key in schema and not test(schema[key]):
                return False
    return True


def validate_arguments(args, schema):
    check_schema(schema)
    if not _valid(args, schema):
        raise PluginError("arguments_do_not_match_schema")

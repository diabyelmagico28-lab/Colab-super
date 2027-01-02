"""The home chat has no agent, rendering, browser or tool instructions."""
import json

import aiohttp

from .providers import ProviderError


SYSTEM = (
    "أنت مساعد المحادثة العامة في Colab Super. أجب بلغة المستخدم بوضوح. "
    "استخدم Markdown وكتل الكود عند الحاجة. لا تملك أدوات تنفيذ أو وصولًا "
    "إلى ملفات أو متصفح. لا تدّع تنفيذ أي إجراء ولا تُصدر أوامر أدوات."
)


def upstream(provider, messages, *, system=SYSTEM, schema=None, output_limit=None):
    if schema is not None and provider.kind not in ("llama", "ollama"):
        raise ProviderError()
    if output_limit is not None and (schema is None or type(output_limit) is not int or not 32 <= output_limit <= 2048):
        raise ProviderError()
    if provider.kind == "gemini":
        return ":streamGenerateContent?alt=sse", {
            "systemInstruction": {"parts": [{"text": system}]},
            "contents": [{"role": "model" if m["role"] == "assistant" else "user",
                          "parts": [{"text": m["content"]}]} for m in messages],
            "generationConfig": {"maxOutputTokens": 2048},
        }
    common = {"model": provider.model, "stream": True,
              "messages": [{"role": "system", "content": system}, *messages]}
    if provider.kind == "ollama":
        payload = dict(common, options={"num_predict": 2048}, keep_alive=getattr(provider, "keep_alive", 0))
        if schema is not None:
            payload["format"] = schema
            payload["options"]["temperature"] = 0
            if output_limit is not None:
                payload["options"]["num_predict"] = output_limit
        return "/chat", payload
    if provider.kind == "llama":
        payload = dict(common, max_tokens=min(2048,provider.context//3))
        if schema is not None:
            payload["response_format"] = {"type": "json_object", "schema": schema}
            payload["temperature"] = 0
            if output_limit is not None:
                payload["max_tokens"] = min(payload["max_tokens"], output_limit)
        return "/chat/completions", payload
    return "/chat/completions", dict(common, max_tokens=2048,
                                     provider={"allow_fallbacks": False})


def unpack(kind, data):
    if not isinstance(data, dict) or "error" in data:
        raise ProviderError()
    if kind == "gemini":
        items = data.get("candidates", [])
        if not items:
            if data.get("promptFeedback", {}).get("blockReason"):
                raise ProviderError()
            return "", None
        item = items[0]
        parts = item.get("content", {}).get("parts", [])
        if any("functionCall" in p for p in parts):
            raise ProviderError()
        text = "".join(p.get("text", "") for p in parts if not p.get("thought"))
        reason = item.get("finishReason")
    elif kind == "ollama":
        message = data.get("message", {})
        if message.get("tool_calls"):
            raise ProviderError()
        text = message.get("content", "")
        reason = (data.get("done_reason") or "stop") if data.get("done") else None
    else:
        items = data.get("choices", [])
        if not items:
            return "", None
        item = items[0]
        delta = item.get("delta", {})
        if delta.get("tool_calls") or delta.get("function_call"):
            raise ProviderError()
        text = delta.get("content") or ""
        reason = item.get("finish_reason")
    if not isinstance(text, str) or reason not in (None, "stop", "STOP", "length", "MAX_TOKENS"):
        raise ProviderError()
    return text, reason


async def stream_text(provider, client, messages, *, system=SYSTEM, schema=None, output_limit=None):
    """SSE is confined to the upstream hop. Ollama streams NDJSON."""
    path, payload = upstream(provider, messages, system=system, schema=schema, output_limit=output_limit)
    async with client.post(provider.base + path, json=payload, headers=provider.headers,
                           allow_redirects=False, read_bufsize=262144,
                           timeout=aiohttp.ClientTimeout(total=180, sock_read=60)) as response:
        if response.status != 200:
            if response.status in (401, 403):
                provider.verified = False
            raise ProviderError()
        async for raw in response.content:
            line = raw.decode().strip()
            if not line:
                continue
            if provider.kind != "ollama":
                if not line.startswith("data:"):
                    continue
                line = line[5:].strip()
                if line == "[DONE]":
                    return
            text, reason = unpack(provider.kind, json.loads(line))
            if text:
                yield text
            if reason in ("MAX_TOKENS", "length"):
                raise ProviderError()
            if reason:
                return
        # A broken upstream must never be mistaken for a complete reply.
        raise ProviderError()

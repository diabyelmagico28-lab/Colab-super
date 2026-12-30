"""Fixed upstream destinations. No credentials or provider errors in client events."""
import os
import re

import aiohttp


class ProviderError(Exception):
    pass


class Provider:
    def __init__(self, kind, key, model):
        if not re.fullmatch(r"[a-zA-Z0-9._:/-]{1,180}", model) or ".." in model:
            raise ValueError("invalid model ID")
        self.kind, self.key, self.model = kind, key, model
        self.verified = False
        self.context = 0
        self.devices = []
        self.tools = False
        if kind == "ollama":
            if model.lower().endswith((":cloud", "-cloud")):
                raise ValueError("Expected a locally installed model")
            self.base = "http://127.0.0.1:11434/api"
            self.headers = {}
        elif kind == "llama":
            self.base, self.headers = "", {}
        elif kind == "gemini":
            self.base = "https://generativelanguage.googleapis.com/v1beta/models/" + model
            self.headers = {"x-goog-api-key": key}
        else:
            self.base = "https://openrouter.ai/api/v1"
            self.headers = {"Authorization": "Bearer " + key}

    @classmethod
    def configured(cls):
        result = {}
        for name in ("gemini", "openrouter"):
            key = os.getenv(name.upper() + "_API_KEY", "").strip()
            model = os.getenv(name.upper() + "_MODEL", "").strip()
            if key and model:
                result[name] = cls(name, key, model)
        local = os.getenv("OLLAMA_MODEL", "").strip()
        if local:
            result["ollama"] = cls("ollama", "", local)
        return result

    def state(self):
        return dict(provider=self.kind, model=self.model, devices=self.devices,
                    contextTokens=self.context, nativeTools=self.tools,
                    status="ready" if self.verified else "offline")

    async def request(self, client, path, payload=None):
        try:
            async with client.request(
                "POST" if payload else "GET", self.base + path,
                headers=self.headers, json=payload, allow_redirects=False,
                timeout=aiohttp.ClientTimeout(total=30)
            ) as response:
                if response.status != 200:
                    if response.status in (401, 403):
                        self.verified = False
                    raise ProviderError()
                data = await response.json()
                if not isinstance(data, dict) or "error" in data:
                    raise ProviderError()
                return data
        except (aiohttp.ClientError, TimeoutError, ValueError, OSError) as exc:
            raise ProviderError() from exc

    async def verify(self, client):
        self.verified = False
        if self.kind == "ollama":
            data = await self.request(client, "/show", {"model": self.model})
            caps = data.get("capabilities") or []
            valid = ("completion" in caps and not data.get("remote_host")
                     and not data.get("remote_model") and bool(data.get("model_info")))
            self.tools = "tools" in caps
            self.context = next((v for k, v in (data.get("model_info") or {}).items()
                                 if k.endswith(".context_length") and type(v) is int), 0)
        elif self.kind == "gemini":
            data = await self.request(client, "")
            self.context = data.get("inputTokenLimit", 0)
            valid = data.get("name") == "models/" + self.model and (
                "generateContent" in data.get("supportedGenerationMethods", []))
        else:
            key = await self.request(client, "/key")
            catalog = await self.request(client, "/models")
            entry = next((m for m in catalog.get("data", [])
                          if isinstance(m, dict) and m.get("id") == self.model), {})
            valid = isinstance(key.get("data"), dict) and bool(entry)
            self.context = entry.get("context_length", 0)
            self.tools = "tools" in (entry.get("supported_parameters") or [])
        if type(self.context) is not int or self.context < 0:
            self.context = 0
        if not valid:
            raise ProviderError()
        self.verified = True

    async def generate(self, client, prompt):
        if not self.verified or self.kind == "ollama":
            raise ProviderError()
        try:
            if self.kind == "gemini":
                data = await self.request(client, ":generateContent", {
                    "contents": [{"role": "user", "parts": [{"text": prompt}]}],
                    "generationConfig": {"maxOutputTokens": 512}})
                text = "".join(p.get("text", "") for p in
                               data["candidates"][0]["content"]["parts"] if not p.get("thought"))
            else:
                data = await self.request(client, "/chat/completions", {
                    "model": self.model, "messages": [{"role": "user", "content": prompt}],
                    "max_tokens": 512, "provider": {"allow_fallbacks": False}})
                text = data["choices"][0]["message"]["content"]
            if not isinstance(text, str) or not text.strip():
                raise ProviderError()
            return text
        except (KeyError, IndexError, TypeError, AttributeError) as exc:
            raise ProviderError() from exc

import unittest
from unittest.mock import MagicMock
from backend.hub_api import search_public
from aiohttp import web


class Search(unittest.IsolatedAsyncioTestCase):
    async def test_public_query_does_not_install_or_forward_credentials(self):
        client = MagicMock()
        response = client.get.return_value.__aenter__.return_value
        response.status = 200
        response.json.return_value = [
            dict(
                id="org/example",
                sha="a" * 40,
                tags=["gguf", "ar", "license:mit"],
                pipeline_tag="text-generation",
                siblings=[dict(rfilename="test.Q4.gguf")],
            ),
            dict(id="other", siblings=[]),
        ]
        result = await search_public(client, "example")
        self.assertEqual(len(result), 1)
        self.assertEqual(result[0]["id"], "org/example")
        self.assertNotIn("headers", client.get.call_args.kwargs)
        with self.assertRaises(web.HTTPBadRequest):
            await search_public(client, "")

    async def test_invalid_metadata_cannot_reach_model_picker(self):
        client = MagicMock()
        response = client.get.return_value.__aenter__.return_value
        response.status = 200
        for model in (None, 42, "  "):
            with self.subTest(model=model):
                response.json.return_value = [dict(id=model, siblings=[dict(rfilename="a.gguf")])]
                with self.assertRaises(web.HTTPBadGateway):
                    await search_public(client, "example")

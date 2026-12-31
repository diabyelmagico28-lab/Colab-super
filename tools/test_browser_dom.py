"""Optional Chromium integration suite. All documents and requests are local fixtures."""

from pathlib import Path
import os
import unittest
from playwright.sync_api import sync_playwright

SCRIPT = (
    Path("native/AppDelegate.swift")
    .read_text()
    .split('let script = """')[1]
    .split('"""')[0]
    .replace("\\\\", "\\")
)
URL = "https://reader.invalid/start"


class DOM(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.driver = sync_playwright().start()
        cls.browser = cls.driver.chromium.launch(executable_path=os.getenv("CHROMIUM_BINARY"))
        cls.page = cls.browser.new_page()
        cls.page.route(
            "**/*",
            lambda route: route.fulfill(
                status=200, content_type="text/html", body='<html lang="en"><body></body></html>'
            ),
        )
        cls.page.goto(URL)

    @classmethod
    def tearDownClass(cls):
        cls.browser.close()
        cls.driver.stop()

    def step(self, action, value=""):
        return self.page.evaluate("async ([action,value,expected])=>{" + SCRIPT + "}", [action, value, URL])

    def test_private_editable_descendant_not_read(self):
        self.page.set_content(
            '<p>normal</p><p>hidden <span contenteditable="true">private draft</span></p>'
        )
        self.assertEqual(self.step("read"), "normal")

    def test_hidden_and_aria_hidden_not_read(self):
        self.page.set_content(
            '<p>visible</p><p aria-hidden="true">private</p><p style="opacity:0">hidden</p>'
        )
        self.assertEqual(self.step("read"), "visible")

    def test_no_write_to_private_search(self):
        self.page.set_content('<input type=search autocomplete="one-time-code">')
        self.assertIsNone(self.step("type", "sample"))
        self.assertEqual(self.page.locator("input").input_value(), "")

    def test_nested_hidden_text_is_not_included(self):
        self.page.set_content('<p>news</p><p>public <span style="opacity:0">private</span></p>')
        self.assertNotIn("private", self.step("read"))

    def test_scroll_does_not_report_success_without_movement(self):
        self.page.set_content("<p>short</p>")
        self.assertIsNone(self.step("scroll"))

    def test_visible_actions_and_changed_document(self):
        self.page.set_content(
            '<input type=search><p>news</p><a href="/next" onclick="this.textContent=1;return false">link</a>'
        )
        self.assertEqual(self.step("type", "sample"), "ok")
        self.assertEqual(self.step("click", "https://reader.invalid/next"), "ok")
        self.assertEqual(self.page.locator("a").inner_text(), "1")
        self.page.evaluate("history.pushState({},'', '/changed')")
        try:
            self.assertIsNone(self.step("read"))
        finally:
            self.page.evaluate("history.replaceState({},'', '/start')")

    def test_only_visible_public_links_and_no_credentials(self):
        import json

        self.page.set_content(
            '<a href="/news">خبر</a><a href="/news">duplicate</a><a href="/logout">Out</a><a href="/?token=bad">Bad</a><a href="https://other.invalid/">external</a><a hidden href="/hidden">H</a>'
        )
        self.assertEqual(json.loads(self.step("links")), [["https://reader.invalid/news", "خبر"]])
        calls = []

        def article(route):
            calls.append(route.request.all_headers())
            route.fulfill(
                content_type="text/html",
                body='<main><p>source</p><form><p>private</p></form><script>window.changed=true</script><img src="/side"></main>',
            )

        self.page.context.add_cookies([dict(name="lab", value="fixture", url=URL)])
        self.page.route("**/news", article)
        try:
            self.assertEqual(self.step("article", "https://reader.invalid/news"), "source")
            self.assertEqual(len(calls), 1)
            self.assertFalse({"cookie", "referer", "authorization"} & set(calls[0]))
            self.assertIsNone(self.step("article", "https://reader.invalid/logout"))
            self.assertFalse(self.page.evaluate("!!window.changed"))
        finally:
            self.page.unroute("**/news")
            self.page.context.clear_cookies()

    def test_reject_redirect_and_oversize(self):
        self.page.set_content('<a href="/oversize">big</a><a href="/redirect">jump</a>')
        self.page.route(
            "**/oversize", lambda r: r.fulfill(content_type="text/html", body="<p>" + "n" * 300000 + "</p>")
        )
        self.page.route(
            "**/redirect", lambda r: r.fulfill(status=302, headers={"location": "https://other.invalid/"})
        )
        self.assertIsNone(self.step("article", "https://reader.invalid/oversize"))
        from playwright.sync_api import Error

        with self.assertRaises(Error):
            self.step("article", "https://reader.invalid/redirect")


if __name__ == "__main__":
    unittest.main(verbosity=2)

"""Browser decisions over bounded inputs. No URLs fetched and no scripts supplied by the server."""

import re
from aiohttp import web


def decide(data, epoch):
    if data.get("epoch") != epoch:
        raise web.HTTPConflict()
    action = data.get("action")
    if action == "research":
        return mission(data, epoch)
    if (
        set(data) != {"epoch", "profile", "step", "action", "text"}
        or data["profile"] != "browser-chat"
        or not isinstance(data["step"], str)
        or not re.fullmatch("[0-9a-f]{32}", data["step"])
        or not isinstance(action, str)
        or action not in ("open", "search", "scroll", "read", "click", "type", "summary")
    ):
        raise web.HTTPForbidden()
    text = data["text"]
    if not isinstance(text, str) or len(text) > 6000 or (action != "summary" and text):
        raise web.HTTPBadRequest()
    result = dict(step=data["step"], action=action, epoch=epoch)
    if action == "summary":
        # Extractive only: no tool decisions derived from page content.
        sentences = re.split(r"\n+|(?<=[.!؟])\s+", text)
        lines = [s.strip() for s in sentences if len(s.strip()) > 24]
        if not lines:
            raise web.HTTPUnprocessableEntity()
        result["summary"] = "\n".join(dict.fromkeys(lines[:4]))[:900]
    return result


def mission(d, epoch):
    """Rank approved link indices only. The browser retains the actual URLs."""
    if d.get("epoch") != epoch:
        raise web.HTTPConflict()
    if (
        set(d) != {"action", "epoch", "step", "profile", "goal", "titles"}
        or d.get("profile") != "browser-chat"
    ):
        raise web.HTTPForbidden()
    titles = d["titles"]
    goal = d["goal"]
    if (
        not isinstance(d["step"], str)
        or not re.fullmatch("[a-f0-9]{32}", d["step"])
        or not isinstance(goal, str)
        or not 1 <= len(goal.strip()) <= 200
        or not isinstance(titles, list)
        or not 1 <= len(titles) <= 10
        or not all(isinstance(t, str) and len(t) <= 160 for t in titles)
    ):
        raise web.HTTPBadRequest()
    keywords = set(re.findall(r"\w+", goal.casefold()))
    if not keywords:
        raise web.HTTPBadRequest()
    order = sorted(
        range(len(titles)),
        key=lambda i: -len(keywords.intersection(re.findall(r"\w+", titles[i].casefold()))),
    )
    return dict(action="research", epoch=epoch, step=d["step"], order=order[:3])

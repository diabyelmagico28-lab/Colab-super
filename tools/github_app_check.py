"""Offline checks only. Never print config values or contact GitHub."""
import os
import re
from urllib.parse import urlencode

REPO = "diabyelmagico28-lab/Colab-super"
REGISTER = "https://github.com/settings/apps/new?" + urlencode({
    "name": "Colab-Super-diaby28",
    "url": "https://github.com/" + REPO,
    "public": "false", "webhook_active": "false",
    "contents": "read", "actions": "read",
})


def main(env=None):
    env = os.environ if env is None else env
    fields = {
        "COLAB_GITHUB_CLIENT_ID": r"[A-Za-z0-9_.-]{4,100}",
        "COLAB_GITHUB_CLIENT_SECRET": r"\S+",
        "COLAB_REVIEW_PROJECT": r"\S(?:[^\r\n]*\S)?",
        "COLAB_AGENT_ACCESS": r"write",
    }
    bad = [key for key, pattern in fields.items() if not re.fullmatch(pattern, env.get(key, ""))]
    print("Registration form only (enable Device Flow manually):", REGISTER)
    if bad:
        print("Missing or invalid:", ", ".join(bad))
        return 2
    print("Local fields present. App, credentials, installation and permissions NOT verified.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

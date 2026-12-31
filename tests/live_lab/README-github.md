# GitHub live lab (isolated, opt-in)

This test-only harness exercises the GitHub REST API lifecycle in an **independent lab repository**, not the Colab Super production delivery UI or engine. It is never imported by the app and is not automatically dispatched. Fixture-transport tests are **unit tests, not live acceptance**.

## Offline checks

From the project root:

```sh
python -m unittest discover -s tests/live_lab -p test_github_live_lab.py -v
python tests/live_lab/github_live_lab.py
```

Without `RUN_LIVE_TESTS=1`, the second command prints **SKIPPED** and does not read credentials or open any network connection. A SKIPPED exit 0 is not evidence of successful live GitHub testing.

## Opt-in credentials and settings

Set secrets in a private environment or secret manager before running; **do not paste a token into a command, notebook, repository, chat, or CI log**. Only `GITHUB_TEST_TOKEN` is supported; the production/CI `GITHUB_TOKEN` is deliberately ignored. Prefer an expiring fine-grained PAT restricted to the **isolated private test repository**. Metadata read and Contents read are sufficient for read-only checks. Contents write is needed for temporary branch and fixture commits, Actions read/write for explicit dispatch. Creating/deleting repositories requires additional administration permissions; prefer an existing dedicated lab and avoid giving repository-wide administration permission just for this test. Never scope the token to the primary Colab-super repository. Revoke the lab token afterward.

Flags must be exactly `1`:

| Variable | Effect |
| --- | --- |
| RUN_LIVE_TESTS | enables the live script |
| GITHUB_TEST_REPO | existing `owner/repo`, only this repo; optional for creation |
| ALLOW_CREATE_TEST_REPO | when no existing target, may create a unique private repo (requires write flag too) |
| ALLOW_LIVE_GITHUB_WRITE | enables one disposable branch and one fixture file commit; otherwise read-only |
| ALLOW_LIVE_GITHUB_WORKFLOW | allows dispatch of the exact inert manual workflow fixture; otherwise skipped |
| DELETE_CREATED_LAB_REPO | allows deletion of the private repo created **in this invocation**; requires write flag and verified branch cleanup |

Example read-only invocation, using the already configured isolated token:

```sh
RUN_LIVE_TESTS=1 GITHUB_TEST_REPO=YOUR_OWNER/YOUR_PRIVATE_LAB python tests/live_lab/github_live_lab.py
```

Example disposable branch/write lifecycle:

```sh
RUN_LIVE_TESTS=1 GITHUB_TEST_REPO=YOUR_OWNER/YOUR_PRIVATE_LAB ALLOW_LIVE_GITHUB_WRITE=1 python tests/live_lab/github_live_lab.py
```

If you explicitly authorize creating a new private repo, omit `GITHUB_TEST_REPO` and enable both creation and write flags. The new repository is initialized by GitHub so a base commit exists; the harness never commits a fixture to its default branch. The repo is retained unless its deletion is explicitly enabled. A pre-existing repository is **never** deleted.

Workflow dispatch has a separate opt-in because even private ephemeral jobs can consume Actions minutes. Only if you intentionally provisioned an isolated repo with the exact checked-in text fixture `github-smoke-workflow.fixture.txt` at `.github/workflows/live-lab-smoke.yml` on its default branch will the harness dispatch it. It does not create or modify workflow files. The provisioned file is manual-only, has `contents: read`, no checkout, no dependencies, no secret/environment output, and one harmless echo. Any other workflow tree (even one altered byte) causes the write test to fail closed. A newly created empty lab has no such workflow: dispatch is honestly SKIPPED. Actions permission or dispatch unavailable is also SKIPPED. An uncertain dispatch is FAILED rather than resent. Polls are bounded and the exact unique branch, commit, workflow identity and event are verified.

## Isolation, cleanup and evidence

- Before any lab mutation, compare the canonical repository slug case-insensitively **and numeric GitHub repository ID** against the known public primary repository. Reject aliases, redirects, public/fork/archived write targets, ambiguous identities and unsafe branches. Read the primary only to verify its immutable identity; no writes to it.
- Fixed HTTPS GitHub REST origin, system TLS verification, no proxies, no redirects, no shell, no ambient credentials. Bounded request/response sizes and timeouts; no automatic retry of mutation requests. Log only fixed status labels, confirmed lab slug/link, and retained branch name, with defense-in-depth redaction of auth/cookie/proxy/token patterns. HTTP response bodies, headers, and exception repr are never logged.
- A random branch is created from the verified default commit; put a unique harmless fixture text file on it, validate its bytes and commit, and check that the default reference did not move during the test. Do not use this on a shared/development repo.
- In `finally`, recheck the exact repo identity and branch head, then delete the disposable branch and verify absence. If a commit request outcome is uncertain, verify a single exact fixture addition with the expected parent and content before deleting. If ownership/content is ambiguous or the API is unreachable, refuse destructive cleanup and print the surviving repo/branch for manual review. This is a safety failure, not a claimed successful cleanup. Even an authorized repo deletion is skipped if branch cleanup is unverified. Network/process interruption can prevent cleanup, so manually verify any reported remnants.
- The script records PASSED/FAILED/SKIPPED separately. An external run cannot be claimed as PASSED if gated or credentials missing. The fixture tests prove only the script's guard/control flow, not GitHub behavior, production app integration, or an actual GitHub workflow run.

Primary endpoint references: [repository contents](https://docs.github.com/en/rest/repos/contents), [Git references](https://docs.github.com/en/rest/git/refs), [workflow dispatch](https://docs.github.com/en/rest/actions/workflows), [workflow runs](https://docs.github.com/en/rest/actions/workflow-runs).

# Official notebook connection diagnostic (experimental)

This lab does not expose a tunnel or use real accounts. It is not a GPU or model
inference test. The native app's Kaggle diagnostic accepts only a provider
external-editor URL; it checks a user-selected existing Jupyter kernel using a
single arithmetic cell and correlated shell/IOPub messages. It never registers
a GPU session automatically. The URL is a credential; do not save or log it.
Google's read-only Colab runtime eligibility adapter is not enabled in the UI:
a project with Colab API enabled and a native OAuth client is still required.
Do not reuse a CLI OAuth client ID or store Google credentials in Git.

## Local lab
Use a separate virtual environment, no app dependencies added. Reviewed
Jupyter Server 2.17.0 and IPykernel 6.30.1 (BSD), with separately inspected lab
wheel metadata. These tools and their dependencies are not distributed in the
application. Run in a non-root isolated environment that permits kernel
ZeroMQ sockets (loopback or IPC). Set up Flutter package dependencies first.
```sh
python -m venv /tmp/cs-jupyter-venv
/tmp/cs-jupyter-venv/bin/python -m pip install jupyter-server==2.17.0 ipykernel==6.30.1
RUN_LIVE_TESTS=1 /tmp/cs-jupyter-venv/bin/python tests/live_lab/run_jupyter_lab.py
```
Optional `--transport ipc` confines the kernel transport to local Unix sockets.
The temporary server still listens on 127.0.0.1, token authentication remains
enabled and the test destroys only its own kernel on completion.

Provider documentation:
* https://developers.google.com/colab/api/reference/rest/v1beta/runtimespecs/list
* https://developers.google.com/colab/api/reference/rest/v1beta/runtimes
* https://developers.google.com/colab/api/reference/mcp
* https://developers.google.com/identity/sign-in/ios/api-access
* https://www.kaggle.com/docs/notebooks
* https://jupyter-server.readthedocs.io/en/latest/developers/rest-api.html
* https://jupyter-server.readthedocs.io/en/latest/developers/websocket-protocols.html

No managed free-tier remote proxy/tunnel, idle keepalive, automatic allocation,
cost assumption or provider credentials in fixtures. A live authorized provider
test must establish free-tier eligibility, URL compatibility and inference
before declaring the feature ready.

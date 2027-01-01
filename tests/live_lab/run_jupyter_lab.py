"""Optional actual localhost Jupyter integration; never imported by production."""
import argparse
import json
import os
from pathlib import Path
import secrets
import socket
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--transport", choices=("tcp", "ipc"), default="tcp")
    args = parser.parse_args()
    if os.getenv("RUN_LIVE_TESTS") != "1":
        raise SystemExit("SKIPPED: opt in with RUN_LIVE_TESTS=1")
    repo = Path(__file__).resolve().parents[2]
    with tempfile.TemporaryDirectory(prefix="cs-jupyter-lab-") as tmp:
        root = Path(tmp)
        with socket.socket() as listener:
            listener.bind(("127.0.0.1", 0))
            port = listener.getsockname()[1]
        # Synthetic local credential, never passed as shell argument or printed.
        token = secrets.token_hex(24)
        env = {key: os.environ[key] for key in ("PATH", "LANG") if key in os.environ}
        env.update(HOME=str(root), JUPYTER_CONFIG_DIR=str(root / "config"),
                   JUPYTER_RUNTIME_DIR=str(root / "runtime"), JUPYTER_TOKEN=token)
        base = f"http://127.0.0.1:{port}/"
        command = [sys.executable, "-m", "jupyter_server", "--ServerApp.ip=127.0.0.1",
                   f"--ServerApp.port={port}", "--ServerApp.port_retries=0",
                   "--ServerApp.open_browser=False", f"--ServerApp.root_dir={root}",
                   "--ServerApp.log_level=CRITICAL", f"--KernelManager.transport={args.transport}"]
        if args.transport == "ipc":
            command.append(f"--KernelManager.ip={root / 'kernel'}")
        server = subprocess.Popen(command, cwd=root, env=env,
                                  stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        kernel = None

        def call(path, method="GET", body=None):
            request = urllib.request.Request(
                base + path, method=method,
                headers={"Authorization": "token " + token, "Content-Type": "application/json"},
                data=None if body is None else json.dumps(body).encode())
            return urllib.request.urlopen(request, timeout=5)

        try:
            for _ in range(60):
                if server.poll() is not None:
                    raise RuntimeError("Jupyter server start failed")
                try:
                    with call("api/kernels") as response:
                        if response.status == 200:
                            break
                except OSError:
                    time.sleep(.5)
            else:
                raise RuntimeError("Jupyter server unavailable")
            with call("api/kernels", "POST", {"name": "python3"}) as response:
                kernel = json.load(response)["id"]
            print("HTTP authenticated; isolated Python kernel created", flush=True)
            testenv = os.environ.copy()
            testenv.update(CS_JUPYTER_LAB_URL=base, CS_JUPYTER_LAB_TOKEN=token,
                           CS_JUPYTER_LAB_KERNEL=kernel)
            command = ["flutter", "test", "--no-pub", "--reporter", "expanded",
                       "tests/live_lab/jupyter_kernel_test.dart"]
            print(" ".join(command), flush=True)
            result = subprocess.run(command, cwd=repo, env=testenv, timeout=120, check=False)
            print("Flutter exit:", result.returncode, flush=True)
            return result.returncode
        finally:
            try:
                if kernel:
                    try:
                        with call("api/kernels/" + kernel, "DELETE") as response:
                            print("Deleted lab kernel:", response.status, flush=True)
                    except urllib.error.HTTPError as error:
                        if error.code != 404:
                            raise
                        print("Lab kernel already absent (404)", flush=True)
            finally:
                server.terminate()
                try:
                    server.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    server.kill()
                    server.wait(timeout=5)
                print("Lab stopped:", server.poll() is not None, flush=True)


if __name__ == "__main__":
    sys.exit(main())

"""Relay Playwright's two CDP pipes to one short-lived local service."""

import os
import socket
import stat
import sys
import threading

ENDPOINT = "/run/colab-browser-v5.sock"


def configured():
    try:
        info = os.lstat(ENDPOINT)
    except FileNotFoundError:
        return False
    if (
        not stat.S_ISSOCK(info.st_mode)
        or info.st_uid != 0
        or stat.S_IMODE(info.st_mode) != 0o660
        or not os.access(ENDPOINT, os.W_OK)
    ):
        raise PermissionError("Untrusted or inaccessible browser socket")
    return True


def relay(peer, incoming, outgoing):
    def send():
        try:
            while chunk := os.read(incoming, 65536):
                peer.sendall(chunk)
        except OSError:
            pass
        finally:
            try:
                peer.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass

    threading.Thread(target=send, daemon=True).start()
    while chunk := peer.recv(65536):
        while chunk:
            chunk = chunk[os.write(outgoing, chunk) :]


if __name__ == "__main__":
    if os.geteuid() == 0 or not configured():
        sys.exit(2)
    with socket.socket(socket.AF_UNIX) as peer:
        peer.settimeout(5)
        peer.connect(ENDPOINT)
        peer.settimeout(None)
        os.set_blocking(3, True)
        os.set_blocking(4, True)
        relay(peer, 3, 4)

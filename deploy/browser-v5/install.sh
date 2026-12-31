#!/bin/bash
# Run from an administrator-reviewed release, never from a web request.
set -euo pipefail
cd -- "$(dirname -- "$0")"
test "$(id -u)" = 0
test -S /run/systemd/private
aa-status --enabled
test "$(sysctl -n kernel.apparmor_restrict_unprivileged_userns)" = 1
test -x /opt/google/chrome/chrome
/usr/bin/python3 -I -c 'import os; assert hasattr(os,"unshare")'
if getent passwd 64500 || getent group 64500; then echo "UID/GID 64500 must be reserved"; exit 1; fi
root=/opt/colab-browser-v5
mkdir -m755 "$root"
mkdir -p "$root"/{dev,proc,sys,run,tmp,usr,opt/google/chrome,etc/fonts,etc/ssl/certs}
for n in bin sbin lib lib64; do ln -s usr/"$n" "$root/$n"; done
install -m644 init.py bootstrap.py check.py start "$root/"
getent group colab-browser >/dev/null || groupadd --system colab-browser
install -m644 colab-browser.socket colab-browser@.service colab-browser-host.service /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now colab-browser.socket

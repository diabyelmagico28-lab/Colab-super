# Linux browser service

This optional systemd socket serves only the live Playwright reader. The application
does not install it. Review these files as an administrator on a dedicated Ubuntu
24.04 machine with systemd, AppArmor enabled, user namespace restrictions set to
1, Python 3.12, util-linux, and system Chrome in /opt/google/chrome. Reserve UID
and GID 64500 for this service and verify that /usr and Chrome contain no
untrusted writable executables or private data.

On a fresh machine, run `sudo bash deploy/browser-v5/install.sh` from a trusted
checkout. Add only the dedicated non-root reader account to the colab-browser
group, restart its login session, and set COLAB_BROWSER_USE_CHROME to
/opt/google/chrome/chrome. Keep the existing live Python and host allowlists.
The dedicated group can control fresh browsers via CDP. Never grant membership
to clients, expose the socket over the network, or give the reader sudo.
The service accepts no launch arguments. Each connection gets a private root
with read-only application mounts, transient data, a PID supervisor and a
45-second cgroup limit. The bootstrap runs before browser traffic is consumed.
The supervisor and browser run without capabilities.

Check the service with `systemctl status colab-browser.socket` and inspect
`journalctl -u 'colab-browser@*'` locally. To decommission, stop and disable
the socket, stop active instances and the host identity unit, then remove the
reviewed unit files and dedicated root before reinstallation.

On hosts without this socket, including hosted notebooks, the existing isolated
Bubblewrap path is used only with non-root Linux and a working browser sandbox.
Missing or broken isolation returns HTTP 503. An inaccessible or invalid
configured socket never triggers a retry with a different backend. No notebook
is granted system privileges. Verify each runtime independently.

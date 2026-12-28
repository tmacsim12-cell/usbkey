#!/bin/bash
# Install the usbkey program files (does not touch boot, LUKS or PAM yet).
# Run:  sudo ./install.sh
set -euo pipefail

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
if (( EUID != 0 )); then
  exec sudo -- "$HERE/install.sh" "$@"
fi

install -d -m 755 /usr/local/lib/usbkey /usr/local/bin /etc/initcpio/hooks /etc/initcpio/install /etc/systemd/system

install -m 755 "$HERE/src/bin/usbkey" /usr/local/bin/usbkey
install -m 755 "$HERE/src/lib/usbkey-check" /usr/local/lib/usbkey/usbkey-check
install -m 755 "$HERE/src/lib/usbkey-udev" /usr/local/lib/usbkey/usbkey-udev
install -m 755 "$HERE/src/lib/usbkey-verify" /usr/local/lib/usbkey/usbkey-verify
install -m 755 "$HERE/src/lib/usbkey-lock" /usr/local/lib/usbkey/usbkey-lock
install -m 755 "$HERE/src/lib/usbkey-guard" /usr/local/lib/usbkey/usbkey-guard
install -m 755 "$HERE/src/lib/usbkey-pre" /usr/local/lib/usbkey/usbkey-pre
install -m 755 "$HERE/src/lib/usbkey-first-login" /usr/local/lib/usbkey/usbkey-first-login
install -m 644 "$HERE/src/lib/usbkey-common.sh" /usr/local/lib/usbkey/usbkey-common.sh
install -m 644 "$HERE/src/lib/90-usbkey.rules.in" /usr/local/lib/usbkey/90-usbkey.rules.in

install -m 755 "$HERE/src/initcpio/hooks/usbkey-wait" /etc/initcpio/hooks/usbkey-wait
install -m 755 "$HERE/src/initcpio/install/usbkey-wait" /etc/initcpio/install/usbkey-wait

install -m 644 "$HERE/src/systemd/usbkey-guard.service" /etc/systemd/system/usbkey-guard.service
install -m 644 "$HERE/src/systemd/usbkey-pre.service" /etc/systemd/system/usbkey-pre.service
install -m 644 "$HERE/src/systemd/usbkey-first-login.service" /etc/systemd/system/usbkey-first-login.service
install -m 644 "$HERE/src/systemd/usbkey-pam-watch.service" /etc/systemd/system/usbkey-pam-watch.service
install -m 644 "$HERE/src/systemd/usbkey-pam-watch.path" /etc/systemd/system/usbkey-pam-watch.path
install -m 644 "$HERE/src/systemd/usbkey-udev.service" /etc/systemd/system/usbkey-udev.service

systemctl daemon-reload

echo "usbkey installed in /usr/local."
echo "Next: plug in the USB flash drive you are willing to erase and run:"
echo "    sudo usbkey enroll"

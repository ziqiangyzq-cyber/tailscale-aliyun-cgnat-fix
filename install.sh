#!/bin/sh
# One-shot installer for the Aliyun <-> Tailscale 100.64.0.0/10 compatibility fix.
# Run as root:  sudo ./install.sh
set -eu

SRC_DIR=$(cd "$(dirname "$0")" && pwd)

echo "==> Installing compat script to /usr/local/sbin/"
install -m 0755 "$SRC_DIR/scripts/aliyun-tailscale-compat.sh" /usr/local/sbin/aliyun-tailscale-compat.sh

echo "==> Installing systemd units"
install -m 0644 "$SRC_DIR/systemd/aliyun-tailscale-compat.service" /etc/systemd/system/
install -m 0644 "$SRC_DIR/systemd/aliyun-tailscale-compat.timer"   /etc/systemd/system/

echo "==> Enabling service + timer"
systemctl daemon-reload
systemctl enable aliyun-tailscale-compat.service aliyun-tailscale-compat.timer
# Use restart (not enable --now) so re-running this installer repairs an
# existing install: a oneshot already stuck in "active (exited)" would ignore a
# plain start, leaving the timer unable to re-trigger it.
systemctl restart aliyun-tailscale-compat.service
systemctl restart aliyun-tailscale-compat.timer

echo "==> Verifying"
if curl -s --max-time 5 http://100.100.100.200/latest/meta-data/instance-id >/dev/null; then
    echo "OK: Aliyun metadata is reachable again."
else
    echo "WARN: metadata still unreachable; check 'iptables -L INPUT -n --line-numbers'." >&2
fi

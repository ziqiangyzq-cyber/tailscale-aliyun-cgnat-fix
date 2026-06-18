#!/bin/sh
# Keep Alibaba Cloud internal traffic (100.64.0.0/10, including the metadata
# server 100.100.100.200 and internal APIs) from being dropped by Tailscale's
# anti-spoof rule "iifname != tailscale0 ip saddr 100.64.0.0/10 drop".
#
# Tailscale periodically re-syncs its firewall and re-inserts its jump at the
# top of INPUT, pushing this ACCEPT below the drop. A 1-minute systemd timer
# re-runs this idempotent script so the rule is always restored to the top.
#
# NOTE: the filter table is managed by iptables-nft on most distros, so the
# rule MUST be added with `iptables`, not raw `nft` (raw nft adds get wiped).

set -eu

NET=100.64.0.0/10

# Auto-detect the primary uplink interface and default gateway.
DEV=$(ip -4 route show default | awk '{print $5; exit}')
GW=$(ip -4 route show default | awk '{print $3; exit}')

[ -n "$DEV" ] || { echo "could not detect default interface" >&2; exit 1; }

# Make sure the Aliyun metadata range routes out the real NIC, in case
# Tailscale grabbed 100.x routes in its policy routing table.
[ -n "$GW" ] && ip route replace 100.100.0.0/16 via "$GW" dev "$DEV" 2>/dev/null || true

# Remove any existing copies, then (re)insert at the very top of INPUT,
# above Tailscale's "jump ts-input".
while iptables -C INPUT -i "$DEV" -s "$NET" -j ACCEPT 2>/dev/null; do
    iptables -D INPUT -i "$DEV" -s "$NET" -j ACCEPT
done
iptables -I INPUT 1 -i "$DEV" -s "$NET" -j ACCEPT

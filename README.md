# Tailscale ↔ Alibaba Cloud `100.64.0.0/10` Conflict Fix

> **中文版见 [README.zh-CN.md](README.zh-CN.md)**

After installing **Tailscale** on an **Alibaba Cloud (Aliyun)** instance, the browser-based **"Remote Connection / Workbench"** terminal stops working (`SocketTimeoutException`), and the instance can no longer reach its own **metadata service** (`100.100.100.200`). This repo explains why and ships a one-command, self-healing fix.

## TL;DR

Tailscale uses the `100.64.0.0/10` CGNAT range for tailnet IPs and installs an anti-spoofing firewall rule:

```
iifname != "tailscale0" ip saddr 100.64.0.0/10 drop
```

i.e. **drop any packet whose source IP is in `100.64.0.0/10` unless it arrives on `tailscale0`.**

Alibaba Cloud's **internal services live in the same range** (metadata `100.100.100.200`, internal APIs `100.100.x.x`, etc.). When your instance talks to them, the **reply packets** come back on `eth0` with a `100.64.0.0/10` source — and Tailscale drops them. The connection hangs in `SYN_RECV` forever.

Because Aliyun's Workbench certificate login validates the SSH cert via an internal API call, that broken path makes the web terminal time out.

> It is **not** inbound traffic being blocked — it is the **replies to your outbound calls** to cloud-internal services that get dropped.

## Symptoms

- Browser "Remote Connection / Workbench" fails with `SocketTimeoutException`
- `curl http://100.100.100.200/latest/meta-data/instance-id` hangs and times out
- Plain public SSH and Tailscale's own connectivity still work
- Stopping / uninstalling Tailscale immediately fixes everything

## Diagnose (read-only)

```bash
# 1) Can the instance reach its own metadata? Timeout = affected
curl -s --max-time 5 http://100.100.100.200/latest/meta-data/instance-id || echo FAILED

# 2) Connection stuck in SYN_RECV = replies are being dropped
sudo conntrack -L 2>/dev/null | grep 'dst=100.100.'

# 3) Find Tailscale's drop rule (its packet counter keeps climbing)
sudo nft list ruleset | grep '100.64.0.0/10'
```

## Fix

### Quick install

```bash
git clone https://github.com/ziqiangyzq-cyber/tailscale-aliyun-cgnat-fix.git
cd tailscale-aliyun-cgnat-fix
sudo ./install.sh
```

This installs an idempotent script plus a systemd service + timer that keep an
`ACCEPT` rule for cloud-internal traffic at the **top of INPUT, above Tailscale's
drop**, and re-assert it every minute.

### What it does, manually

```bash
# Auto-detect uplink + gateway, then accept eth0 traffic from 100.64.0.0/10
DEV=$(ip -4 route show default | awk '{print $5; exit}')
sudo iptables -I INPUT 1 -i "$DEV" -s 100.64.0.0/10 -j ACCEPT
curl -s --max-time 5 http://100.100.100.200/latest/meta-data/instance-id   # should return instance-id
```

### Why a timer is required

`tailscaled` periodically re-syncs its firewall and **re-inserts its `jump ts-input`
at the top of `INPUT`**, pushing the `ACCEPT` back below the `drop`, so the problem
returns. A one-shot rule at boot is not enough — the timer re-asserts it every 60s.

> **Timer gotcha (fixed here):** the triggered service must be a plain `oneshot`
> **without** `RemainAfterExit=yes`, and the timer must use `OnCalendar` rather
> than `OnUnitActiveSec`. If the oneshot lingers in `active (exited)`, the timer
> can never re-trigger it (starting an already-active unit is a no-op) and its
> next elapse becomes `infinity` — so it fires once at boot and then silently
> stops, leaving you protected only until `tailscaled`'s next re-sync.

> **Important:** the `filter` table is managed by `iptables-nft` on most modern
> distros. Add rules with the **`iptables`** command — raw `nft` additions get
> clobbered when other tools (Tailscale, Docker) re-sync.

## Security trade-offs

- Accepting all of `100.64.0.0/10` on `eth0` re-admits CGNAT-sourced traffic. On a
  single-tenant Aliyun VPC only Aliyun infrastructure uses this range, so the risk
  is low.
- More surgical: only accept Aliyun's actual range `100.100.0.0/16` (note the
  Workbench proxy sometimes originates from `100.10x.x.x`, so this can be too narrow).
- Most conservative: accept only **replies** to connections you initiated, leaving
  new inbound to Tailscale's check:

  ```bash
  sudo iptables -I INPUT 1 -i eth0 -s 100.64.0.0/10 \
      -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
  ```

## Scope

This is fundamentally a collision between **a cloud provider putting internal
services in `100.64.0.0/10`** and **Tailscale's CGNAT anti-spoof rule**. Aliyun's
metadata is at `100.100.100.200`, so Aliyun is the classic case. AWS/GCP put
metadata at `169.254.169.254` (link-local) and are not affected.

## License

[MIT](LICENSE)

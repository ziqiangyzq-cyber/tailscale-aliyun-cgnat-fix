# Tailscale ↔ 阿里云 `100.64.0.0/10` 网段冲突修复

> **English version: [README.md](README.md)**

在**阿里云**实例上装了 **Tailscale** 之后，控制台「**远程连接 / Workbench**」（浏览器网页终端）打不开（报 `SocketTimeoutException`），实例也访问不了自己的**元数据服务**（`100.100.100.200`）。本仓库讲清原因，并提供一条命令、自愈的修复。

## 一句话原因（TL;DR）

Tailscale 用 `100.64.0.0/10`（CGNAT 段）做内网 IP，并装了一条防伪造规则：

```
iifname != "tailscale0" ip saddr 100.64.0.0/10 drop
```

即：**源 IP 在 `100.64.0.0/10`、又不是从 `tailscale0` 进来的包，一律丢弃。**

而**阿里云的内部服务也住在这个段**（元数据 `100.100.100.200`、内部 API `100.100.x.x` 等）。当实例**主动访问**它们时，请求发得出去，但**回包**（源 IP 在 100.64/10）从 `eth0` 回来时正好撞上这条 `drop` 被丢掉，连接永远卡在 `SYN_RECV`。

阿里云 Workbench 的证书登录要靠 sshd 调内部 API 校验证书 —— 内部 API 连不上 → 校验超时 → 网页终端报 `SocketTimeoutException`。

> **不是入站被拦，是「你访问云内部服务的回包」被 Tailscale 丢了。**

## 症状

- 控制台「远程连接 / Workbench」报 `SocketTimeoutException`
- `curl http://100.100.100.200/latest/meta-data/instance-id` 卡住超时
- 但公网 SSH、Tailscale 自己的连接都正常
- 停掉 / 卸载 Tailscale 后立刻恢复

## 三步确诊（只读）

```bash
# 1) 能不能访问自己的元数据？超时 = 中招
curl -s --max-time 5 http://100.100.100.200/latest/meta-data/instance-id || echo FAILED

# 2) 连接卡在 SYN_RECV = 回包被丢
sudo conntrack -L 2>/dev/null | grep 'dst=100.100.'

# 3) 找到 Tailscale 的丢包规则(packets 数会一直涨)
sudo nft list ruleset | grep '100.64.0.0/10'
```

## 修复

### 一键安装

```bash
git clone https://github.com/ziqiangyzq-cyber/tailscale-aliyun-cgnat-fix.git
cd tailscale-aliyun-cgnat-fix
sudo ./install.sh
```

会装一个幂等脚本 + systemd service/timer，把放行云内部流量的 `ACCEPT` 规则**始终顶在 INPUT 最上面（Tailscale 的 drop 之前）**，并每分钟自检一次。

### 手动做法

```bash
# 自动探测主网卡, 放行 eth0 上来自 100.64.0.0/10 的流量
DEV=$(ip -4 route show default | awk '{print $5; exit}')
sudo iptables -I INPUT 1 -i "$DEV" -s 100.64.0.0/10 -j ACCEPT
curl -s --max-time 5 http://100.100.100.200/latest/meta-data/instance-id   # 应返回 instance-id
```

### 为什么必须要定时器

`tailscaled` 会**周期性重新同步防火墙**，每次把自己的 `jump ts-input` 重新插到 `INPUT` 顶端，又把 `ACCEPT` 挤到 `drop` 下面，于是问题复发。开机跑一次不够——定时器每 60 秒把规则顶回最上面。

> **定时器的坑(本仓库已修)**:被触发的 service 必须是纯 `oneshot`,**不能**加 `RemainAfterExit=yes`;定时器要用 `OnCalendar` 而不是 `OnUnitActiveSec`。如果 oneshot 一直停在 `active (exited)`,定时器就永远无法再触发它(对已 active 的单元执行 start 是空操作),它的下一次触发时间会变成 `infinity`——结果只在开机跑一次就悄悄哑火,之后只能撑到 `tailscaled` 下一次重新同步为止。

> **重要**:现代发行版的 `filter` 表由 `iptables-nft` 托管，**必须用 `iptables` 命令加规则**，用原生 `nft` 加的会被其它工具（Tailscale、Docker）重新同步时冲掉。

## 安全权衡

- 放行整个 `100.64.0.0/10` 等于重新接受所有 CGNAT 源的 eth0 流量。单租户阿里云 VPC 里只有阿里云基础设施用这个段，风险很低。
- 更收敛：只放行阿里云实际用到的 `100.100.0.0/16`（但 Workbench 代理有时来自 `100.10x.x.x`，太窄可能挡到网页远程连接）。
- 最保守：只放行**已建立连接的回包**，新入站仍交给 Tailscale 校验：

  ```bash
  sudo iptables -I INPUT 1 -i eth0 -s 100.64.0.0/10 \
      -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
  ```

## 适用范围

本质是「云厂商把内部服务放在 `100.64.0.0/10`」与「Tailscale 的 CGNAT 防伪造规则」撞车。阿里云元数据在 `100.100.100.200`，所以阿里云最典型；AWS/GCP 的元数据是 `169.254.169.254`（链路本地），不受影响。

## License

[MIT](LICENSE)

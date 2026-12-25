---
name: gcp-selfhost-proxy
description: >-
  Use when deploying, scaling, migrating, or documenting a self-hosted proxy stack on GCP
  (or Ubuntu/Debian VPS) with dual-protocol port-443 coexistence (Hysteria2 UDP + Xray
  VLESS-Reality TCP), generating mobile client URIs/QR codes (Shadowrocket, v2rayNG,
  Hiddify), or setting up a self-healing home transparent gateway (OpenWrt PassWall +
  dual-WAN router).
---

# GCP Self-Hosted Dual-Protocol Proxy Stack

Deploy a resilient, low-cost personal proxy stack designed for peak-hour packet-loss
resistance (10%–30% cross-border loss) and anti-ban IP stability for AI services.

## Architecture Overview

Every cloud node runs **two protocols on the same IP and port 443** without conflict:

| Protocol | Port | Role | Why |
|---|---|---|---|
| **Hysteria2** | `UDP 443` | 24/7 primary | UDP + Brutal congestion control sustains throughput under 10%–30% evening packet loss where pure TCP collapses to 150–550 KB/s. |
| **Xray (`VLESS + Reality + XTLS-Vision`)** | `TCP 443` | Same-IP fallback | Zero-IP-change fallback when hotel/corporate Wi-Fi or ISP throttles UDP; avoids region-hopping risk on AI accounts. |

**Cloud Sizing Rules (GCP):**
- Machine: `e2-micro` + `10 GB pd-standard` + Ubuntu 22.04 LTS.
- **Network Tier MUST be `PREMIUM`** (`STANDARD` tier drops to single-digit KB/s during evening peak to mainland China).
- Recommended topology: 1 primary node in `asia-east1-b` (Taiwan, lowest latency) + 1 failover node in `asia-southeast1-b` (Singapore) + optional `us-west1-b`.
- Ephemeral external IP is fine unless static IP is explicitly needed; avoid leaving unused static IPs or Cloud Run min-instances running.

## Workflow

### Step 1: Provision GCP Firewall & VM (or Use Existing Ubuntu VPS)

For a brand-new GCP node, run the provisioning script (requires authenticated `gcloud`):

```bash
bash scripts/deploy_gcp_node.sh \
  --project <GCP_PROJECT_ID> \
  --zone asia-east1-b \
  --name tw-node-01 \
  --label GCP-TW
```

What it does automatically:
1. Creates VPC firewall rule `allow-proxy-443` opening `tcp:443` and `udp:443` for network tag `proxy-server`.
2. Creates an `e2-micro` Ubuntu 22.04 VM with `PREMIUM` network tier and tag `proxy-server`.
3. Uploads and runs `scripts/install_node_stack.sh` on the VM via `gcloud compute ssh`.

If deploying onto an **existing Ubuntu/Debian VPS** over SSH instead of creating a GCP VM, copy and execute `scripts/install_node_stack.sh` directly on the server:

```bash
scp scripts/install_node_stack.sh <user>@<server_ip>:/tmp/
ssh <user>@<server_ip> "sudo bash /tmp/install_node_stack.sh --label GCP-TW --host <server_ip>"
```

### Step 2: What `install_node_stack.sh` Configures

1. **Kernel tuning** (`/etc/sysctl.d/99-proxy-bbr.conf`): `bbr` + `fq`, 32 MB `rmem_max`/`wmem_max`, `tcp_fastopen=3`, `tcp_slow_start_after_idle=0`, `tcp_mtu_probing=1`, `somaxconn=32768`.
2. **Xray (`TCP 443`)**: installs official `xray`, generates fresh UUID, x25519 keypair, and `shortId`, writes `/usr/local/etc/xray/config.json` (`VLESS + Reality + xtls-rprx-vision`, `dest: www.amd.com:443`, blocks `bittorrent` and `geoip:private`), enables and starts `xray.service`.
3. **Hysteria2 (`UDP 443`)**: installs official `hysteria`, generates an EC P-256 self-signed cert via temp file (never process substitution `<(...)` under `sudo`), writes `/etc/hysteria/config.yaml` (`masquerade: proxy https://www.bing.com/`, `300 mbps` cap), enables and starts `hysteria-server.service`.
4. **Host firewall (`ufw`)**: `limit 22/tcp`, `allow 443/tcp`, `allow 443/udp`, enabled.
5. **Outputs ready-to-import URIs** (`hysteria2://...` and `vless://...`).

### Step 3: Verify Node Before Switching Any Production Client

Never cut over a live router or client before verifying all 4 checks on the node:

```bash
ssh <user>@<server_ip> '
  systemctl is-enabled xray hysteria-server
  systemctl is-active xray hysteria-server
  sudo ss -tulnp | grep ":443"
  sudo ufw status | grep 443
  sysctl net.ipv4.tcp_congestion_control net.core.default_qdisc
'
```

Expected:
- Both `xray` and `hysteria-server` are `enabled` and `active` (survives VM reboot/migration).
- `:443` has both `tcp` (`xray`) and `udp` (`hysteria`) listeners.
- `ufw` allows `443/tcp` and `443/udp`.
- `bbr` + `fq` active.

### Step 4: Export Client URIs & Scannable QR Codes

Save the generated URIs (one per line) to a local temporary file (never commit secrets to git), then generate labeled QR PNGs for mobile scanning:

```bash
python3 scripts/export_qr.py --input /tmp/nodes.txt --out-dir /tmp/node_qrs
```

**Recommended Mobile Clients (all natively support Hysteria2 + VLESS Reality):**
- **iPhone / iPad**: `Shadowrocket` (scan QR or paste URI; enable China-direct rule).
- **Android / Pixel**: `v2rayNG` (primary, lightest) or `Hiddify`.
  - In `v2rayNG`: set Routing to **Bypass LAN & Mainland China**, and enable **Per-App Proxy (Bypass mode)** for domestic apps (Xiaohongshu, WeChat, Alipay, banking apps) to prevent IP risk-control triggers.
  - At home behind a transparent proxy router, disable the mobile proxy client to avoid double-tunneling.

### Step 5: Optional Home Transparent Gateway (OpenWrt + Dual-WAN)

When integrating these nodes into a home LAN (OpenWrt/iStoreOS PassWall side-router + ASUS Merlin dual-WAN + Synology VMM + 4-layer self-healing), read [references/home-gateway-architecture.md](./references/home-gateway-architecture.md).

## Hard Operational Safety Rules

1. **Strict serial cutover on routers**: Never batch "install server → test → switch live gateway node" in parallel. Always test a new node on an isolated local SOCKS port first (`curl -x socks5h://127.0.0.1:1089 https://api.ipify.org`), verify exit IP and speed, and only then switch the main gateway node.
2. **No `sudo openssl ... <(...)`**: Process substitution `/dev/fd/63` fails under `sudo` on Ubuntu; always generate EC params to a temporary file with `mktemp` and clean up.
3. **Never commit credentials**: Keep generated UUIDs, Reality private keys, Hysteria2 passwords, and QR PNGs outside shared repositories or skill directories.

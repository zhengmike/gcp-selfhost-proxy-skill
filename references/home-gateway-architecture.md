# Home Transparent Gateway Architecture (Optional)

Use this reference when pairing the cloud proxy nodes with a home LAN transparent
gateway: **Main Router (ASUS Merlin Dual-WAN) + Side-Router (OpenWrt/iStoreOS PassWall
on Synology VMM)**.

---

## 1. Topology & Traffic Routing

```text
LAN Devices (Apple TV / Mac / iPhone / Pixel)
   │  DHCP Gateway + DNS = <OPENWRT_IP>
   ▼
OpenWrt / iStoreOS (PassWall: china-direct + overseas-proxy)
   ├─ Domestic / China CDN (chnlist + chnroute) ──► Main Router WAN0 (Telecom)
   └─ Primary Proxy Node (GCP-TW IP)            ──► Main Router WAN1 (Mobile, pref 50)
                                                    (auto failover to WAN0 if Mobile drops)
```

---

## 2. OpenWrt / iStoreOS Side-Router Checklist

- **Network**: static LAN IP, gateway = `<MAIN_ROUTER_IP>`, domestic DNS = `223.5.5.5 119.29.29.29` (never mix `8.8.8.8` into WAN/direct DNS).
- **DHCP**: disable LAN DHCPv4, DHCPv6, and IPv6 RA (`ignore='1'`, `dhcpv4='disabled'`, `ra='disabled'`) so it never fights the main router.
- **Firewall (`firewall4` / nftables)**:
  - Set `flow_offloading='0'`, `flow_offloading_hw='0'`, `fullcone='0'` (avoids PassWall nft bypass bugs).
  - Enable `masq='1'` and `mtu_fix='1'` on the LAN zone.
- **PassWall**:
  - `use_nft='1'`, `dns_shunt='chinadns-ng'`, `remote_dns='8.8.8.8'`, `chn_list='direct'`, `sniffing_override_dest='1'`.
  - Set `passwall.@global_delay[0].start_delay='15'` so PassWall comes up quickly after VM reboot.
  - Enable daily/weekly automatic `rule_update.lua` (updates `chnroute` + `chnlist` so domestic apps using HttpDNS stay direct).
- **Kernel tuning (`/etc/sysctl.conf`)**:
  - `net.ipv4.conf.{all,default,br-lan}.send_redirects=0` (mandatory for one-arm side-router).
  - `net.core.default_qdisc=fq`, `net.ipv4.tcp_congestion_control=bbr`, `net.ipv4.tcp_mtu_probing=1`, `net.ipv4.tcp_slow_start_after_idle=0`, 16 MB socket buffers.
- **Safe Node Cutover Rule**:
  - Test a new Hysteria2 / VLESS node via a standalone temporary local SOCKS port (e.g., `127.0.0.1:1089`) first and confirm exit IP + throughput before touching `passwall.@global[0].tcp_node`.

---

## 3. Main Router (ASUS Merlin Dual-WAN) Checklist

- **DHCP**: set `dhcp_gateway_x=<OPENWRT_IP>`, `dhcp_dns1_x=<OPENWRT_IP>`, `dhcpd_dns_router=0`, `dhcp_lease=3600`, then `nvram commit`.
- **Dual-WAN Policy Route (`/jffs/scripts/gcp-mobile-route.sh`)**:
  - Use **`pref 50`** (`ip rule add pref 50 from <OPENWRT_IP> to <PRIMARY_NODE_IP> lookup wan1`) so it overrides Merlin's default `pref 100: from <LAN_CIDR> lookup wan0`.
  - Set `rp_filter=2` on both WAN interfaces so asymmetric dual-WAN replies are not dropped.
  - Ensure `MASQUERADE` rules exist on both WAN interfaces in `nat-start`.
  - Probe WAN1 every 2 minutes; if WAN1 fails, delete `pref 50` so the primary node seamlessly falls back to WAN0 with zero IP change.
- **L1 Circuit-Breaker Watchdog (`/jffs/scripts/openwrt-watchdog.sh`)**:
  - Run every 1 minute via `cru`.
  - Health-check with `ping` + `nslookup www.baidu.com <OPENWRT_IP>` (or `curl -sI http://<OPENWRT_IP>/`) — **avoid BusyBox `nc -z`**, which fails on some Merlin builds.
  - On 2 consecutive failures: temporarily `nvram set` DHCP gateway/DNS to `<MAIN_ROUTER_IP>` + `service restart_dnsmasq` (**never `nvram commit`**).
  - On 3 consecutive passes: restore `<OPENWRT_IP>` + `service restart_dnsmasq`.
- **Persistence**: hook into `/jffs/scripts/services-start`, `wan-start`, and `nat-start` (preserving existing firmware lines such as `/koolshare/bin/ks-*.sh`) and run `sync`.

---

## 4. Virtualized Side-Router (Synology VMM) Power-Loss Hardening

When hosting OpenWrt/iStoreOS as a VM on Synology NAS:
1. Enable NAS AC power recovery (`SYNO.Core.Hardware.PowerRecovery` `rc_power_config=true`) so the NAS boots automatically after a power outage.
2. Set the active side-router VM to `autorun=2` (always start on NAS boot) and set legacy/unused VMs to `autorun=0` + shutdown.
3. Verify cloud nodes have both `xray` and `hysteria-server` systemd services `enabled`.

---

## 5. Multi-Layer Self-Healing Guards on OpenWrt

- **L2 `net-selfheal` (every 3 min)**:
  - Never restart network interfaces (`br-lan`/`eth0`).
  - Check domestic HTTP + DNS + proxy daemon (`xray` OR `hysteria` OR `sing-box`) + `chinadns-ng` + `nft list table inet passwall`.
  - If daemon/nft missing, restart PassWall; if domestic internet fails after restart, stop PassWall immediately to protect LAN connectivity.
- **L3 `gcp-node-guard` (every 2 min, Sticky-Primary anti-ban mode)**:
  - Failover chain: `Primary-Hy2` → `Primary-TCP (same IP)` → `Backup-SG-Hy2` → `Backup-SG-TCP` → `Backup-US`.
  - Only switch after 3 consecutive hard failures (6 min); after cooldown, probe primary and return automatically once latency/loss recovers.

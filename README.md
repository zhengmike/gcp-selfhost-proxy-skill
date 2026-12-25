# GCP Self-Hosted Dual-Protocol Proxy Skill (`gcp-selfhost-proxy`)

一套经过生产实战验证的个人自建代理 Agent Skill 与一键部署脚本，主打**抗晚高峰跨境丢包**与**防 AI 账号跨区风控**。

## 核心架构

单台 GCP `e2-micro`（`PREMIUM` 网络层，Ubuntu 22.04）同端口 `443` 双协议无冲突共存：

| 协议 | 端口 | 定位 | 作用 |
|---|---|---|---|
| **Hysteria2** | `UDP 443` | 全天候主力 | UDP + Brutal 拥塞控制，在晚高峰 10%–30% 跨境丢包下依然跑满吞吐 |
| **Xray (`VLESS + Reality + XTLS-Vision`)** | `TCP 443` | 同 IP 兜底 | 遇运营商/公共 Wi-Fi 拦截 UDP 时无缝回退，保持同一出口 IP 防风控 |

同时内置：
- **内核网络调优**：BBR + `fq` + 32MB Socket 缓冲 + Fast Open + MTU Probing；
- **全自动化随机密钥与证书生成**：零硬编码密钥，部署完自动输出 `hysteria2://` 与 `vless://` 分享链接；
- **客户端二维码导出工具**：支持 iPhone `Shadowrocket`、Android/Pixel `v2rayNG` / `Hiddify`；
- **进阶家庭透明网关参考手册**：OpenWrt/iStoreOS PassWall + 双宽带策略路由 + 群晖 VMM 断电自启 + 四层防断网自愈。

---

## 作为 Agent Skill 安装

适用于 Antigravity / Claude Code / Codex / Gemini CLI / WorkBuddy：

```bash
git clone https://github.com/zhengmike/gcp-selfhost-proxy-skill.git ~/.agents/skills/gcp-selfhost-proxy
```

安装后直接对你的 AI Agent 说“帮我按 `gcp-selfhost-proxy` 在 GCP 上部署一个台湾节点”即可自动执行。

---

## 手动快速部署

### 方式一：一键创建 GCP VM 并部署

```bash
bash scripts/deploy_gcp_node.sh \
  --project <YOUR_GCP_PROJECT_ID> \
  --zone asia-east1-b \
  --name tw-node-01 \
  --label GCP-TW
```

### 方式二：在已有 Ubuntu/Debian VPS 上安装

```bash
scp scripts/install_node_stack.sh <user>@<server_ip>:/tmp/
ssh <user>@<server_ip> "sudo bash /tmp/install_node_stack.sh --label GCP-TW --host <server_ip>"
```

### 生成手机扫码二维码

将部署输出的 URI 保存到临时文件（每行一条），运行：

```bash
python3 scripts/export_qr.py --input /tmp/nodes.txt --out-dir /tmp/node_qrs
```

---

## 目录说明

- `SKILL.md` — Agent Skill 主执行手册与安全操作红线
- `scripts/deploy_gcp_node.sh` — GCP 防火墙 + VM 创建 + 远程安装全自动脚本
- `scripts/install_node_stack.sh` — 服务端双协议（Hysteria2 + Xray Reality）+ BBR + UFW 安装脚本
- `scripts/export_qr.py` — 客户端分享链接批量转高清二维码工具
- `references/home-gateway-architecture.md` — 家庭透明网关与四层防断网自愈参考架构

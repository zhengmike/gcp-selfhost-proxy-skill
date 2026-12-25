#!/usr/bin/env bash
# Install and configure dual-protocol port-443 proxy stack on Ubuntu 22.04+ / Debian 12+:
#   - UDP 443: Hysteria2 (primary, packet-loss resistant)
#   - TCP 443: Xray VLESS + Reality + XTLS-Vision (same-IP fallback)
#   - Kernel:  BBR + fq + 32MB socket buffers
#   - UFW:     limit 22/tcp, allow 443/tcp & 443/udp
#
# Run as root (or via sudo):
#   sudo bash install_node_stack.sh --label GCP-TW --host <PUBLIC_IP>

set -euo pipefail

LABEL="NODE"
PUBLIC_HOST=""
REALITY_SNI="www.amd.com"
HY2_SNI="www.bing.com"
HY2_MBPS="300"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --label) LABEL="$2"; shift 2 ;;
    --host) PUBLIC_HOST="$2"; shift 2 ;;
    --reality-sni) REALITY_SNI="$2"; shift 2 ;;
    --hy2-sni) HY2_SNI="$2"; shift 2 ;;
    --hy2-mbps) HY2_MBPS="$2"; shift 2 ;;
    -h|--help)
      sed -n '2,10p' "$0"
      exit 0
      ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

if [[ "$(id -u)" -ne 0 ]]; then
  echo "Error: please run as root (sudo bash ...)." >&2
  exit 1
fi

export DEBIAN_FRONTEND=noninteractive

echo "==> [1/6] Installing prerequisites..."
apt-get update -qq
apt-get install -y -qq curl openssl ufw uuid-runtime ca-certificates >/dev/null

if [[ -z "$PUBLIC_HOST" ]]; then
  PUBLIC_HOST="$(curl -4 -fsS --max-time 8 https://api.ipify.org)"
fi

echo "==> [2/6] Applying BBR + fq + 32MB buffer sysctl tuning..."
cat > /etc/sysctl.d/99-proxy-bbr.conf <<'EOF'
net.core.default_qdisc=fq
net.ipv4.tcp_congestion_control=bbr
net.core.rmem_max=33554432
net.core.wmem_max=33554432
net.ipv4.tcp_mem=65536 98304 131072
net.ipv4.tcp_rmem=4096 131072 33554432
net.ipv4.tcp_wmem=4096 131072 33554432
net.ipv4.tcp_fastopen=3
net.ipv4.tcp_slow_start_after_idle=0
net.ipv4.tcp_mtu_probing=1
net.ipv4.tcp_notsent_lowat=4294967295
net.core.netdev_max_backlog=16384
net.core.somaxconn=32768
EOF
sysctl --system >/dev/null

echo "==> [3/6] Installing & configuring Xray (VLESS + Reality + XTLS-Vision on TCP 443)..."
if ! command -v xray >/dev/null 2>&1; then
  bash -c "$(curl -fsSL https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install >/dev/null
fi

XRAY_UUID="$(uuidgen | tr '[:upper:]' '[:lower:]')"
KEY_OUT="$(xray x25519)"
# Compatible with both older ("Private key:" / "Public key:") and newer ("PrivateKey:" / "Password:") xray x25519 outputs
REALITY_PRIV="$(echo "$KEY_OUT" | awk -F': ' '/Private/{print $2; exit}' | tr -d ' \r\n')"
REALITY_PUB="$(echo "$KEY_OUT" | awk -F': ' '/Public|Password/{print $2; exit}' | tr -d ' \r\n')"
REALITY_SID="$(openssl rand -hex 4)"
REALITY_ROOT_DOMAIN="$(echo "$REALITY_SNI" | awk -F. '{if (NF>=2) print $(NF-1)"."$NF; else print $0}')"

mkdir -p /usr/local/etc/xray
cat > /usr/local/etc/xray/config.json <<EOF
{
  "log": {
    "loglevel": "warning"
  },
  "inbounds": [
    {
      "port": 443,
      "protocol": "vless",
      "settings": {
        "clients": [
          {
            "id": "${XRAY_UUID}",
            "flow": "xtls-rprx-vision"
          }
        ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "tcp",
        "security": "reality",
        "realitySettings": {
          "show": false,
          "dest": "${REALITY_SNI}:443",
          "xver": 0,
          "serverNames": [
            "${REALITY_SNI}",
            "${REALITY_ROOT_DOMAIN}"
          ],
          "privateKey": "${REALITY_PRIV}",
          "maxTimeDiff": 60000,
          "shortIds": [
            "${REALITY_SID}"
          ]
        },
        "sockopt": {
          "tcpFastOpen": true,
          "tcpNoDelay": true,
          "tcpKeepAliveInterval": 30,
          "tcpKeepAliveIdle": 300
        }
      },
      "sniffing": {
        "enabled": true,
        "destOverride": ["http", "tls", "quic"],
        "routeOnly": true
      }
    }
  ],
  "outbounds": [
    {
      "protocol": "freedom",
      "tag": "direct",
      "settings": {
        "domainStrategy": "UseIPv4"
      },
      "streamSettings": {
        "sockopt": {
          "tcpFastOpen": true,
          "tcpNoDelay": true
        }
      }
    },
    {
      "protocol": "blackhole",
      "tag": "block"
    }
  ],
  "routing": {
    "domainStrategy": "IPIfNonMatch",
    "rules": [
      {
        "type": "field",
        "protocol": ["bittorrent"],
        "outboundTag": "block"
      },
      {
        "type": "field",
        "ip": ["geoip:private"],
        "outboundTag": "block"
      }
    ]
  }
}
EOF

systemctl enable --now xray
systemctl restart xray

echo "==> [4/6] Installing & configuring Hysteria2 (UDP 443)..."
if ! command -v hysteria >/dev/null 2>&1; then
  curl -fsSL https://get.hy2.sh/ | bash >/dev/null
fi

mkdir -p /etc/hysteria
EC_TMP="$(mktemp)"
trap 'rm -f "$EC_TMP"' EXIT
openssl ecparam -name prime256v1 -out "$EC_TMP"
openssl req -x509 -nodes -newkey "ec:${EC_TMP}" \
  -keyout /etc/hysteria/server.key \
  -out /etc/hysteria/server.crt \
  -subj "/CN=${HY2_SNI}" \
  -days 36500 2>/dev/null
rm -f "$EC_TMP"

if id -u hysteria >/dev/null 2>&1; then
  chown hysteria:hysteria /etc/hysteria/server.key /etc/hysteria/server.crt
fi
chmod 600 /etc/hysteria/server.key
chmod 644 /etc/hysteria/server.crt

HY2_PASS="$(openssl rand -hex 16)"

cat > /etc/hysteria/config.yaml <<EOF
listen: :443

tls:
  cert: /etc/hysteria/server.crt
  key: /etc/hysteria/server.key

auth:
  type: password
  password: ${HY2_PASS}

masquerade:
  type: proxy
  proxy:
    url: https://${HY2_SNI}/
    rewriteHost: true

bandwidth:
  up: ${HY2_MBPS} mbps
  down: ${HY2_MBPS} mbps

ignoreClientBandwidth: false
EOF

if id -u hysteria >/dev/null 2>&1; then
  chown hysteria:hysteria /etc/hysteria/config.yaml
fi
chmod 600 /etc/hysteria/config.yaml

systemctl enable --now hysteria-server
systemctl restart hysteria-server

echo "==> [5/6] Configuring UFW (limit 22/tcp, allow 443/tcp & 443/udp)..."
ufw limit 22/tcp >/dev/null
ufw allow 443/tcp >/dev/null
ufw allow 443/udp >/dev/null
ufw --force enable >/dev/null

echo "==> [6/6] Verifying services & listeners..."
sleep 2
systemctl is-active --quiet xray || { echo "ERROR: xray failed to start" >&2; exit 1; }
systemctl is-active --quiet hysteria-server || { echo "ERROR: hysteria-server failed to start" >&2; exit 1; }
ss -tulnp | grep ":443"

HY2_URI="hysteria2://${HY2_PASS}@${PUBLIC_HOST}:443/?sni=${HY2_SNI}&insecure=1#${LABEL}-Hy2"
VLESS_URI="vless://${XRAY_UUID}@${PUBLIC_HOST}:443?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${REALITY_SNI}&fp=chrome&pbk=${REALITY_PUB}&sid=${REALITY_SID}&type=tcp#${LABEL}"

cat <<EOF

====================================================================
DEPLOYMENT COMPLETE — SHARE URIs (KEEP PRIVATE)
====================================================================
${HY2_URI}
${VLESS_URI}
====================================================================
EOF

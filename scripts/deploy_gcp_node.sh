#!/usr/bin/env bash
# Provision a GCP e2-micro (PREMIUM tier) VM and install the dual-protocol 443 proxy stack
# (Hysteria2 UDP 443 + Xray VLESS-Reality TCP 443 + BBR tuning + UFW).
#
# Usage:
#   bash scripts/deploy_gcp_node.sh \
#     --project my-gcp-project \
#     --zone asia-east1-b \
#     --name tw-node-01 \
#     --label GCP-TW

set -euo pipefail

PROJECT=""
ZONE="asia-east1-b"
INSTANCE_NAME=""
LABEL="GCP-NODE"
MACHINE_TYPE="e2-micro"
DISK_SIZE="10GB"
NETWORK_TAG="proxy-server"
FIREWALL_RULE="allow-proxy-443"
REALITY_SNI="www.amd.com"
HY2_SNI="www.bing.com"
HY2_MBPS="300"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --project) PROJECT="$2"; shift 2 ;;
    --zone) ZONE="$2"; shift 2 ;;
    --name) INSTANCE_NAME="$2"; shift 2 ;;
    --label) LABEL="$2"; shift 2 ;;
    --machine-type) MACHINE_TYPE="$2"; shift 2 ;;
    --reality-sni) REALITY_SNI="$2"; shift 2 ;;
    --hy2-sni) HY2_SNI="$2"; shift 2 ;;
    --hy2-mbps) HY2_MBPS="$2"; shift 2 ;;
    -h|--help)
      sed -n '2,12p' "$0"
      exit 0
      ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

if [[ -z "$PROJECT" || -z "$INSTANCE_NAME" ]]; then
  echo "Error: --project and --name are required." >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL_SCRIPT="$SCRIPT_DIR/install_node_stack.sh"

if [[ ! -f "$INSTALL_SCRIPT" ]]; then
  echo "Error: missing $INSTALL_SCRIPT" >&2
  exit 1
fi

echo "==> [1/4] Ensuring VPC firewall rule ($FIREWALL_RULE: tcp:443, udp:443)..."
if ! gcloud compute firewall-rules describe "$FIREWALL_RULE" --project="$PROJECT" >/dev/null 2>&1; then
  gcloud compute firewall-rules create "$FIREWALL_RULE" \
    --project="$PROJECT" \
    --direction=INGRESS \
    --priority=1000 \
    --network=default \
    --action=ALLOW \
    --rules=tcp:443,udp:443 \
    --source-ranges=0.0.0.0/0 \
    --target-tags="$NETWORK_TAG"
else
  echo "    Firewall rule $FIREWALL_RULE already exists."
fi

echo "==> [2/4] Creating GCP VM $INSTANCE_NAME ($MACHINE_TYPE, PREMIUM tier) in $ZONE..."
if gcloud compute instances describe "$INSTANCE_NAME" --project="$PROJECT" --zone="$ZONE" >/dev/null 2>&1; then
  echo "    VM $INSTANCE_NAME already exists; skipping creation."
else
  gcloud compute instances create "$INSTANCE_NAME" \
    --project="$PROJECT" \
    --zone="$ZONE" \
    --machine-type="$MACHINE_TYPE" \
    --network-interface="network-tier=PREMIUM,subnet=default" \
    --tags="$NETWORK_TAG" \
    --image-family=ubuntu-2204-lts \
    --image-project=ubuntu-os-cloud \
    --boot-disk-size="$DISK_SIZE" \
    --boot-disk-type=pd-standard
fi

EXTERNAL_IP="$(gcloud compute instances describe "$INSTANCE_NAME" \
  --project="$PROJECT" \
  --zone="$ZONE" \
  --format='get(networkInterfaces[0].accessConfigs[0].natIP)')"

echo "    External IP: $EXTERNAL_IP"

echo "==> [3/4] Waiting for SSH readiness and uploading install_node_stack.sh..."
for attempt in $(seq 1 12); do
  if gcloud compute scp "$INSTALL_SCRIPT" "${INSTANCE_NAME}:/tmp/install_node_stack.sh" \
      --project="$PROJECT" --zone="$ZONE" --quiet >/dev/null 2>&1; then
    break
  fi
  if [[ "$attempt" -eq 12 ]]; then
    echo "Error: SSH/SCP did not become ready in time." >&2
    exit 1
  fi
  sleep 5
done

echo "==> [4/4] Running dual-protocol installer on $INSTANCE_NAME..."
gcloud compute ssh "$INSTANCE_NAME" \
  --project="$PROJECT" \
  --zone="$ZONE" \
  --command="sudo bash /tmp/install_node_stack.sh \
    --label '${LABEL}' \
    --host '${EXTERNAL_IP}' \
    --reality-sni '${REALITY_SNI}' \
    --hy2-sni '${HY2_SNI}' \
    --hy2-mbps '${HY2_MBPS}' && rm -f /tmp/install_node_stack.sh"

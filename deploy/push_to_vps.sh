#!/usr/bin/env bash
set -euo pipefail

# One-command deploy from Mac to Ubuntu VPS:
#   bash deploy/push_to_vps.sh root@YOUR_VPS_IP

if [ $# -lt 1 ]; then
  echo "Usage: bash deploy/push_to_vps.sh <user@vps-ip>"
  exit 1
fi

TARGET="$1"
LOCAL_DIR="/Users/singhrishhhhh/.gemini/antigravity/scratch/cold-email-outreach"
REMOTE_DIR="/opt/cold-email-outreach"

echo "==> Syncing Cold Email Outreach & CRM to $TARGET:$REMOTE_DIR..."
ssh "$TARGET" "mkdir -p $REMOTE_DIR"
rsync -avz --delete "$LOCAL_DIR/" "$TARGET:$REMOTE_DIR/"

echo "==> Configuring 0.0.0.0 bind on VPS for remote CRM access..."
ssh "$TARGET" "sed -i 's/^CRM_BIND=.*/CRM_BIND=0.0.0.0/' $REMOTE_DIR/.env"

echo "==> Running setup_vps.sh on $TARGET..."
ssh "$TARGET" "bash $REMOTE_DIR/deploy/setup_vps.sh"

echo "==> Done! Open your CRM at: http://${TARGET#*@}:8787"

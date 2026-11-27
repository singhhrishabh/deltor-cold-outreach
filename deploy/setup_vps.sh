#!/usr/bin/env bash
set -euo pipefail

# Ubuntu 22.04 / 24.04 VPS Setup Script for 24/7 Cold Email Outreach & CRM
# Run as root (or with sudo) on the target VPS inside /opt/cold-email-outreach

APP_DIR="/opt/cold-email-outreach"
cd "$APP_DIR"

echo "==> Installing system dependencies (ruby, sqlite3, dnsutils, build tools)..."
apt-get update -y
apt-get install -y ruby ruby-dev sqlite3 dnsutils curl

echo "==> Ensuring WEBrick gem is available (required on Ruby 3.x)..."
ruby -e "require 'webrick'" 2>/dev/null || gem install webrick

echo "==> Initializing CRM SQLite database..."
ruby "$APP_DIR/scripts/crm_cli.rb" init

echo "==> Installing 24/7 systemd service for CRM Dashboard..."
cp "$APP_DIR/deploy/deltor-crm.service" /etc/systemd/system/deltor-crm.service
systemctl daemon-reload
systemctl enable deltor-crm.service
systemctl restart deltor-crm.service

echo "==> Installing 24/7 Mon-Sat 8:30 AM Asia/Dubai cron job..."
CRON_LINE="CRON_TZ=Asia/Dubai"
JOB_LINE="30 8 * * 1-6 cd $APP_DIR && /usr/bin/ruby $APP_DIR/scripts/autonomous_runner.rb >> $APP_DIR/outreach/cron.log 2>&1"

(crontab -l 2>/dev/null | grep -v "autonomous_runner.rb" | grep -v "CRON_TZ=Asia/Dubai" || true; echo "$CRON_LINE"; echo "$JOB_LINE") | crontab -

echo "==> Setup complete!"
echo "CRM service status:"
systemctl --no-pager status deltor-crm.service || true
echo "Active crontab:"
crontab -l

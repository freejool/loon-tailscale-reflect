#!/usr/bin/env bash
# Run with sudo after editing IOS_IP in loon-reflect.service.
set -euo pipefail
cd "$(dirname "$0")"
if grep -q 'IOS_IP=100.x.x.x' loon-reflect.service; then
  echo "Edit IOS_IP in loon-reflect.service first (iPhone Tailscale IP)." >&2
  exit 1
fi
install -m 0755 loon-reflect.sh /usr/local/sbin/loon-reflect.sh
install -m 0644 loon-reflect.service /etc/systemd/system/loon-reflect.service
systemctl daemon-reload
systemctl enable --now loon-reflect.service
systemctl --no-pager status loon-reflect.service || true
nft list table ip loon_reflect

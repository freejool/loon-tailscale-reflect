#!/usr/bin/env bash
# Loon loopback external reflector via Tailscale
#
# Reflects traffic destined for 10.7.0.1 (the loopback address used by
# SideStore and similar tools) back to the iPhone, via an always-on
# Linux host on the same tailnet. Replaces Loon IP Rewrite reflect
# (removed in Loon 3.5.4) and LocalDevVPN.
#
# Usage:
#   IOS_IP=100.x.x.x ./loon-reflect.sh          # install rules + advertise route
#   IOS_IP=100.x.x.x ./loon-reflect.sh remove   # tear down
#
# IOS_IP is the iPhone's Tailscale IP (Loon's embedded Tailscale node).
# Run as root (systemd unit does). Requires: tailscale, nftables.
set -euo pipefail

IOS_IP="${IOS_IP:?set IOS_IP to the iPhone Tailscale IP, e.g. IOS_IP=100.64.1.2}"
REFLECT_IP="10.7.0.1"
NAS_IP="$(tailscale ip -4 | head -n 1)"

if [[ -z "${NAS_IP}" ]]; then
  echo "No Tailscale IPv4 found; is tailscaled logged in and online?" >&2
  exit 1
fi

# Read currently advertised routes so we never clobber existing ones.
# PrimaryRoutes lists approved routes; if you advertised routes that are
# still pending approval, approve them first or they will be dropped here.
current_routes() {
  tailscale status --self --json \
    | awk '/"PrimaryRoutes": \[/{f=1;next} f&&/\]/{f=0} f{gsub(/[" ,]/,""); if(length($0)) print}' \
    | grep -vx "${REFLECT_IP}/32" || true
}

join_routes() {
  local IFS=,
  echo "$*"
}

if [[ "${1:-}" == "remove" ]]; then
  nft delete table ip loon_reflect 2>/dev/null || true
  iptables -D FORWARD -i tailscale0 -o tailscale0 -s "${IOS_IP}" -d "${IOS_IP}" -j ACCEPT 2>/dev/null || true
  mapfile -t base < <(current_routes)
  tailscale set --advertise-routes="$(join_routes "${base[@]}")"
  echo "Removed loon_reflect rules and ${REFLECT_IP}/32 advertisement."
  exit 0
fi

# 1. IPv4 forwarding, persisted across reboot
printf 'net.ipv4.ip_forward = 1\n' > /etc/sysctl.d/99-loon-reflect.conf
sysctl -w net.ipv4.ip_forward=1 >/dev/null

# 2. Advertise 10.7.0.1/32 alongside whatever is already advertised.
#    Approve it afterwards in the Tailscale admin console.
mapfile -t base < <(current_routes)
tailscale set --advertise-routes="$(join_routes "${base[@]}" "${REFLECT_IP}/32")"

# 3. Independent nftables table: only this phone's traffic to 10.7.0.1.
#    DNAT rewrites destination to the phone itself; SNAT makes the
#    return path symmetric through this host.
nft delete table ip loon_reflect 2>/dev/null || true
nft -f - <<EOF
table ip loon_reflect {
    chain prerouting {
        type nat hook prerouting priority dstnat - 10; policy accept;
        iifname "tailscale0" ip saddr ${IOS_IP} ip daddr ${REFLECT_IP} counter dnat to ${IOS_IP}
    }
    chain postrouting {
        type nat hook postrouting priority srcnat - 10; policy accept;
        oifname "tailscale0" ip saddr ${IOS_IP} ip daddr ${IOS_IP} counter snat to ${NAS_IP}
    }
}
EOF

# 4. Docker sets FORWARD policy DROP; allow the hairpin through.
if command -v iptables >/dev/null 2>&1 && iptables -S FORWARD 2>/dev/null | grep -q '^-P FORWARD DROP'; then
  iptables -C FORWARD -i tailscale0 -o tailscale0 -s "${IOS_IP}" -d "${IOS_IP}" -j ACCEPT 2>/dev/null \
    || iptables -I FORWARD 1 -i tailscale0 -o tailscale0 -s "${IOS_IP}" -d "${IOS_IP}" -j ACCEPT
fi

nft list table ip loon_reflect

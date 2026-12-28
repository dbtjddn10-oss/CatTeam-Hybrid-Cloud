#!/usr/bin/env bash
# Reproduction script for fresh Rocky Linux 8.10 lab VMs. Use VMware console.
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo 'Run with sudo.' >&2; exit 1; }
case "${1:-}" in
  router) expected=hack-router; address=172.16.10.10/24 ;;
  server) expected=hack-server; address=172.16.10.20/24 ;;
  *) echo "Usage: sudo $0 router|server" >&2; exit 2 ;;
esac
[[ $(hostname -s) == "$expected" ]] || { echo "Expected hostname: $expected" >&2; exit 1; }
LAN_PROFILE=${LAN_PROFILE:-ens192}
nmcli connection show "$LAN_PROFILE" >/dev/null
nmcli connection modify "$LAN_PROFILE" ipv4.method manual ipv4.addresses "$address" ipv4.gateway '' ipv4.never-default yes ipv4.may-fail no connection.autoconnect yes
if [[ $1 == server ]]; then
  nmcli connection modify "$LAN_PROFILE" ipv4.routes '100.64.0.0/10 172.16.10.10,10.0.0.0/16 172.16.10.10'
fi
nmcli connection up "$LAN_PROFILE"
ip -br addr
ip route

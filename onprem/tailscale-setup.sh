#!/usr/bin/env bash
# Fresh hack-router only. Authenticate interactively; no auth key stored.
set -euo pipefail
[[ $EUID -eq 0 && $(hostname -s) == hack-router ]] || { echo 'Run as root on hack-router only.' >&2; exit 1; }
dnf install -y dnf-plugins-core
if ! command -v tailscale >/dev/null; then
  dnf config-manager --add-repo https://pkgs.tailscale.com/stable/rhel/8/tailscale.repo
  dnf install -y tailscale
fi
systemctl enable --now tailscaled
printf '%s\n' 'net.ipv4.ip_forward = 1' > /etc/sysctl.d/99-tailscale.conf
sysctl -p /etc/sysctl.d/99-tailscale.conf
tailscale up --advertise-routes=172.16.10.0/24 --accept-routes --snat-subnet-routes=false
# Tailnet admin must approve 172.16.10.0/24 and the AWS 10.0.0.0/16 route.
tailscale status
sysctl net.ipv4.ip_forward

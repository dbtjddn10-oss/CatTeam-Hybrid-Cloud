#!/usr/bin/env bash
# Reproduction of tested active policies; run only on the intended fresh lab VM.
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo 'Run with sudo.' >&2; exit 1; }
role=${1:-}
case "$role" in router|server) ;; *) echo "Usage: sudo $0 router|server" >&2; exit 2;; esac
[[ $(hostname -s) == "hack-$role" ]] || { echo "Expected hostname hack-$role" >&2; exit 1; }
firewall-cmd --state
cp -a /etc/firewalld "/root/firewalld-backup-$(date +%Y%m%d-%H%M%S)-$$"
aws_subnets=(10.0.3.0/24 10.0.4.0/24 10.0.5.0/24 10.0.6.0/24)
if [[ $role == router ]]; then
  ip link show tailscale0 >/dev/null
  if ! firewall-cmd --permanent --get-zones | tr ' ' '\n' | grep -Fxq catteam-ts; then
    firewall-cmd --permanent --new-zone=catteam-ts
  fi
  # tailscale0 must not be assigned to another explicit zone before this step.
  firewall-cmd --permanent --zone=catteam-ts --add-interface=tailscale0
  for policy in ct-aws-to-lan ct-lan-to-aws; do
    if ! firewall-cmd --permanent --get-policies | tr ' ' '\n' | grep -Fxq "$policy"; then
      firewall-cmd --permanent --new-policy="$policy"
    fi
    firewall-cmd --permanent --policy="$policy" --set-priority=-100
    firewall-cmd --permanent --policy="$policy" --set-target=CONTINUE
  done
  firewall-cmd --permanent --policy=ct-aws-to-lan --add-ingress-zone=catteam-ts
  firewall-cmd --permanent --policy=ct-aws-to-lan --add-egress-zone=public
  firewall-cmd --permanent --policy=ct-lan-to-aws --add-ingress-zone=public
  firewall-cmd --permanent --policy=ct-lan-to-aws --add-egress-zone=catteam-ts
  for subnet in "${aws_subnets[@]}"; do
    firewall-cmd --permanent --policy=ct-aws-to-lan --add-rich-rule="rule family=\"ipv4\" source address=\"$subnet\" destination address=\"172.16.10.20/32\" port port=\"5432\" protocol=\"tcp\" accept"
  done
  for subnet in 10.0.5.0/24 10.0.6.0/24; do
    firewall-cmd --permanent --policy=ct-lan-to-aws --add-rich-rule="rule family=\"ipv4\" source address=\"172.16.10.20/32\" destination address=\"$subnet\" port port=\"5432\" protocol=\"tcp\" accept"
  done
  firewall-cmd --permanent --policy=ct-aws-to-lan --add-rich-rule='rule family="ipv4" source address="10.0.0.0/16" destination address="172.16.10.0/24" protocol value="icmp" accept'
  firewall-cmd --permanent --policy=ct-lan-to-aws --add-rich-rule='rule family="ipv4" source address="172.16.10.0/24" destination address="10.0.0.0/16" protocol value="icmp" accept'
else
  for subnet in "${aws_subnets[@]}"; do
    firewall-cmd --permanent --zone=public --add-rich-rule="rule family=\"ipv4\" source address=\"$subnet\" port port=\"5432\" protocol=\"tcp\" accept"
  done
  firewall-cmd --permanent --zone=public --add-rich-rule='rule family="ipv4" source address="172.16.10.0/24" service name="http" accept'
fi
firewall-cmd --check-config
firewall-cmd --reload
firewall-cmd --get-active-zones
if [[ $role == router ]]; then
  firewall-cmd --info-policy=ct-aws-to-lan
  firewall-cmd --info-policy=ct-lan-to-aws
else
  firewall-cmd --zone=public --list-all
fi

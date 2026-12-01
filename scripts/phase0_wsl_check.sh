#!/usr/bin/env bash
# Read-only checks; report each status without treating missing services as installation requests.
printf "Captured at: "
date -Iseconds
uname -r
free -h
df -hT / /mnt/c /mnt/d
ip -brief address
ip route
if command -v wslinfo >/dev/null 2>&1; then
  wslinfo --networking-mode
else
  echo 'wslinfo unavailable; networking mode remains unverified'
fi
curl -sS --noproxy '*' --connect-timeout 3 --max-time 5 \
  http://127.0.0.1:11434/api/tags

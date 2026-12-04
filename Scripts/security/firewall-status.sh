#!/usr/bin/env bash

# SOLEN-META:
# name: security/firewall-status
# summary: Show firewall status across ufw/nftables/iptables (read-only)
# requires: ufw,nft,iptables (any)
# tags: security,firewall,info
# verbs: info,check
# since: 0.1.0
# breaking: false
# outputs: status, summary, details
# root: false

set -euo pipefail

THIS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "${THIS_DIR}/../lib/solen.sh"
solen_init_flags

usage() {
  echo "Usage: $(basename "$0") [--json]"
}

while [[ $# -gt 0 ]]; do
  if solen_parse_common_flag "$1"; then
    shift
    continue
  fi
  case "$1" in -h | --help)
    usage
    exit 0
    ;;
  --)
    shift
    break
    ;;
  -*)
    solen_err "unknown: $1"
    usage
    exit 1
    ;;
  *) break ;; esac
done

kind="none"
enabled=false
details=""
# Reading firewall state needs root; without it we can't tell, so say so
# instead of reporting "disabled".
SUDO=""
if [[ $EUID -ne 0 ]] && sudo -n true 2> /dev/null; then SUDO="sudo -n"; fi
readable=true
if solen_firewalld_active; then
  kind="firewalld"
  enabled=true
  zone="$(firewall-cmd --get-default-zone 2> /dev/null || $SUDO firewall-cmd --get-default-zone 2> /dev/null || true)"
  out=$($SUDO firewall-cmd --list-all ${zone:+--zone="$zone"} 2> /dev/null) || out=$(firewall-cmd --list-all 2> /dev/null) || readable=false
  details="$out"
elif command -v ufw > /dev/null 2>&1; then
  kind="ufw"
  out=$($SUDO ufw status verbose 2> /dev/null) || readable=false
  grep -qi '^status: active' <<< "$out" && enabled=true || enabled=false
  details="$out"
elif command -v nft > /dev/null 2>&1; then
  kind="nftables"
  out=$($SUDO nft list ruleset 2> /dev/null) || readable=false
  # "enabled" = some base chain on the input hook that doesn't just accept
  if grep -q 'hook input' <<< "$out" && grep -Eq 'policy drop|drop$|reject' <<< "$out"; then enabled=true; fi
  details="$out"
elif command -v iptables > /dev/null 2>&1; then
  kind="iptables"
  out=$($SUDO iptables -S 2> /dev/null) || readable=false
  # Policy lines always exist; enabled = INPUT not wide open
  if grep -Eq '^-P INPUT (DROP|REJECT)' <<< "$out" || grep -Eq '^-A INPUT .*-j (DROP|REJECT)' <<< "$out"; then enabled=true; fi
  details="$out"
fi

st="ok"
summary="${kind} $($enabled && echo enabled || echo disabled)"
if [[ "$kind" != none && "$readable" == false ]]; then
  st="warn"
  summary="${kind} state unknown (needs root)"
fi
if [[ $SOLEN_FLAG_JSON -eq 1 ]]; then
  printf '{"status":"%s","summary":"%s","ts":"%s","host":"%s","details":{"kind":"%s","enabled":%s,"readable":%s,"raw":"%s"}}\n' \
    "$st" "$(solen_json_escape "$summary")" "$(solen_ts)" "$(solen_json_escape "$(solen_host)")" "$kind" "$enabled" "$readable" "$(solen_json_escape "$details")"
else
  if [[ "$st" == warn ]]; then
    solen_warn "$summary"
  elif $enabled; then solen_ok "$summary"; else solen_warn "$summary"; fi
fi
exit 0

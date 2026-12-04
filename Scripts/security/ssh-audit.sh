#!/usr/bin/env bash

# SOLEN-META:
# name: security/ssh-audit
# summary: Audit sshd_config for risky settings and emit JSON
# requires: awk,grep,sed
# tags: security,ssh,audit
# verbs: audit,info
# since: 0.2.0
# breaking: false
# outputs: status, summary, details, metrics
# root: false

set -Eeuo pipefail

THIS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "${THIS_DIR}/../lib/solen.sh"

conf="${SOLEN_SSHD_CONFIG:-/etc/ssh/sshd_config}"
if [[ ! -r "$conf" ]]; then
  printf '{"status":"error","summary":"sshd_config not readable","ts":"%s","host":"%s"}\n' "$(solen_ts)" "$(solen_json_escape "$(solen_host)")"
  exit 2
fi

# Effective values (first match wins, Includes honored; `sshd -T` when root)
permit_root=$(solen_sshd_value PermitRootLogin "$conf")
password_auth=$(solen_sshd_value PasswordAuthentication "$conf")
pubkey_auth=$(solen_sshd_value PubkeyAuthentication "$conf")
ciphers=$(solen_sshd_value Ciphers "$conf")
macs=$(solen_sshd_value MACs "$conf")
kex=$(solen_sshd_value KexAlgorithms "$conf")
[[ "$ciphers" == unset ]] && ciphers=""
[[ "$macs" == unset ]] && macs=""
[[ "$kex" == unset ]] && kex=""

weak=0
summary_parts=()
[[ "$permit_root" != "no" ]] && weak=$((weak + 1)) && summary_parts+=("PermitRootLogin=$permit_root")
[[ "$password_auth" != "no" ]] && weak=$((weak + 1)) && summary_parts+=("PasswordAuthentication=$password_auth")
if printf '%s' "$ciphers" | grep -qiE '(arcfour|rc4|des)'; then
  weak=$((weak + 1))
  summary_parts+=("weak-cipher")
fi
if printf '%s' "$macs" | grep -qiE '(hmac-md5|umac-96)'; then
  weak=$((weak + 1))
  summary_parts+=("weak-mac")
fi
if printf '%s' "$kex" | grep -qiE 'diffie-hellman-group1-sha1'; then
  weak=$((weak + 1))
  summary_parts+=("weak-kex")
fi

status="ok"
[[ $weak -gt 0 ]] && status="warn"
summary="ssh audit: ${status}; ${summary_parts[*]:-ok}"

printf '{"status":"%s","summary":"%s","ts":"%s","host":"%s","details":{"PermitRootLogin":"%s","PasswordAuthentication":"%s","PubkeyAuthentication":"%s","ciphers":"%s","macs":"%s","kex":"%s"},"metrics":{"issues":%d}}\n' \
  "$status" "$(printf '%s' "$summary" | sed 's/\\/\\\\/g; s/"/\\"/g')" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(hostname 2> /dev/null || uname -n)" \
  "$(solen_json_escape "$permit_root")" "$(solen_json_escape "$password_auth")" "$(solen_json_escape "$pubkey_auth")" "$(solen_json_escape "$ciphers")" "$(solen_json_escape "$macs")" "$(solen_json_escape "$kex")" "$weak"

exit 0

#!/usr/bin/env bash
# Minimal SOLEN shared helpers for scripts

# Do NOT set -e/-u here; these files are sourced by scripts that manage shell opts

solen_ts() { date -u +"%Y-%m-%dT%H:%M:%SZ"; }
solen_host() { hostname 2> /dev/null || uname -n; }

# Flags: default to verify-by-default, dry-run unless --yes is given
solen_init_flags() {
  : "${SOLEN_FLAG_YES:=0}"
  : "${SOLEN_FLAG_JSON:=${SOLEN_JSON:-0}}"
  : "${SOLEN_FLAG_DRYRUN:=1}"
  # SOLEN_ASSUME_YES=1 is the documented non-interactive equivalent of --yes
  # (used by systemd units and automation)
  if [ "${SOLEN_ASSUME_YES:-0}" = "1" ]; then SOLEN_FLAG_YES=1; fi
  if [ "${SOLEN_FLAG_YES}" = "1" ]; then SOLEN_FLAG_DRYRUN=0; fi
}

# Parse a common flag; echo nothing, return 0 if handled
solen_parse_common_flag() {
  case "$1" in
    --yes | -y)
      SOLEN_FLAG_YES=1
      SOLEN_FLAG_DRYRUN=0
      return 0
      ;;
    --dry-run)
      SOLEN_FLAG_DRYRUN=1
      return 0
      ;;
    --json)
      SOLEN_FLAG_JSON=1
      return 0
      ;;
  esac
  return 1
}

# Styled messages
solen_info() { echo -e "\033[0;36mℹ️  $*\033[0m"; }
solen_ok() { echo -e "\033[0;32m✅ $*\033[0m"; }
solen_warn() { echo -e "\033[0;33m⚠️  $*\033[0m"; }
solen_err() { echo -e "\033[0;31m❌ $*\033[0m" 1>&2; }

# solen_spin "message" cmd [args...]
# Runs cmd with its output captured; shows a spinner on a terminal, then
# "✓ message" or "✗ message" plus the last lines of output on failure.
# Returns cmd's exit code. Run `sudo -v` first if cmd may prompt for a password.
solen_spin() {
  local msg="$1"
  shift
  local log rc=0
  log="$(mktemp)"
  if [[ -t 2 && "${SOLEN_FLAG_JSON:-0}" != "1" && "${SOLEN_PLAIN:-0}" != "1" ]]; then
    local -a frames=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏')
    local i=0 pid
    "$@" > "$log" 2>&1 &
    pid=$!
    while kill -0 "$pid" 2> /dev/null; do
      printf '\r  \033[0;36m%s\033[0m %s' "${frames[i % 10]}" "$msg" >&2
      i=$((i + 1))
      sleep 0.1
    done
    wait "$pid" || rc=$?
    printf '\r\033[K' >&2
    if [[ $rc -eq 0 ]]; then
      printf '  \033[0;32m✓\033[0m %s\n' "$msg" >&2
    else
      printf '  \033[0;31m✗\033[0m %s (exit %s)\n' "$msg" "$rc" >&2
    fi
  else
    "$@" > "$log" 2>&1 || rc=$?
    if [[ $rc -eq 0 ]]; then
      printf '  [ok] %s\n' "$msg" >&2
    else
      printf '  [failed] %s (exit %s)\n' "$msg" "$rc" >&2
    fi
  fi
  if [[ $rc -ne 0 ]]; then
    tail -n 15 "$log" | sed 's/^/      /' >&2
  fi
  rm -f "$log"
  return "$rc"
}

# Section header for human-readable output
solen_head() { echo -e "\033[0;34m--- $* ---\033[0m"; }

# JSON string escaper: backslash, quote, tab, CR, and embedded newlines
solen_json_escape() {
  printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/\t/\\t/g' -e 's/\r/\\r/g' |
    awk 'NR>1{printf "\\n"} {printf "%s", $0}'
}

# Emit a single JSON record with optional extra fields
# Usage: solen_json_record <status> <summary> <actions_text> <extra_json_fields>
solen_json_record() {
  local status="$1" summary="$2" actions_text="${3:-}" extra="${4:-}"
  local host
  host="$(solen_host)"
  # Convert actions_text (newline-separated) to JSON array
  local actions_json="[]"
  if [ -n "$actions_text" ]; then
    actions_json="["
    local first=1
    while IFS= read -r line; do
      [ -z "$line" ] && continue
      local e
      e="$(solen_json_escape "$line")"
      if [ $first -eq 0 ]; then actions_json+=" ,"; else first=0; fi
      actions_json+="\"$e\""
    done << EOF
${actions_text}
EOF
    actions_json+="]"
  fi
  printf '{"status":"%s","summary":"%s","ts":"%s","host":"%s","actions":%s%s}\n' \
    "$(solen_json_escape "$status")" "$(solen_json_escape "$summary")" "$(solen_ts)" "$(solen_json_escape "$host")" "$actions_json" \
    "${extra:+,${extra}}"
}

# Convenience: emit a JSON record with a ready-made details fragment
# Usage: solen_json_record_full <status> <summary> <details_json_fragment>
solen_json_record_full() {
  local status="$1" summary="$2" details_fragment="$3"
  solen_json_record "$status" "$summary" "" "$details_fragment"
}

# Try to source policy helpers if available; otherwise permissive fallbacks
__SOLEN_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -f "${__SOLEN_LIB_DIR}/policy.sh" ]; then
  . "${__SOLEN_LIB_DIR}/policy.sh"
else
  solen_policy_allows_token() { return 0; }
  solen_policy_allows_service_restart() { return 0; }
  solen_policy_allows_prune_path() { return 0; }
fi

# --- sshd effective configuration ---
# sshd uses the FIRST value it reads for most keywords, Include files are read
# where the Include line appears, and everything after a Match line is
# conditional. Reading the last occurrence in sshd_config (as grep/awk would)
# reports the wrong value whenever drop-ins (e.g. cloud-init's
# sshd_config.d/50-cloud-init.conf) or SOLEN-managed blocks are involved.

# _solen_sshd_scan <lowercase-key> <file> [depth]
# Prints the first global value; returns 0 found, 1 not found, 2 hit Match.
_solen_sshd_scan() {
  local key="$1" f="$2" depth="${3:-0}" line k rest pat inc r
  [ "$depth" -gt 8 ] && return 1
  [ -r "$f" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%%#*}"
    line="${line/=/ }"
    read -r k rest <<< "$line"
    [ -z "$k" ] && continue
    k="$(printf '%s' "$k" | tr '[:upper:]' '[:lower:]')"
    case "$k" in
      match) return 2 ;;
      include)
        for pat in $rest; do
          case "$pat" in /*) ;; *) pat="/etc/ssh/$pat" ;; esac
          for inc in $pat; do
            [ -e "$inc" ] || continue
            _solen_sshd_scan "$key" "$inc" $((depth + 1))
            r=$?
            [ $r -eq 0 ] && return 0
          done
        done
        ;;
      "$key")
        printf '%s\n' "$rest"
        return 0
        ;;
    esac
  done < "$f"
  return 1
}

# True when firewalld is installed and running. On RHEL/Fedora firewalld owns
# the nftables ruleset, so callers should prefer it over raw nft/iptables.
solen_firewalld_active() {
  command -v firewall-cmd > /dev/null 2>&1 || return 1
  if command -v systemctl > /dev/null 2>&1 && systemctl is-active --quiet firewalld 2> /dev/null; then
    return 0
  fi
  [ "$(firewall-cmd --state 2> /dev/null)" = "running" ]
}

# solen_sshd_value <Keyword> [config]
# Prints the effective global value of an sshd keyword, or "unset".
# Uses `sshd -T` when it works (needs root), else parses config + Includes.
solen_sshd_value() {
  local key conf="${2:-/etc/ssh/sshd_config}" v=""
  key="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
  if command -v sshd > /dev/null 2>&1 && [ "$conf" = "/etc/ssh/sshd_config" ]; then
    v="$(sshd -T 2> /dev/null | awk -v k="$key" 'tolower($1)==k { $1=""; sub(/^ +/, ""); print; exit }')"
  fi
  if [ -z "$v" ]; then
    v="$(_solen_sshd_scan "$key" "$conf")" || true
  fi
  printf '%s\n' "${v:-unset}"
}

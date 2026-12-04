#!/usr/bin/env bash

# SOLEN-META:
# name: security/ssh-harden
# summary: Harden sshd_config (no root login, no passwords, optional custom port) and safely reload
# requires: sshd,systemctl,sudo
# tags: security,ssh,harden
# verbs: audit,apply
# since: 0.2.0
# breaking: false
# outputs: status, summary, actions
# root: false (uses sudo)

set -euo pipefail

THIS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "${THIS_DIR}/../lib/solen.sh"
. "${THIS_DIR}/../lib/edit.sh"
solen_init_flags

usage() {
  cat << EOF
Usage: $(basename "$0") [--port N] [--permit-root no|prohibit-password|yes] [--password-auth no|yes] [--allow-groups g1,g2] \
                         [--max-auth-tries N] [--permit-empty-passwords no|yes] [--skip-preflight] \
                         [--restart] [--dry-run] [--json] [--yes]

Applies a hardened sshd_config:
  - PermitRootLogin no (default; configurable)
  - PasswordAuthentication no (default; configurable)
  - PubkeyAuthentication yes
  - Optional custom Port and AllowGroups
  - Optional MaxAuthTries and PermitEmptyPasswords

Safety:
  - Dry-run by default if --yes not provided.
  - Backups original to /etc/ssh/sshd_config.<ts>.bak
  - Validates with 'sshd -t -f <tmp>' before applying.
  - Preflight: if disabling password auth, ensure at least one authorized_keys exists (override with --skip-preflight)
  - Policy gates: tokens 'ssh-config-apply' and service restart allowance for ssh/sshd.
EOF
}

port=""
permit_root="no"
password_auth="no"
allow_groups=""
do_restart=0
skip_preflight=0
max_auth_tries=""
permit_empty=""
do_rollback=0

while [[ $# -gt 0 ]]; do
  if solen_parse_common_flag "$1"; then
    shift
    continue
  fi
  case "$1" in
    --port)
      port="${2:-}"
      shift 2
      ;;
    --permit-root)
      permit_root="${2:-no}"
      shift 2
      ;;
    --password-auth)
      password_auth="${2:-no}"
      shift 2
      ;;
    --allow-groups)
      allow_groups="${2:-}"
      shift 2
      ;;
    --max-auth-tries)
      max_auth_tries="${2:-}"
      shift 2
      ;;
    --permit-empty-passwords)
      permit_empty="${2:-no}"
      shift 2
      ;;
    --skip-preflight)
      skip_preflight=1
      shift
      ;;
    --rollback)
      do_rollback=1
      shift
      ;;
    --restart)
      do_restart=1
      shift
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    --)
      shift
      break
      ;;
    -*)
      solen_err "unknown option: $1"
      usage
      exit 1
      ;;
    *) break ;;
  esac
done

if ! solen_policy_allows_token "ssh-config-apply"; then
  if [[ ${SOLEN_FLAG_DRYRUN:-0} -eq 1 || ${SOLEN_FLAG_YES:-0} -eq 0 ]]; then
    policy_denied_dryrun=1
  else
    msg="policy refused: ssh-config-apply"
    [[ $SOLEN_FLAG_JSON -eq 1 ]] && solen_json_record error "$msg" "" "\"code\":4" || solen_err "$msg"
    exit 4
  fi
fi

# Rollback: restore latest backup and exit
if [[ $do_rollback -eq 1 ]]; then
  latest="$(ls -1t "${SOLEN_SSHD_CONFIG:-/etc/ssh/sshd_config}".*.bak 2> /dev/null | head -n1 || true)"
  if [[ -z "$latest" ]]; then
    solen_err "no backup files found to rollback"
    [[ $SOLEN_FLAG_JSON -eq 1 ]] && solen_json_record error "no backup for rollback" "" "\"code\":2"
    exit 2
  fi
  actions=$(
    cat << A
sudo install -m 0644 "$latest" "${SOLEN_SSHD_CONFIG:-/etc/ssh/sshd_config}"
if systemctl status ssh >/dev/null 2>&1; then sudo systemctl reload ssh || sudo systemctl restart ssh; else sudo systemctl reload sshd || sudo systemctl restart sshd; fi
A
  )
  if [[ $SOLEN_FLAG_DRYRUN -eq 1 || $SOLEN_FLAG_YES -eq 0 ]]; then
    if [[ $SOLEN_FLAG_JSON -eq 1 ]]; then
      solen_json_record ok "dry-run: rollback to $(basename "$latest")" "$actions" "\"would_change\":1"
    else
      solen_info "dry-run enforced (use --yes to apply)"
      printf '%s' "$actions"
    fi
    exit 0
  fi
  changed=0
  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    solen_info "$line"
    set +e
    bash -c "$line"
    rc=$?
    set -e
    if [[ $rc -eq 0 ]]; then changed=$((changed + 1)); else solen_warn "step failed rc=$rc: $line"; fi
  done <<< "$actions"
  if [[ $SOLEN_FLAG_JSON -eq 1 ]]; then
    solen_json_record ok "rollback applied" "$actions" "\"changed\":${changed},\"rolled_back\":true"
  else
    solen_ok "rollback applied (changed=${changed})"
  fi
  exit 0
fi

conf="${SOLEN_SSHD_CONFIG:-/etc/ssh/sshd_config}"
[[ -r "$conf" ]] || {
  solen_err "not readable: $conf"
  [[ $SOLEN_FLAG_JSON -eq 1 ]] && solen_json_record error "missing sshd_config" "" "\"code\":2"
  exit 2
}

ts="$(date -u +%Y%m%d-%H%M%S)"
tmp="$(mktemp -t solen.sshd_config.XXXXXX)"
trap 'rm -f "$tmp"' EXIT INT TERM
backup="${conf}.${ts}.bak"
block_begin="# >>> SOLEN ssh-harden (managed, do not edit) >>>"
block_end="# <<< SOLEN ssh-harden (managed) <<<"

# Prepare desired directives (only keywords listed here get touched)
declare -a set_lines
[[ -n "$port" ]] && set_lines+=("Port ${port}")
set_lines+=("PermitRootLogin ${permit_root}")
set_lines+=("PasswordAuthentication ${password_auth}")
set_lines+=("PubkeyAuthentication yes")
set_lines+=("KbdInteractiveAuthentication no")
set_lines+=("ChallengeResponseAuthentication no")
if [[ -n "$allow_groups" ]]; then
  # Collapse commas/whitespace to spaces
  groups_norm=$(echo "$allow_groups" | sed 's/,/ /g; s/\s\+/ /g')
  set_lines+=("AllowGroups ${groups_norm}")
fi
if [[ -n "$max_auth_tries" ]]; then
  set_lines+=("MaxAuthTries ${max_auth_tries}")
fi
if [[ -n "$permit_empty" ]]; then
  set_lines+=("PermitEmptyPasswords ${permit_empty}")
fi

# Preflight: ensure at least one authorized key when disabling password auth
if [[ $SOLEN_FLAG_DRYRUN -eq 0 && $SOLEN_FLAG_YES -eq 1 && $skip_preflight -eq 0 && "$password_auth" == "no" ]]; then
  keys_ok=0
  cand=("/root/.ssh/authorized_keys")
  if [[ -n "${SUDO_USER:-}" ]]; then cand+=("/home/${SUDO_USER}/.ssh/authorized_keys"); fi
  cand+=("/home/${USER}/.ssh/authorized_keys")
  for p in /home/*/.ssh/authorized_keys; do [[ -e "$p" ]] && cand+=("$p"); done
  for f in "${cand[@]}"; do
    set +e
    sudo sh -c "test -s '$f' && grep -vE '^(#|\s*$)' '$f' >/dev/null 2>&1"
    rc=$?
    set -e
    if [[ $rc -eq 0 ]]; then
      keys_ok=1
      break
    fi
  done
  if [[ $keys_ok -ne 1 ]]; then
    msg="preflight failed: disabling password auth but no non-empty authorized_keys found (use --skip-preflight to override)"
    if [[ $SOLEN_FLAG_JSON -eq 1 ]]; then
      solen_json_record error "$msg" "" "\"code\":12"
    else
      solen_err "$msg"
    fi
    exit 12
  fi
fi

# Build actions script (for dry-run display), in execution order
actions=$(
  cat << A
sudo /usr/sbin/sshd -t -f "$tmp"
sudo cp "$conf" "$backup"
sudo install -m 0644 "$tmp" "$conf"
A
)
if [[ $do_restart -eq 1 ]]; then
  actions+=$'\n'"sudo systemctl reload ssh || sudo systemctl reload sshd"
fi

# Construct new config.
# sshd uses the FIRST value it reads, and Include'd drop-ins (Debian/Ubuntu:
# sshd_config.d/*.conf, e.g. cloud-init's "PasswordAuthentication yes") are
# read where the Include appears, near the top. Anything after a Match line
# is conditional. So the managed block goes at the very top of the file,
# ahead of every Include and Match, which makes it win.
cp "$conf" "$tmp"
solen_remove_marker_block "$tmp" "$block_begin" "$block_end"
# Legacy (pre-marker) SOLEN header line; its old directives get commented below
sed -i '/^# --- Managed by SOLEN security\/ssh-harden ---$/d' "$tmp"
# Leading blank lines left from a previous managed block
sed -i '/./,$!d' "$tmp"
# Comment out conflicting global occurrences of the keywords we set (Port is
# cumulative in sshd, so stale Port lines must go too). Lines inside Match
# blocks are per-user/host overrides and are left alone.
keys_re=""
for ln in "${set_lines[@]}"; do keys_re+="${keys_re:+|}${ln%% *}"; done
awk -v re="^[[:space:]]*(${keys_re})([[:space:]=]|$)" '
  BEGIN { IGNORECASE = 1 }
  tolower($1) == "match" { in_match = 1 }
  !in_match && tolower($0) ~ tolower(re) { print "# " $0; next }
  { print }
' "$tmp" > "${tmp}.new"
mv "${tmp}.new" "$tmp"
{
  echo "$block_begin"
  printf '%s\n' "${set_lines[@]}"
  echo "$block_end"
  echo ""
  cat "$tmp"
} > "${tmp}.new"
mv "${tmp}.new" "$tmp"

# Validate prospective config (skip in dry-run to avoid sudo prompts), then
# confirm sshd will actually use our values (drop-ins and Match blocks can
# still override what we wrote).
if [[ $SOLEN_FLAG_DRYRUN -eq 0 && $SOLEN_FLAG_YES -eq 1 ]]; then
  if command -v sshd > /dev/null 2>&1; then
    set +e
    sudo sshd -t -f "$tmp"
    rc=$?
    set -e
    if [[ $rc -ne 0 ]]; then
      solen_err "validation failed (sshd -t)"
      [[ $SOLEN_FLAG_JSON -eq 1 ]] && solen_json_record error "sshd -t validation failed" "" "\"code\":10"
      exit 10
    fi
    effective="$(sudo sshd -T -f "$tmp" 2> /dev/null || true)"
    if [[ -n "$effective" ]]; then
      mismatch=""
      eff_root="$(awk '$1=="permitrootlogin"{print $2; exit}' <<< "$effective")"
      eff_pass="$(awk '$1=="passwordauthentication"{print $2; exit}' <<< "$effective")"
      # sshd -T prints "without-password" for prohibit-password on some versions
      [[ "$eff_root" == "without-password" ]] && eff_root="prohibit-password"
      [[ -n "$eff_root" && "$eff_root" != "$permit_root" ]] && mismatch+=" PermitRootLogin=${eff_root}"
      [[ -n "$eff_pass" && "$eff_pass" != "$password_auth" ]] && mismatch+=" PasswordAuthentication=${eff_pass}"
      if [[ -n "$mismatch" ]]; then
        msg="effective sshd config would still be:${mismatch} (overridden elsewhere); not applying"
        solen_err "$msg"
        [[ $SOLEN_FLAG_JSON -eq 1 ]] && solen_json_record error "$msg" "" "\"code\":11"
        exit 11
      fi
    fi
  fi
fi

summary="sshd hardened (root=${permit_root}, passwords=${password_auth}${port:+, port=$port}${allow_groups:+, groups=$allow_groups}${max_auth_tries:+, MaxAuthTries=$max_auth_tries}${permit_empty:+, PermitEmptyPasswords=$permit_empty})"

if [[ $SOLEN_FLAG_DRYRUN -eq 1 || $SOLEN_FLAG_YES -eq 0 ]]; then
  if [[ $SOLEN_FLAG_JSON -eq 1 ]]; then
    if [[ ${policy_denied_dryrun:-0} -eq 1 ]]; then
      solen_json_record warn "policy would refuse: ssh-config-apply (dry-run)" "$actions" "\"would_change\":0"
    else
      solen_json_record ok "dry-run: $summary" "$actions" "\"would_change\":1"
    fi
  else
    if [[ ${policy_denied_dryrun:-0} -eq 1 ]]; then
      solen_warn "policy would refuse: ssh-config-apply (dry-run)"
    else
      solen_info "dry-run enforced (use --yes to apply)"
    fi
    printf '%s\n' "$actions"
    echo "--- managed block (placed at top of $conf) ---"
    printf '%s\n' "${set_lines[@]}"
  fi
  exit 0
fi

# Apply changes
sudo cp "$conf" "$backup"
sudo install -m 0644 "$tmp" "$conf"

if [[ -n "$port" ]] && systemctl is-enabled --quiet ssh.socket 2> /dev/null; then
  solen_warn "ssh.socket is enabled: the listening port comes from the socket unit. Run 'sudo systemctl daemon-reload && sudo systemctl restart ssh.socket' (Ubuntu 22.10+ regenerates it from Port) before closing this session."
fi

# Reload/restart if requested and allowed
did_restart=0
if [[ $do_restart -eq 1 ]]; then
  svc="ssh"
  systemctl cat ssh.service > /dev/null 2>&1 || svc="sshd"
  if solen_policy_allows_service_restart "$svc"; then
    set +e
    if systemctl is-active --quiet "$svc"; then
      sudo systemctl reload "$svc" || sudo systemctl restart "$svc"
    else
      sudo systemctl restart "$svc"
    fi
    rc=$?
    set -e
    if [[ $rc -eq 0 ]]; then did_restart=1; fi
  else
    solen_warn "policy did not allow restarting service '$svc'"
  fi
fi

metrics="\"restarted\":$([[ $did_restart -eq 1 ]] && echo true || echo false),\"backup\":\"$(solen_json_escape "$backup")\""
if [[ $SOLEN_FLAG_JSON -eq 1 ]]; then
  solen_json_record ok "$summary" "$actions" "$metrics"
else
  if [[ $did_restart -eq 1 ]]; then
    solen_ok "$summary (sshd reloaded)"
  else
    solen_ok "$summary (not reloaded; run with --restart or reload sshd yourself)"
  fi
fi
exit 0

#!/usr/bin/env bash

# SOLEN-META:
# name: install/guided
# summary: Guided first-time setup: a few questions, a plan, then apply
# requires: bash
# tags: install,bootstrap,setup
# verbs: install
# since: 0.3.0
# breaking: false
# root: false (uses sudo for system-wide install and firewall)

set -Eeuo pipefail

THIS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${THIS_DIR}/../.." && pwd)"
. "${THIS_DIR}/../lib/solen.sh"
if [[ -f "${THIS_DIR}/../lib/bigtext.sh" ]]; then . "${THIS_DIR}/../lib/bigtext.sh"; fi

case "${1:-}" in
  -h | --help)
    cat << EOF
Usage: serverutils setup --guided

Asks a few questions (install scope, login summary, icons, prompt, timers,
firewall), shows the plan, and applies it after you confirm.
For unattended installs use flags instead, e.g.:
  serverutils install --user --with-motd --yes
EOF
    exit 0
    ;;
esac

if ! { : < /dev/tty; } 2> /dev/null; then
  solen_err "guided setup needs a terminal; use flags instead (serverutils install --help)"
  exit 1
fi

B=$'\033[1m' D=$'\033[2m' C=$'\033[0;36m' G=$'\033[0;32m' Y=$'\033[0;33m' R=$'\033[0m'
if [[ "${SOLEN_PLAIN:-0}" == "1" ]]; then B="" D="" C="" G="" Y="" R=""; fi

# ask "Question" Y|N  -> exit 0 for yes
ask() {
  local q="$1" def="$2" hint ans
  if [[ "$def" == "Y" ]]; then hint="[Y/n]"; else hint="[y/N]"; fi
  while true; do
    printf '%s?%s %s %s%s%s ' "$Y" "$R" "$q" "$D" "$hint" "$R" > /dev/tty
    IFS= read -r ans < /dev/tty || ans=""
    ans="${ans,,}"
    [[ -z "$ans" ]] && ans="${def,,}"
    case "$ans" in
      y | yes) return 0 ;;
      n | no) return 1 ;;
    esac
  done
}

section() { printf '\n%s%s%s\n' "$B" "$1" "$R"; }

# --- Welcome ---------------------------------------------------------------
echo
if command -v solen_bigtext > /dev/null 2>&1; then
  if [[ "${SOLEN_PLAIN:-0}" == "1" ]]; then
    solen_bigtext "solen" "#" | sed 's/^/  /'
  else
    while IFS= read -r line; do printf '  %s%s%s\n' "$C" "$line" "$R"; done < <(solen_bigtext_slim "solen")
  fi
fi
os="$(. /etc/os-release 2> /dev/null && echo "${PRETTY_NAME:-}")"
printf '\n  %sGuided setup%s  %s%s on %s%s\n' "$B" "$R" "$D" "${USER:-$(id -un)}" "${os:-$(uname -s)}" "$R"
printf '  %sNothing changes until you confirm the plan at the end.%s\n' "$D" "$R"

have_sudo=0
if [[ $EUID -eq 0 ]] || command -v sudo > /dev/null 2>&1; then have_sudo=1; fi
have_user_systemd=0
if command -v systemctl > /dev/null 2>&1 && systemctl --user show-environment > /dev/null 2>&1; then have_user_systemd=1; fi
ssh_port="$(solen_sshd_value Port 2> /dev/null | awk '{print $1; exit}' || true)"
[[ "$ssh_port" =~ ^[0-9]+$ ]] || ssh_port=22

# --- Questions -------------------------------------------------------------
section "1. Where to install"
scope="user"
if [[ $have_sudo -eq 1 ]]; then
  if ask "Install for all users of this machine (needs sudo)? Default is just you" N; then scope="global"; fi
else
  printf '  %sJust you (sudo is not available for a system-wide install).%s\n' "$D" "$R"
fi

section "2. Login summary"
want_motd=0 want_icons=0
if ask "Show the SOLEN system summary when you log in?" Y; then
  want_motd=1
  printf '  %sIcons need a Nerd Font in your terminal (Termius, kitty, WezTerm with a Nerd Font...).%s\n' "$D" "$R"
  printf '  %sWithout one they show up as empty boxes.%s\n' "$D" "$R"
  if ask "Use Nerd Font icons?" N; then want_icons=1; fi
fi

section "3. Prompt"
want_starship=0
if ask "Install the Starship prompt?" N; then want_starship=1; fi

section "4. Background checks"
want_timers=0
if [[ $scope == "global" || $have_user_systemd -eq 1 ]]; then
  if ask "Enable timers (weekly update check, daily health check)?" Y; then want_timers=1; fi
else
  printf '  %sSkipped: no systemd user session here.%s\n' "$D" "$R"
fi

section "5. Firewall"
want_fw=0 fw_web=0
fw_args=()
if [[ $have_sudo -eq 1 ]]; then
  printf '  %sDenies incoming traffic except SSH (port %s, detected from sshd).%s\n' "$D" "$ssh_port" "$R"
  if ask "Set up a basic firewall?" N; then
    if ask "Also allow web traffic (80/443)?" N; then fw_web=1; fi
    fw_args=(--ssh-port "$ssh_port" --persist)
    [[ $fw_web -eq 1 ]] && fw_args+=(--service web)
    printf '\n  %sFirewall plan:%s\n' "$B" "$R"
    SOLEN_RUN_QUIET=1 "${ROOT_DIR}/serverutils" run security/firewall-apply -- "${fw_args[@]}" 2> /dev/null |
      sed 's/\x1b\[[0-9;]*m//g' | grep -v '^ℹ' | sed 's/^/    /' || true
    printf '  %sKeep this SSH session open until you have checked you can still log in.%s\n' "$Y" "$R"
    if ask "Apply this firewall?" N; then want_fw=1; fi
  fi
else
  printf '  %sSkipped: needs sudo.%s\n' "$D" "$R"
fi

# --- Plan ------------------------------------------------------------------
section "Plan"
yn() { if [[ "$1" -eq 1 ]]; then printf '%syes%s' "$G" "$R"; else printf '%sno%s' "$D" "$R"; fi; }
printf '  Install scope      %s\n' "$scope"
printf '  Login summary      %s\n' "$(yn $want_motd)"
printf '  Nerd Font icons    %s\n' "$(yn $want_icons)"
printf '  Starship prompt    %s\n' "$(yn $want_starship)"
printf '  Timers             %s\n' "$(yn $want_timers)"
printf '  Firewall           %s%s\n' "$(yn $want_fw)" "$([[ $want_fw -eq 1 && $fw_web -eq 1 ]] && echo ' (+ web)')"
echo
if ! ask "Apply this plan?" Y; then
  echo "Nothing changed. Run 'serverutils setup --guided' to start over."
  exit 0
fi

# --- Apply -----------------------------------------------------------------
section "Applying"
export SOLEN_RUN_QUIET=1
SU="${ROOT_DIR}/serverutils"
need_sudo=0
[[ $scope == "global" || $want_fw -eq 1 ]] && need_sudo=1
if [[ $need_sudo -eq 1 && $EUID -ne 0 ]]; then
  # ask for the password once, up front, so it doesn't fight the spinner
  sudo -v
fi
SUDO=""
[[ $EUID -ne 0 ]] && SUDO="sudo"

failed=0
step() { solen_spin "$@" || failed=1; }

if [[ $scope == "global" ]]; then
  G_DIR="/usr/local/share/solen/latest"
  if [[ "$ROOT_DIR" != "$G_DIR" ]]; then
    step "Copy SOLEN to ${G_DIR}" bash -c "$SUDO rm -rf '${G_DIR}.new' && $SUDO mkdir -p '${G_DIR}.new' && $SUDO cp -a '${ROOT_DIR}/.' '${G_DIR}.new/' && $SUDO rm -rf '${G_DIR}' && $SUDO mv '${G_DIR}.new' '${G_DIR}'"
    SU="${G_DIR}/serverutils"
  fi
fi

inst_args=("--${scope}" --yes)
[[ $want_motd -eq 1 ]] && inst_args+=(--with-motd)
[[ $want_starship -eq 1 ]] && inst_args+=(--with-starship)
step "Install runner$([[ $want_motd -eq 1 ]] && echo ' and login summary')$([[ $want_starship -eq 1 ]] && echo ' and Starship')" "$SU" install "${inst_args[@]}"

if [[ $want_icons -eq 1 ]]; then
  if [[ $scope == "global" ]]; then
    conf="/etc/solen/motd.conf"
    step "Turn on Nerd Font icons (${conf})" bash -c "$SUDO mkdir -p /etc/solen && { grep -v '^icons=' '$conf' 2>/dev/null; echo icons=nerd; } > /tmp/solen-motd.conf.\$\$ && $SUDO install -m 0644 /tmp/solen-motd.conf.\$\$ '$conf'; rc=\$?; rm -f /tmp/solen-motd.conf.\$\$; exit \$rc"
  else
    conf="${XDG_CONFIG_HOME:-$HOME/.config}/solen/motd.conf"
    step "Turn on Nerd Font icons (${conf/#$HOME/\~})" bash -c "mkdir -p '$(dirname "$conf")' && { grep -v '^icons=' '$conf' 2>/dev/null; echo icons=nerd; } > '$conf.tmp' && mv '$conf.tmp' '$conf'"
  fi
fi

if [[ $want_timers -eq 1 ]]; then
  if [[ $scope == "global" ]]; then
    step "Install system timers" bash -c "$SUDO '$SU' install-units --global --force && $SUDO systemctl daemon-reload && $SUDO systemctl enable --now solen-update-check.timer solen-health.timer"
  else
    step "Install user timers" bash -c "'$SU' install-units --user --force && systemctl --user daemon-reload && systemctl --user enable --now solen-update-check.timer solen-health.timer"
  fi
fi

if [[ $want_fw -eq 1 ]]; then
  step "Apply firewall" "$SU" run security/firewall-apply -- "${fw_args[@]}" --yes
fi

# --- Done ------------------------------------------------------------------
echo
if [[ $failed -eq 0 ]]; then
  printf '%s✓ SOLEN is set up.%s\n\n' "$G" "$R"
else
  printf '%s! Setup finished with errors (see above).%s\n\n' "$Y" "$R"
fi
printf '  Next:\n'
[[ $want_motd -eq 1 ]] && printf '    • open a new shell to see the login summary\n'
printf '    • %sserverutils%s           menu of everything SOLEN can do\n' "$B" "$R"
printf '    • %sserverutils doctor%s    quick health and security check\n' "$B" "$R"
if [[ $want_timers -eq 1 && $scope == "user" ]]; then
  printf '    • %ssudo loginctl enable-linger %s%s  keeps timers running while you are logged out\n' "$B" "${USER:-$(id -un)}" "$R"
fi
[[ $failed -eq 0 ]] || exit 10
exit 0

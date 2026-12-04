#!/usr/bin/env bash

# SOLEN-META:
# name: install/install
# summary: Cross-distro installer with show-plan and optional MOTD/Zsh/Starship
# requires: bash,sudo
# tags: install,bootstrap,packages
# verbs: install,uninstall
# since: 0.2.0
# breaking: false
# outputs: status, summary, actions
# root: false (uses sudo when required)

set -Eeuo pipefail

THIS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Try to source shared libs if available; otherwise provide minimal fallbacks
if [ -f "${THIS_DIR}/../lib/solen.sh" ]; then . "${THIS_DIR}/../lib/solen.sh"; fi
if [ -f "${THIS_DIR}/../lib/edit.sh" ]; then . "${THIS_DIR}/../lib/edit.sh"; fi
if [ -f "${THIS_DIR}/../lib/pm.sh" ]; then . "${THIS_DIR}/../lib/pm.sh"; fi

# Fallbacks (only if not already defined by libs)
type solen_info > /dev/null 2>&1 || solen_info() { echo -e "\033[0;36mℹ️  $*\033[0m"; }
type solen_ok > /dev/null 2>&1 || solen_ok() { echo -e "\033[0;32m✅ $*\033[0m"; }
type solen_warn > /dev/null 2>&1 || solen_warn() { echo -e "\033[0;33m⚠️  $*\033[0m"; }
type solen_err > /dev/null 2>&1 || solen_err() { echo -e "\033[0;31m❌ $*\033[0m" 1>&2; }

type solen_init_flags > /dev/null 2>&1 || solen_init_flags() {
  : "${SOLEN_FLAG_YES:=0}"
  : "${SOLEN_FLAG_JSON:=0}"
  : "${SOLEN_FLAG_DRYRUN:=1}"
  [ "${SOLEN_ASSUME_YES:-0}" = 1 ] && SOLEN_FLAG_YES=1
  [ "$SOLEN_FLAG_YES" = 1 ] && SOLEN_FLAG_DRYRUN=0 || true
}
type solen_parse_common_flag > /dev/null 2>&1 || solen_parse_common_flag() {
  case "$1" in --yes | -y)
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
type solen_json_record > /dev/null 2>&1 || solen_json_record() {
  local status="$1" summary="$2" actions_text="${3:-}" extra="${4:-}" host
  host=$(hostname 2> /dev/null || uname -n)
  _esc() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }
  local actions_json="[]"
  if [ -n "$actions_text" ]; then
    actions_json="["
    local first=1
    while IFS= read -r l; do
      [ -z "$l" ] && continue
      local e
      e="$(_esc "$l")"
      [ $first -eq 0 ] && actions_json+=" ," || first=0
      actions_json+="\"$e\""
    done << EOF
${actions_text}
EOF
    actions_json+="]"
  fi
  printf '{"status":"%s","summary":"%s","ts":"%s","host":"%s","actions":%s%s}\n' \
    "$(_esc "$status")" "$(_esc "$summary")" "$(date -u +"%Y-%m-%dT%H:%M:%SZ")" "$(_esc "$host")" "$actions_json" "${extra:+,${extra}}"
}

type solen_insert_marker_block > /dev/null 2>&1 || solen_insert_marker_block() {
  local file="$1" begin="$2" end="$3" content="$4" tmp
  mkdir -p "$(dirname "$file")" 2> /dev/null || true
  touch "$file"
  tmp="$(mktemp "${file}.XXXXXX")"
  chmod --reference="$file" "$tmp" 2> /dev/null || true
  awk -v b="$begin" -v e="$end" 'BEGIN{inblk=0} index($0,b)==1{inblk=1;next} index($0,e)==1{inblk=0;next} !inblk{print $0}' "$file" > "$tmp" && mv "$tmp" "$file"
  tail -c1 "$file" > /dev/null 2>&1 || echo >> "$file"
  {
    echo "$begin"
    printf "%s\n" "$content"
    echo "$end"
  } >> "$file"
}
type solen_remove_marker_block > /dev/null 2>&1 || solen_remove_marker_block() {
  local file="$1" begin="$2" end="$3" tmp
  [ -f "$file" ] || return 0
  tmp="$(mktemp "${file}.XXXXXX")"
  chmod --reference="$file" "$tmp" 2> /dev/null || true
  awk -v b="$begin" -v e="$end" 'BEGIN{inblk=0} index($0,b)==1{inblk=1;next} index($0,e)==1{inblk=0;next} !inblk{print $0}' "$file" > "$tmp" && mv "$tmp" "$file"
}

type pm_detect > /dev/null 2>&1 || pm_detect() { if command -v apt-get > /dev/null; then __SOLEN_PM=apt; elif command -v dnf > /dev/null; then __SOLEN_PM=dnf; elif command -v pacman > /dev/null; then __SOLEN_PM=pacman; elif command -v zypper > /dev/null; then __SOLEN_PM=zypper; else __SOLEN_PM=unknown; fi; }
type pm_name > /dev/null 2>&1 || pm_name() { echo "${__SOLEN_PM:-unknown}"; }
type pm_update_plan > /dev/null 2>&1 || pm_update_plan() { case "${__SOLEN_PM:-unknown}" in apt) echo "sudo apt-get update -y" ;; dnf) echo "sudo dnf -y makecache" ;; pacman) echo "sudo pacman -Sy --noconfirm" ;; zypper) echo "sudo zypper -n refresh" ;; *) echo "# pm update (unsupported)" ;; esac }
type pm_install_plan > /dev/null 2>&1 || pm_install_plan() { case "${__SOLEN_PM:-unknown}" in apt) echo "sudo apt-get install -y $*" ;; dnf) echo "sudo dnf -y install $*" ;; pacman) echo "sudo pacman -S --noconfirm $*" ;; zypper) echo "sudo zypper -n install $*" ;; *) echo "# pm install $* (unsupported)" ;; esac }

solen_init_flags

usage() {
  cat << EOF
Usage: $(basename "$0") [--show-plan] [--yes] [--uninstall] [--uninstall-everything] [--with-motd] [--with-zsh] [--with-starship] [--copy-shell-assets] [--units user|system] [--user|--global]

Guiding principles:
  - stay local & auditable, always dry-run unless --yes
  - cross-distro (apt/dnf/pacman/zypper) with a visible plan

Installs:
  - SOLEN runner (user or global)
  - Optional: MOTD snippet, Zsh, Starship (if packages available)
  - Optional: systemd units for backups/health (use serverutils install-units)

Uninstall:
  - Removes runner symlink(s) and leaves config files untouched
EOF
}

with_motd=0
with_zsh=0
with_starship=0
scope="user"
scope_set=0
do_uninstall=0
do_uninstall_all=0
show_plan=0
copy_shell_assets=0
units_scope=""

while [[ $# -gt 0 ]]; do
  if solen_parse_common_flag "$1"; then
    shift
    continue
  fi
  case "$1" in
    --with-motd)
      with_motd=1
      shift
      ;;
    --with-zsh)
      with_zsh=1
      shift
      ;;
    --with-starship)
      with_starship=1
      shift
      ;;
    --copy-shell-assets)
      copy_shell_assets=1
      shift
      ;;
    --units)
      units_scope="${2:-}"
      case "$units_scope" in user | system) ;; *)
        solen_err "--units requires 'user' or 'system'"
        exit 1
        ;;
      esac
      shift 2
      ;;
    --user)
      scope="user"
      scope_set=1
      shift
      ;;
    --global)
      scope="global"
      scope_set=1
      shift
      ;;
    --uninstall)
      do_uninstall=1
      shift
      ;;
    --uninstall-everything)
      do_uninstall_all=1
      shift
      ;;
    --show-plan)
      show_plan=1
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

pm_detect || true
pm="$(pm_name)"

interactive_select_scope_if_missing() {
  if [[ $scope_set -eq 0 && -t 0 && -t 1 ]]; then
    echo "Select install scope:"
    echo "  [1] Per-user (no root)"
    echo "  [2] System-wide (root)"
    read -rp "Choice [1/2]: " ch || true
    if [[ "$ch" == "2" ]]; then scope="global"; else scope="user"; fi
  fi
}

REPO_ROOT="$(cd "${THIS_DIR}/../.." && pwd)"
repo_q="$(printf '%q' "$REPO_ROOT")"

plan_lines=()
add() { plan_lines+=("$1"); }

link_runner_user() {
  mkdir -p "$HOME/.local/bin"
  ln -sf "$(cd "${THIS_DIR}/../.." && pwd)/serverutils" "$HOME/.local/bin/serverutils"
  ln -sf "$HOME/.local/bin/serverutils" "$HOME/.local/bin/solen"
}
link_runner_global() {
  sudo ln -sf "$(cd "${THIS_DIR}/../.." && pwd)/serverutils" /usr/local/bin/serverutils
  sudo ln -sf /usr/local/bin/serverutils /usr/local/bin/solen
}

path_check_msg() {
  if command -v serverutils > /dev/null 2>&1; then
    solen_ok "serverutils on PATH"
  else
    solen_warn "serverutils not on PATH in current shell; open a new shell or source your rc file"
  fi
}

install_motd_hooks_user() {
  # Install guarded blocks for common shells regardless of current $SHELL
  # Bash
  # Ensure ~/.local/bin precedes PATH in interactive shells so 'serverutils' resolves in subshells
  if ! grep -Fq ">>> SOLEN PATH_USER_LOCAL" "$HOME/.bashrc" 2> /dev/null; then
    solen_insert_marker_block "$HOME/.bashrc" \
      "# >>> SOLEN PATH_USER_LOCAL (do not edit) >>>" \
      "# <<< SOLEN PATH_USER_LOCAL (managed) <<<" \
      "$(
        cat << 'EOS'
# Ensure ~/.local/bin on PATH
if [ -d "$HOME/.local/bin" ]; then
  case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) PATH="$HOME/.local/bin:$PATH";; esac
  export PATH
fi
EOS
      )"
  fi
  solen_insert_marker_block "$HOME/.bashrc" \
    "# >>> SOLEN MOTD_BASH (do not edit) >>>" \
    "# <<< SOLEN MOTD_BASH (managed) <<<" \
    "$(cat "${THIS_DIR}/../../asset/shell/hooks/motd_bash.sh")"
  if ! grep -Fq ">>> SOLEN BASH_PROFILE_INCLUDE" "$HOME/.bash_profile" 2> /dev/null; then
    solen_insert_marker_block "$HOME/.bash_profile" \
      "# >>> SOLEN BASH_PROFILE_INCLUDE (do not edit) >>>" \
      "# <<< SOLEN BASH_PROFILE_INCLUDE (managed) <<<" \
      "$(cat "${THIS_DIR}/../../asset/shell/hooks/bash_profile_include.sh")"
  fi
  # Zsh
  solen_insert_marker_block "$HOME/.zshrc" \
    "# >>> SOLEN MOTD_ZSH (do not edit) >>>" \
    "# <<< SOLEN MOTD_ZSH (managed) <<<" \
    "$(cat "${THIS_DIR}/../../asset/shell/hooks/motd_zsh.sh")"
  # Fish
  mkdir -p "$HOME/.config/fish"
  solen_insert_marker_block "$HOME/.config/fish/config.fish" \
    "# >>> SOLEN MOTD_FISH (do not edit) >>>" \
    "# <<< SOLEN MOTD_FISH (managed) <<<" \
    "$(cat "${THIS_DIR}/../../asset/shell/hooks/motd_fish.fish")"
}

install_starship_hook_user() {
  mkdir -p "$HOME/.config/solen"
  if [[ ! -f "$HOME/.config/solen/starship.toml" ]]; then
    cp "${THIS_DIR}/../../asset/shell/starship.toml" "$HOME/.config/solen/starship.toml"
  fi
  solen_insert_marker_block "$HOME/.bashrc" \
    "# >>> SOLEN STARSHIP_BASH (do not edit) >>>" \
    "# <<< SOLEN STARSHIP_BASH (managed) <<<" \
    "$(cat "${THIS_DIR}/../../asset/shell/hooks/starship_bash.sh")"
}

install_motd_hooks_global() {
  sudo tee /etc/profile.d/solen.sh < "${THIS_DIR}/../../asset/shell/hooks/profile.d_solen.sh" > /dev/null
  # update-motd hook for SSH logins (Debian/Ubuntu/Proxmox)
  if [ -d /etc/update-motd.d ]; then
    sudo tee /etc/update-motd.d/90-solen > /dev/null << 'E'
#!/bin/sh
[ -x /usr/local/bin/serverutils ] || exit 0
[ -t 1 ] || exit 0
serverutils run motd/solen-motd -- --full
E
    sudo chmod +x /etc/update-motd.d/90-solen
  fi
  if command -v fish > /dev/null 2>&1; then
    sudo mkdir -p /etc/fish/conf.d
    sudo tee /etc/fish/conf.d/solen.fish < "${THIS_DIR}/../../asset/shell/hooks/conf.d_solen.fish" > /dev/null
  fi
}

uninstall_user_markers() {
  for f in "$HOME/.bashrc" "$HOME/.zshrc" "$HOME/.config/fish/config.fish" "$HOME/.bash_profile"; do
    [[ -f "$f" ]] || continue
    solen_remove_marker_block "$f" "# >>> SOLEN MOTD_BASH (do not edit) >>>" "# <<< SOLEN MOTD_BASH (managed) <<<" || true
    solen_remove_marker_block "$f" "# >>> SOLEN MOTD_ZSH (do not edit) >>>" "# <<< SOLEN MOTD_ZSH (managed) <<<" || true
    solen_remove_marker_block "$f" "# >>> SOLEN MOTD_FISH (do not edit) >>>" "# <<< SOLEN MOTD_FISH (managed) <<<" || true
    solen_remove_marker_block "$f" "# >>> SOLEN BASH_PROFILE_INCLUDE (do not edit) >>>" "# <<< SOLEN BASH_PROFILE_INCLUDE (managed) <<<" || true
    # --all: also the PATH and Starship blocks (plain uninstall keeps them,
    # they still work without SOLEN)
    if [[ $do_uninstall_all -eq 1 ]]; then
      solen_remove_marker_block "$f" "# >>> SOLEN PATH_USER_LOCAL (do not edit) >>>" "# <<< SOLEN PATH_USER_LOCAL (managed) <<<" || true
      solen_remove_marker_block "$f" "# >>> SOLEN STARSHIP_BASH (do not edit) >>>" "# <<< SOLEN STARSHIP_BASH (managed) <<<" || true
    fi
  done
}

# Uninstalling: assume user scope instead of asking (pass --global for system)
[[ $do_uninstall -eq 1 || $do_uninstall_all -eq 1 ]] && scope_set=1
interactive_select_scope_if_missing

if [[ $do_uninstall -eq 1 || $do_uninstall_all -eq 1 ]]; then
  add "# Uninstall SOLEN ($scope)"
  if [[ $scope == "global" ]]; then
    [[ $do_uninstall_all -eq 1 ]] && add "sudo ${repo_q}/serverutils uninstall-scripts --global || true"
    add "sudo rm -f /usr/local/bin/serverutils /usr/local/bin/solen"
    add "sudo rm -f /etc/update-motd.d/90-solen /etc/profile.d/solen.sh /etc/profile.d/solen-motd.sh /etc/fish/conf.d/solen.fish"
  else
    [[ $do_uninstall_all -eq 1 ]] && add "${repo_q}/serverutils uninstall-scripts --user || true"
    add "rm -f \"$HOME/.local/bin/serverutils\" \"$HOME/.local/bin/solen\""
    add "remove SOLEN hook blocks from ~/.bashrc ~/.bash_profile ~/.zshrc ~/.config/fish/config.fish"
  fi
  if [[ $do_uninstall_all -eq 1 ]]; then
    # Every solen-* unit, whatever backup profiles were enabled
    if [[ "$scope" == "global" ]]; then
      add "command -v systemctl >/dev/null && sudo systemctl disable --now \$(systemctl list-unit-files 'solen-*' --no-legend 2>/dev/null | awk '{print \$1}' | grep -v '@\\.') 2>/dev/null || true"
      add "command -v systemctl >/dev/null && sudo systemctl disable --now \$(systemctl list-units 'solen-*' --all --no-legend 2>/dev/null | awk '{print \$1}') 2>/dev/null || true"
      add "sudo rm -f /etc/systemd/system/solen-*.service /etc/systemd/system/solen-*.timer"
      add "command -v systemctl >/dev/null && sudo systemctl daemon-reload || true"
      add "sudo rm -rf /etc/solen /usr/local/share/solen"
    else
      add "command -v systemctl >/dev/null && systemctl --user disable --now \$(systemctl --user list-unit-files 'solen-*' --no-legend 2>/dev/null | awk '{print \$1}' | grep -v '@\\.') 2>/dev/null || true"
      add "command -v systemctl >/dev/null && systemctl --user disable --now \$(systemctl --user list-units 'solen-*' --all --no-legend 2>/dev/null | awk '{print \$1}') 2>/dev/null || true"
      # glob must stay outside the quotes or it never expands
      add "rm -f \"$HOME/.config/systemd/user/\"solen-*"
      add "command -v systemctl >/dev/null && systemctl --user daemon-reload || true"
      add "rm -rf \"$HOME/.config/solen\" \"${XDG_STATE_HOME:-$HOME/.local/state}/solen\" \"${XDG_DATA_HOME:-$HOME/.local/share}/solen\""
    fi
    add "# Kept: ~/.serverutils (policy and the Kopia repo password, which is needed to restore backups)"
  fi
else
  # Install path
  add "Install runner ($scope)"
  if [[ $scope == "global" ]]; then
    add "link /usr/local/bin/serverutils -> repo/serverutils"
    add "link /usr/local/bin/solen -> /usr/local/bin/serverutils"
  else
    add "mkdir -p \"$HOME/.local/bin\""
    add "link \"$HOME/.local/bin/serverutils\" -> repo/serverutils"
    add "link \"$HOME/.local/bin/solen\" -> \"$HOME/.local/bin/serverutils\""
  fi

  # Packages
  pkgs=(curl jq)
  [[ $with_zsh -eq 1 ]] && pkgs+=(zsh)
  [[ $with_starship -eq 1 ]] && pkgs+=(starship)
  if [[ "$pm" != "unknown" && ${#pkgs[@]} -gt 0 ]]; then
    add "$(pm_update_plan)"
    add "$(pm_install_plan "${pkgs[@]}")"
  fi

  # MOTD – suggest snippet only (no forced edits)
  if [[ $with_motd -eq 1 ]]; then
    if [[ "$scope" == "global" ]]; then
      add "write /etc/profile.d/solen.sh (interactive guard)"
      add "write /etc/fish/conf.d/solen.fish (if fish exists)"
    else
      add "edit ~/.rc to add SOLEN MOTD markers (per shell) with backup"
      add "edit ~/.bash_profile to include .bashrc once (if needed)"
    fi
  fi

  # Starship prompt — actually wire it into the shell, not just install the package
  if [[ $with_starship -eq 1 && "$scope" == "user" ]]; then
    add "edit ~/.bashrc to add SOLEN Starship init (guarded)"
  fi

  # Copy shell assets
  if [[ $copy_shell_assets -eq 1 ]]; then
    # Absolute source path (cwd is wherever the user ran this from); files
    # only, since asset/shell also holds the hooks/ directory
    if [[ "$scope" == "global" ]]; then
      add "sudo mkdir -p /etc/solen"
      add "sudo find ${repo_q}/asset/shell -maxdepth 1 -type f -exec install -m 0644 {} /etc/solen/ \\;"
    else
      add "mkdir -p \"$HOME/.config/solen\""
      add "find ${repo_q}/asset/shell -maxdepth 1 -type f -exec install -m 0644 {} \"$HOME/.config/solen/\" \\;"
    fi
  fi

  # Units installation/enabling
  if [[ -n "$units_scope" ]]; then
    if [[ "$units_scope" == "user" ]]; then
      add "${repo_q}/serverutils install-units --user"
      add "systemctl --user daemon-reload"
      add "systemctl --user enable --now solen-kopia-maintenance.timer"
      add "# Per-profile backups timer: systemctl --user enable --now solen-backups@etc.timer"
    else
      add "sudo ${repo_q}/serverutils install-units --global"
      add "sudo systemctl daemon-reload"
      add "sudo systemctl enable --now solen-kopia-maintenance-system.timer"
      add "# Per-profile backups timer: sudo systemctl enable --now solen-backups-system@etc.timer"
    fi
  fi
fi

summary="installer plan (${pm:-unknown}): ${#plan_lines[@]} step(s)"

if [[ $SOLEN_FLAG_DRYRUN -eq 1 || $SOLEN_FLAG_YES -eq 0 || $show_plan -eq 1 ]]; then
  actions=$(printf "%s\n" "${plan_lines[@]}")
  if [[ $SOLEN_FLAG_JSON -eq 1 ]]; then
    solen_json_record ok "dry-run: $summary" "$actions" "\"would_change\":${#plan_lines[@]}"
  else
    solen_info "dry-run enforced (use --yes to apply)"
    printf '%s\n' "$actions"
  fi
  exit 0
fi

changed=0
for cmd in "${plan_lines[@]}"; do
  [[ "$cmd" == \#* ]] && continue
  case "$cmd" in
    link\ *)
      if [[ "$scope" == "global" ]]; then link_runner_global; else link_runner_user; fi
      changed=$((changed + 1))
      ;;
    mkdir\ -p\ *)
      eval "$cmd" && changed=$((changed + 1)) || true
      ;;
    write\ /etc/profile.d/*)
      install_motd_hooks_global
      changed=$((changed + 1))
      ;;
    edit\ ~/.rc*)
      install_motd_hooks_user
      changed=$((changed + 1))
      ;;
    remove\ SOLEN\ hook\ blocks*)
      uninstall_user_markers
      changed=$((changed + 1))
      ;;
    edit\ ~/.bash_profile*)
      :
      ;; # install_motd_hooks_user already writes .bash_profile; avoid a second, redundant call
    edit\ ~/.bashrc\ to\ add\ SOLEN\ Starship*)
      install_starship_hook_user
      changed=$((changed + 1))
      ;;
    sudo* | "${REPO_ROOT}/serverutils"* | "${repo_q}/serverutils"* | systemctl* | command\ -v\ * | rm* | find* | \#*)
      set +e
      bash -lc "$cmd"
      rc=$?
      set -e
      [[ $rc -eq 0 ]] && changed=$((changed + 1)) || true
      ;;
    *)
      :
      ;;
  esac
done

if [[ $SOLEN_FLAG_JSON -eq 1 ]]; then
  solen_json_record ok "installer applied ($scope)" "$(printf '%s\n' "${plan_lines[@]}")" "\"changed\":${changed}"
else
  solen_ok "installer applied ($scope) changed=${changed}"
  path_check_msg
fi
exit 0

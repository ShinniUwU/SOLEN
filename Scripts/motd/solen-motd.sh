#!/usr/bin/env bash
# SOLEN-META:
# name: motd/solen-motd
# Non-interactive fast path:
# - suppress pretty output for CI/cron/TERM=dumb
# - still allow explicit JSON output when requested
if [[ -n "${SOLEN_NO_TUI:-}" || "${TERM:-}" == "dumb" || ! -t 1 ]]; then
  if [[ "${1:-}" == "--json" ]]; then
    :
  else
    exit 0
  fi
fi
# summary: SOLEN system summary (fast MOTD) with --json and --plain
# tags: motd,summary,inventory
# verbs: info
# outputs: status,summary,details,metrics
# root: false
# since: 0.1.0
# breaking: false

set -Eeuo pipefail

THIS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Optional cross‑distro helpers for updates count
if [ -f "${THIS_DIR}/../lib/pm.sh" ]; then . "${THIS_DIR}/../lib/pm.sh"; fi
if [ -f "${THIS_DIR}/../lib/bigtext.sh" ]; then . "${THIS_DIR}/../lib/bigtext.sh"; fi

# Look settings: /etc/solen/motd.conf, then ~/.config/solen/motd.conf, then env.
#   icons=nerd|none          (env SOLEN_ICONS)          Nerd Font icons, off by default
#   hostname_banner=1|0      (env SOLEN_MOTD_HOSTNAME)  big hostname, on by default
MOTD_ICONS="none"
MOTD_HOSTBANNER=1
for _conf in /etc/solen/motd.conf "${XDG_CONFIG_HOME:-$HOME/.config}/solen/motd.conf"; do
  [ -r "$_conf" ] || continue
  while IFS='=' read -r _k _v; do
    _v="${_v%%#*}"
    _v="${_v//[[:space:]\"\']/}"
    case "${_k//[[:space:]]/}" in
      icons) MOTD_ICONS="$_v" ;;
      hostname_banner) MOTD_HOSTBANNER="$_v" ;;
    esac
  done < "$_conf"
done
MOTD_ICONS="${SOLEN_ICONS:-$MOTD_ICONS}"
MOTD_HOSTBANNER="${SOLEN_MOTD_HOSTNAME:-$MOTD_HOSTBANNER}"

PLAIN=${SOLEN_PLAIN:-0}
JSON=${SOLEN_JSON:-0}
FULL=0
QUIET=0
WIDTH_MAX=80

# parse flags (keep backward compatible)
for arg in "$@"; do
  case "$arg" in
    --plain) PLAIN=1 ;;
    --json) JSON=1 ;;
    --full) FULL=1 ;;
    --quiet) QUIET=1 ;;
  esac
done

# non-interactive suppression (pretty output)
NONINT=0
# Consider non-interactive only when there's no TTY or TERM is dumb, or explicitly disabled.
# Do NOT rely on $- (scripts run in non-interactive shells but still print to TTY for MOTD).
if [ "${SOLEN_NO_TUI:-0}" = "1" ] || [ "${TERM:-}" = "dumb" ] || ! [ -t 1 ]; then
  NONINT=1
fi

C_RESET=""
C_TITLE=""
C_KEY=""
C_VAL=""
C_DIM=""
C_OK=""
C_WARN=""
C_ERR=""
C_ICON=""

if [ "$PLAIN" != "1" ] && [ -t 1 ]; then
  C_RESET=$'\033[0m'
  C_TITLE=$'\033[1;36m'
  C_KEY=$'\033[38;5;245m'
  C_VAL=$'\033[1;37m'
  C_DIM=$'\033[2m'
  C_OK=$'\033[32m'
  C_WARN=$'\033[33m'
  C_ERR=$'\033[31m'
  C_ICON=$'\033[38;5;117m'
fi

w() { printf "%s\n" "$*"; }

# Nerd Font icon + space for a label, or nothing when icons are off
ic() {
  [ "$MOTD_ICONS" = "nerd" ] || return 0
  local k="$1"
  if [ "$k" = "os" ]; then
    k="linux"
    if [ -r /etc/os-release ]; then
      local id id_like
      id="$(. /etc/os-release && echo "${ID:-}")"
      id_like="$(. /etc/os-release && echo "${ID_LIKE:-}")"
      case "$id" in
        debian | ubuntu | fedora | arch | centos | alpine | linuxmint) k="$id" ;;
        opensuse*) k="opensuse" ;;
        *) case "$id_like" in *ubuntu*) k=ubuntu ;; *debian*) k=debian ;; *arch*) k=arch ;; *fedora* | *rhel*) k=fedora ;; esac ;;
      esac
    fi
  fi
  case "$k" in
    host) printf '%s%s%s ' "$C_ICON" '' "$C_RESET" ;;
    cpu) printf '%s%s%s ' "$C_ICON" '' "$C_RESET" ;;
    mem) printf '%s%s%s ' "$C_ICON" '' "$C_RESET" ;;
    swap) printf '%s%s%s ' "$C_ICON" '' "$C_RESET" ;;
    disk) printf '%s%s%s ' "$C_ICON" '' "$C_RESET" ;;
    login) printf '%s%s%s ' "$C_ICON" '' "$C_RESET" ;;
    net) printf '%s%s%s ' "$C_ICON" '' "$C_RESET" ;;
    docker) printf '%s%s%s ' "$C_ICON" '' "$C_RESET" ;;
    podman) printf '%s%s%s ' "$C_ICON" '' "$C_RESET" ;;
    updates) printf '%s%s%s ' "$C_ICON" '' "$C_RESET" ;;
    services) printf '%s%s%s ' "$C_ICON" '' "$C_RESET" ;;
    linux) printf '%s%s%s ' "$C_ICON" '' "$C_RESET" ;;
    debian) printf '%s%s%s ' "$C_ICON" '' "$C_RESET" ;;
    ubuntu) printf '%s%s%s ' "$C_ICON" '' "$C_RESET" ;;
    fedora) printf '%s%s%s ' "$C_ICON" '' "$C_RESET" ;;
    arch) printf '%s%s%s ' "$C_ICON" '' "$C_RESET" ;;
    centos) printf '%s%s%s ' "$C_ICON" '' "$C_RESET" ;;
    alpine) printf '%s%s%s ' "$C_ICON" '' "$C_RESET" ;;
    opensuse) printf '%s%s%s ' "$C_ICON" '' "$C_RESET" ;;
    linuxmint) printf '%s%s%s ' "$C_ICON" '' "$C_RESET" ;;
  esac
}

# Big hostname banner in a cyan-to-violet gradient (plain: '#' and no color)
host_banner() {
  [ "$MOTD_HOSTBANNER" = "1" ] || return 0
  command -v solen_bigtext > /dev/null 2>&1 || return 0
  local name cols width
  name="$(hostname -s 2> /dev/null || hostname 2> /dev/null || uname -n)"
  name="${name%%.*}"
  [ -n "$name" ] || return 0
  cols="${COLUMNS:-$(tput cols 2> /dev/null || echo 80)}"
  [ "$cols" -gt "$WIDTH_MAX" ] && cols="$WIDTH_MAX"
  width="$(solen_bigtext_width "$name")"
  # too wide for the terminal: skip rather than wrap into a mess
  [ "$width" -le "$cols" ] || return 0
  local fill="█"
  [ "$PLAIN" = "1" ] && fill="#"
  local -a grad=($'\033[38;5;51m' $'\033[38;5;45m' $'\033[38;5;39m' $'\033[38;5;105m' $'\033[38;5;141m')
  local i=0 line
  while IFS= read -r line; do
    if [ -n "$C_RESET" ]; then printf '%s%s%s\n' "${grad[i]}" "$line" "$C_RESET"; else printf '%s\n' "$line"; fi
    i=$((i + 1))
  done < <(solen_bigtext "$name" "$fill")
}
trim80() { awk -v W="$WIDTH_MAX" '{s=$0; if(length(s)>W){printf "%s…\n", substr(s,1,W-1)} else print s }'; }
center() {
  # center to terminal width but cap at WIDTH_MAX
  local s="$1" cols="${COLUMNS:-80}"
  [ "$cols" -gt "$WIDTH_MAX" ] && cols="$WIDTH_MAX"
  local len=${#s}
  if [ "$len" -ge "$cols" ]; then
    w "$s" | trim80
    return
  fi
  local pad=$(((cols - len) / 2))
  printf "%*s%s\n" "$pad" "" "$s"
}

read_banner() {
  # Get version from serverutils
  local version=""
  local root
  root="$(cd "${THIS_DIR}/../.." 2> /dev/null && pwd)"
  if [ -n "$root" ] && [ -x "$root/serverutils" ]; then
    version=$("$root/serverutils" version 2> /dev/null | awk '{print $1}')
  fi
  [ -z "$version" ] && version="dev"

  # Clean up version: "0.1.0+2026-01-30.gd29f509" → "0.1.0 (d29f509)"
  if [[ "$version" == *"+"* ]]; then
    local base="${version%%+*}"
    local hash="${version##*.g}"
    version="$base ($hash)"
  fi

  # Try CWD, then repo root alongside serverutils
  local banner_file=""
  if [ -f "asciiart.ascii" ]; then
    banner_file="asciiart.ascii"
  elif [ -n "$root" ] && [ -f "$root/asciiart.ascii" ]; then
    banner_file="$root/asciiart.ascii"
  fi

  if [ -n "$banner_file" ]; then
    sed "s/{{VERSION}}/$version/" "$banner_file" | trim80
  fi
}

# --- data collectors (fast) ---
_host() { hostname 2> /dev/null || uname -n; }
_kernel() { uname -r; }
_uptime() {
  if [ -r /proc/uptime ]; then
    awk '{s=int($1); d=int(s/86400); h=int((s%86400)/3600); m=int((s%3600)/60);
      printf "%dd %dh %dm", d,h,m }' /proc/uptime
  else
    uptime | sed 's/.*up \([^,]*\), .*/\1/' || echo "unknown"
  fi
}
_os() {
  if command -v lsb_release > /dev/null 2>&1; then
    lsb_release -ds 2> /dev/null | sed 's/"//g'
  elif [ -r /etc/os-release ]; then
    . /etc/os-release
    echo "${PRETTY_NAME:-$NAME $VERSION_ID}"
  else
    uname -s
  fi
}
_cpu() {
  local loads cores
  loads=$(cat /proc/loadavg 2> /dev/null | awk '{print $1,$2,$3}')
  cores=$(getconf _NPROCESSORS_ONLN 2> /dev/null || nproc 2> /dev/null || echo 1)
  printf "%s %s\n" "$loads" "$cores"
}
_mem() {
  awk '
    BEGIN{used=0;cached=0;avail=0;total=0}
    /MemTotal:/ {total=$2/1024}
    /MemAvailable:/ {avail=$2/1024}
    /Cached:/ {cached=$2/1024}
    END{
      used=total-avail;
      pct=(total>0? (used*100/total):0);
      printf "%.0f %.0f %.0f %.0f %.1f\n", used,cached,avail,total,pct
    }' /proc/meminfo
}
_swap() {
  awk '
    /SwapTotal:/ {t=$2/1024}
    /SwapFree:/ {f=$2/1024}
    END{
      u=t-f; pct=(t>0? (u*100/t):0);
      printf "%.0f %.0f %.1f\n", u,t,pct
    }' /proc/meminfo
}
_disk_line() {
  # mount used total pct
  df -P -BG "$1" 2> /dev/null | awk 'NR==2{gsub("G","",$2);gsub("G","",$3);gsub("%","",$5);
    printf "%s %.1f %.1f %.1f\n", $6,$3,$2,$5 }'
}
_net() {
  if command -v ip > /dev/null 2>&1; then
    local def if4 if6
    def=$(ip route 2> /dev/null | awk '/^default/{print $5; exit}')
    if4=$(ip -4 -o addr show dev "$def" 2> /dev/null | awk '{print $4; exit}')
    if6=$(ip -6 -o addr show dev "$def" 2> /dev/null | awk '{print $4; exit}')
    printf "%s|%s|%s\n" "${def:-unknown}" "${if4:-}" "${if6:-}"
  else
    printf "degraded||\n"
  fi
}

color_for_pct() {
  # echo color code based on pct thresholds
  local p="${1:-0}"
  if awk -v x="$p" 'BEGIN{exit !(x<50)}'; then
    printf "%s" "$C_OK"
  elif awk -v x="$p" 'BEGIN{exit !(x<80)}'; then
    printf "%s" "$C_WARN"
  else printf "%s" "$C_ERR"; fi
}

bar() {
  # Fancy unicode bar with color (if not plain)
  local pct="$1" width="${2:-22}"
  [ -z "$pct" ] && pct=0
  local fill
  fill=$(awk -v p="$pct" -v w="$width" "BEGIN{ if(p<0)p=0; if(p>100)p=100; printf \"%d\", int(p*w/100+0.5) }")
  [ "$fill" -gt "$width" ] && fill="$width"
  local filled_char unf_char
  if [ "$PLAIN" != "1" ]; then
    filled_char="█"
    unf_char="░"
  else
    filled_char="#"
    unf_char="-"
  fi
  local col
  col=$(color_for_pct "$pct")
  printf "["
  if [ "$PLAIN" != "1" ]; then printf "%s" "$col"; fi
  for _ in $(seq 1 "$fill"); do printf "%s" "$filled_char"; done
  if [ "$PLAIN" != "1" ]; then printf "%s" "$C_RESET"; fi
  for _ in $(seq $((fill + 1)) "$width"); do printf "%s" "$unf_char"; done
  printf "]"
}

# --- formatting helpers ---
to_gib() { awk -v m="$1" 'BEGIN{ printf "%.1f", m/1024 }'; }
pct_of() { awk -v a="$1" -v b="$2" 'BEGIN{ if(b==0){print 0}else{printf "%.1f", (a*100)/b} }'; }
pad2() { printf "%2s" "$1"; }
# Visible-width padding: pads $1 with spaces to width $2, ignoring ANSI color codes
# (a plain printf "%-Ns" would count escape-sequence bytes as visible chars and misalign)
vpad() {
  local s="$1" w="$2" plain len pad
  plain="$(printf '%s' "$s" | sed 's/\x1b\[[0-9;]*m//g')"
  len=${#plain}
  pad=$((w - len))
  [ "$pad" -lt 0 ] && pad=0
  printf '%s%*s' "$s" "$pad" ""
}

print_human() {
  # Banner (if present)
  read_banner || true

  # Header
  local host os kernel up
  host="$(_host)"
  os="$(_os)"
  kernel="$(_kernel)"
  up="$(_uptime)"
  local cpu loads l1 l5 l15 cores
  cpu="$(_cpu)"
  l1=$(awk '{print $1}' <<< "$cpu")
  l5=$(awk '{print $2}' <<< "$cpu")
  l15=$(awk '{print $3}' <<< "$cpu")
  cores=$(awk '{print $4}' <<< "$cpu")
  local used_m avail_m total_m mem_pct
  read used_m _ avail_m total_m mem_pct < <(_mem)
  local swap_used_m swap_total_m swap_pct
  read swap_used_m swap_total_m swap_pct < <(_swap)
  local droot_pct
  read _ _ _ droot_pct < <(_disk_line / || echo "/ 0 0 0")
  local def if4 if6
  IFS='|' read -r def if4 if6 < <(_net)

  local title
  title="${C_TITLE}SOLEN System Summary${C_RESET}"
  host_banner
  center "$title"
  w "$(ic host)${C_KEY}Host${C_RESET}: ${C_VAL}${host}${C_RESET}"
  w "$(ic os)${C_KEY}OS${C_RESET}:   ${C_VAL}${os}${C_RESET}  ${C_DIM}kernel${C_RESET} ${kernel}  ${C_DIM}uptime${C_RESET} ${up}"

  # CPU line with colored loads
  local l15_per_core
  l15_per_core=$(awk -v l="$l15" -v c="$cores" 'BEGIN{ if(c<1)c=1; printf "%.2f", l/c }')
  local c1 c5 c15
  c1=$(color_for_pct "$(awk -v l="$l1" -v c="$cores" 'BEGIN{ if(c<1)c=1; printf "%.0f", (l*100)/c }')")
  c5=$(color_for_pct "$(awk -v l="$l5" -v c="$cores" 'BEGIN{ if(c<1)c=1; printf "%.0f", (l*100)/c }')")
  c15=$(color_for_pct "$(awk -v l="$l15" -v c="$cores" 'BEGIN{ if(c<1)c=1; printf "%.0f", (l*100)/c }')")
  printf "%s%sCPU%s:  load %s%s%s/%s%s%s/%s%s%s  cores %s%s%s  15m/core %s%s%s\n" \
    "$(ic cpu)" "$C_KEY" "$C_RESET" \
    "$c1" "$l1" "$C_RESET" \
    "$c5" "$l5" "$C_RESET" \
    "$c15" "$l15" "$C_RESET" \
    "$C_VAL" "$cores" "$C_RESET" \
    "$C_VAL" "$l15_per_core" "$C_RESET"

  # Memory line
  local used_g total_g avail_g mem_val
  used_g=$(to_gib "$used_m")
  total_g=$(to_gib "$total_m")
  avail_g=$(to_gib "$avail_m")
  mem_val="${C_VAL}${used_g}G${C_RESET}/${C_VAL}${total_g}G${C_RESET} avail ${C_VAL}${avail_g}G${C_RESET}"
  printf "%s %s %s %s%s%%%s\n" "$(ic mem)${C_KEY}Mem${C_RESET}:" "$(vpad "$mem_val" 32)" "$(bar "$mem_pct" 24)" "${C_DIM}" "${mem_pct}" "${C_RESET}"

  # Swap line (if any)
  if [ "${swap_total_m:-0}" != "0" ]; then
    local swap_used_g swap_total_g swap_val
    swap_used_g=$(to_gib "$swap_used_m")
    swap_total_g=$(to_gib "$swap_total_m")
    swap_val="${C_VAL}${swap_used_g}G${C_RESET}/${C_VAL}${swap_total_g}G${C_RESET}"
    printf "%s %s %s %s%s%%%s\n" "$(ic swap)${C_KEY}Swap${C_RESET}:" "$(vpad "$swap_val" 32)" "$(bar "$swap_pct" 24)" "${C_DIM}" "${swap_pct}" "${C_RESET}"
  fi

  # Disks (top mounts)
  list_mounts() {
    df -P -BG -x tmpfs -x devtmpfs -x overlay -x squashfs -x efivarfs -x udev 2> /dev/null |
      awk 'NR>1 && $6!~/^\/(dev|sys|proc|run|boot\/efi)($|\/)/{gsub("G","",$2); gsub("G","",$3); gsub("%","",$5); printf "%s %s %s %s\n", $6,$3,$2,$5 }'
  }
  local printed=0
  while read -r mnt used total pct; do
    [ -z "$mnt" ] && continue
    local disk_val mnt_short
    mnt_short="$mnt"
    [ "${#mnt_short}" -gt 12 ] && mnt_short="${mnt_short:0:11}…"
    disk_val="$(vpad "$mnt_short" 13)${C_VAL}${used}G${C_RESET}/${C_VAL}${total}G${C_RESET}"
    printf "%s %s %s %s%s%%%s\n" "$(ic disk)${C_KEY}Disk${C_RESET}:" "$(vpad "$disk_val" 32)" "$(bar "$pct" 24)" "${C_DIM}" "${pct}" "${C_RESET}"
    printed=$((printed + 1))
    [ $printed -ge 3 ] && break
  done < <(list_mounts)

  # Last login (best-effort)
  last_line=""
  if command -v last > /dev/null 2>&1; then
    last_line=$(last -n 2 -R -w "$USER" 2> /dev/null | grep -v 'wtmp begins' | head -n1 | sed 's/  \+/ /g')
  fi
  if [ -n "$last_line" ]; then
    w "$(ic login)${C_KEY}Last login${C_RESET}: ${C_VAL}${last_line}${C_RESET}"
  fi

  # Network
  local net_line
  net_line="$(ic net)${C_KEY}Net${C_RESET}:  iface ${C_VAL}${def}${C_RESET}  ${C_DIM}IPv4${C_RESET} ${C_VAL}${if4:-none}${C_RESET}  ${C_DIM}IPv6${C_RESET} ${C_VAL}${if6:-none}${C_RESET}"
  w "$net_line"

  # Soft update reminder (read cached info only; no network here)
  local cache="${XDG_STATE_HOME:-$HOME/.local/state}/solen/update-cache.json"
  if [ -f "$cache" ]; then
    local inst latest ch
    inst=$("${THIS_DIR}/../../serverutils" version 2> /dev/null | awk '{print $1}')
    # update/check writes latest_version; .version kept for old caches
    latest=$(jq -r '.latest_version // .version // empty' "$cache" 2> /dev/null || true)
    ch=$(jq -r '.channel // "stable"' "$cache" 2> /dev/null || true)
    # SemVer compare with basic pre-release handling: rc/nightly < final
    if [ -n "$inst" ] && [ -n "$latest" ]; then
      # Build metadata (+date.gsha) never affects SemVer precedence; compare
      # without it and treat a differing build of the same version as newer
      # (releases are cut from main, so a different build is an update).
      local inst_core="${inst%%+*}" latest_core="${latest%%+*}"
      inst_main="${inst_core%%-*}"
      latest_main="${latest_core%%-*}"
      inst_pre="${inst_core#"${inst_main}"}"
      latest_pre="${latest_core#"${latest_main}"}"
      cmp_main=$(awk -v A="$inst_main" -v B="$latest_main" 'BEGIN{n=split(A,a,".");m=split(B,b,"."); for(i=1;i<= (n>m?n:m); i++){aa=(i<=n?a[i]:0);bb=(i<=m?b[i]:0); if(aa+0<bb+0){print -1; exit} if(aa+0>bb+0){print 1; exit}} print 0}')
      if [ "$cmp_main" -lt 0 ]; then
        cmp=-1
      elif [ "$cmp_main" -gt 0 ]; then
        cmp=1
      else
        # Same main; treat pre-release as lower than final
        if [ -n "$inst_pre" ] && [ -z "$latest_pre" ]; then
          cmp=-1
        elif [ -z "$inst_pre" ] && [ -n "$latest_pre" ]; then
          cmp=1
        elif [ "$inst" != "$latest" ]; then
          # Same version, different build: only newer if its build date
          # (+YYYY-MM-DD.gSHA) is later; never offer an older build
          local inst_date latest_date
          inst_date=$(printf '%s' "$inst" | sed -n 's/^[^+]*+\([0-9]\{4\}-[0-9]\{2\}-[0-9]\{2\}\).*/\1/p')
          latest_date=$(printf '%s' "$latest" | sed -n 's/^[^+]*+\([0-9]\{4\}-[0-9]\{2\}-[0-9]\{2\}\).*/\1/p')
          if [ -n "$inst_date" ] && [ -n "$latest_date" ] && ! [[ "$latest_date" > "$inst_date" ]]; then
            cmp=1
          else
            cmp=-1
          fi
        else cmp=0; fi
      fi
      if [ "$cmp" -lt 0 ]; then
        # Show at most once per day per version
        local stamp_dir="${XDG_STATE_HOME:-$HOME/.local/state}/solen"
        local stamp_file="$stamp_dir/update-notify.json"
        mkdir -p "$stamp_dir" 2> /dev/null || true
        local today
        today=$(date -u +%F)
        local stamped_ver="" stamped_date=""
        if [ -f "$stamp_file" ]; then
          stamped_ver=$(jq -r '.version // empty' "$stamp_file" 2> /dev/null || true)
          stamped_date=$(jq -r '.date // empty' "$stamp_file" 2> /dev/null || true)
        fi
        if [ "$stamped_ver" != "$latest" ] || [ "$stamped_date" != "$today" ]; then
          w "${C_DIM}· solen: update available — ${inst} → ${latest} (${ch}); run ${C_VAL}serverutils update --apply --yes${C_RESET}"
          printf '{"version":"%s","date":"%s"}\n' "$latest" "$today" > "$stamp_file" 2> /dev/null || true
        fi
      fi
    fi
  fi
}

print_json() {
  local host os kernel up
  host="$(_host)"
  os="$(_os)"
  kernel="$(_kernel)"
  up="$(_uptime)"
  local cpu l1 l5 l15 cores
  cpu="$(_cpu)"
  l1=$(awk '{print $1}' <<< "$cpu")
  l5=$(awk '{print $2}' <<< "$cpu")
  l15=$(awk '{print $3}' <<< "$cpu")
  cores=$(awk '{print $4}' <<< "$cpu")
  local used_m avail_m total_m mem_pct
  read used_m _ avail_m total_m mem_pct < <(_mem)
  local swap_used_m swap_total_m swap_pct
  read swap_used_m swap_total_m swap_pct < <(_swap)
  local _m _u _t droot_pct
  read _m _u _t droot_pct < <(_disk_line / || echo "/ 0 0 0")
  local def if4 if6
  IFS='|' read -r def if4 if6 < <(_net)
  local l15_per_core
  l15_per_core=$(awk -v l="$l15" -v c="$cores" 'BEGIN{ if(c<1)c=1; printf "%.2f", l/c }')

  local summary
  summary="${host} — ${os}; load ${l1}/${l5}/${l15} on ${cores} cores; mem ${used_m}Mi/${total_m}Mi; root ${droot_pct}%"

  # Optional extras: updates, services, containers
  local updates=""
  if command -v pm_detect > /dev/null 2>&1; then pm_detect || true; fi
  if command -v pm_check_updates_count > /dev/null 2>&1; then updates=$(pm_check_updates_count 2> /dev/null || echo 0); fi

  local services_json="[]" services_file
  if [ -f "$HOME/.config/solen/services" ]; then services_file="$HOME/.config/solen/services"; elif [ -f "/etc/solen/services" ]; then services_file="/etc/solen/services"; fi
  if [ -n "${services_file:-}" ]; then
    mapfile -t _lines < <(grep -v '^[[:space:]]*#' "$services_file" | sed '/^$/d')
    if [ ${#_lines[@]} -gt 0 ]; then
      local first=1
      services_json="["
      for ln in "${_lines[@]}"; do
        label="${ln%%;*}"
        target="${ln#*;}"
        status="down"
        if grep -q '\.' <<< "$target"; then
          systemctl is-active --quiet "$target" 2> /dev/null && status="up"
        else
          pgrep -f "$target" > /dev/null 2>&1 && status="up"
        fi
        esc_label=$(printf '%s' "$label" | sed 's/\\/\\\\/g; s/"/\\"/g')
        [ $first -eq 0 ] && services_json+=" ," || first=0
        services_json+="{\"label\":\"$esc_label\",\"status\":\"$status\"}"
      done
      services_json+="]"
    fi
  fi

  local docker_json podman_json
  docker_json=""
  podman_json=""
  if command -v docker > /dev/null 2>&1; then
    dr=$(docker ps -q 2> /dev/null | wc -l | tr -d ' ' || echo 0)
    dt=$(docker ps -aq 2> /dev/null | wc -l | tr -d ' ' || echo 0)
    dnames=$(docker ps --format '{{.Names}}' 2> /dev/null | head -n 3 | paste -sd, -)
    docker_json=$(printf '{"running":%s,"total":%s,"top":[%s]}' "$dr" "$dt" "$(printf '%s' "$dnames" | sed 's/\([^,]*\)/"\1"/g')")
  fi
  if command -v podman > /dev/null 2>&1; then
    pr=$(podman ps -q 2> /dev/null | wc -l | tr -d ' ' || echo 0)
    pt=$(podman ps -aq 2> /dev/null | wc -l | tr -d ' ' || echo 0)
    pnames=$(podman ps --format '{{.Names}}' 2> /dev/null | head -n 3 | paste -sd, -)
    podman_json=$(printf '{"running":%s,"total":%s,"top":[%s]}' "$pr" "$pt" "$(printf '%s' "$pnames" | sed 's/\([^,]*\)/"\1"/g')")
  fi

  if [ -n "$docker_json" ] || [ -n "$podman_json" ] || [ -n "$updates" ] || [ "$services_json" != "[]" ]; then
    printf '{"status":"ok","summary":"%s","ts":"%s","host":"%s","metrics":{"load1":%s,"load5":%s,"load15":%s,"cores":%s,"load15_per_core":%s,"mem_used_mi":%s,"mem_total_mi":%s,"mem_used_pct":%s,"swap_used_mi":%s,"swap_total_mi":%s,"swap_used_pct":%s,"disk_root_used_pct":%s},"details":{"default_iface":"%s","ipv4":"%s","ipv6":"%s","os":"%s","kernel":"%s","uptime":"%s"%s%s%s%s}}\n' \
      "$(echo "$summary" | sed 's/\\/\\\\/g; s/"/\\"/g')" "$(date -u +"%Y-%m-%dT%H:%M:%SZ")" "$host" \
      "$l1" "$l5" "$l15" "$cores" "$l15_per_core" "$used_m" "$total_m" "$mem_pct" "$swap_used_m" "$swap_total_m" "${swap_pct:-0}" "${droot_pct:-0}" \
      "${def:-unknown}" "${if4:-}" "${if6:-}" "$os" "$kernel" "$up" \
      "$([ -n "$updates" ] && printf ',"updates":%s' "$updates")" \
      "$([ -n "$docker_json" ] && printf ',"docker":%s' "$docker_json")" \
      "$([ -n "$podman_json" ] && printf ',"podman":%s' "$podman_json")" \
      "$([ "$services_json" != "[]" ] && printf ',"services":%s' "$services_json")"
  else
    printf '{"status":"ok","summary":"%s","ts":"%s","host":"%s","metrics":{"load1":%s,"load5":%s,"load15":%s,"cores":%s,"load15_per_core":%s,"mem_used_mi":%s,"mem_total_mi":%s,"mem_used_pct":%s,"swap_used_mi":%s,"swap_total_mi":%s,"swap_used_pct":%s,"disk_root_used_pct":%s},"details":{"default_iface":"%s","ipv4":"%s","ipv6":"%s","os":"%s","kernel":"%s","uptime":"%s"}}\n' \
      "$(echo "$summary" | sed 's/\\/\\\\/g; s/"/\\"/g')" "$(date -u +"%Y-%m-%dT%H:%M:%SZ")" "$host" \
      "$l1" "$l5" "$l15" "$cores" "$l15_per_core" "$used_m" "$total_m" "$mem_pct" "$swap_used_m" "$swap_total_m" "${swap_pct:-0}" "${droot_pct:-0}" \
      "${def:-unknown}" "${if4:-}" "${if6:-}" "$os" "$kernel" "$up"
  fi
}

main() {
  if [ "$JSON" = "1" ]; then
    print_json
    return
  fi
  # Pretty output gating in non-interactive
  if [ $NONINT -eq 1 ]; then
    return
  fi
  if [ $QUIET -eq 1 ]; then
    local host os cpu l1 l5 l15 used_m total_m upcnt
    host="$(_host)"
    os="$(_os)"
    cpu="$(_cpu)"
    l1=$(awk '{print $1}' <<< "$cpu")
    l5=$(awk '{print $2}' <<< "$cpu")
    l15=$(awk '{print $3}' <<< "$cpu")
    read used_m _c _a total_m _p < <(_mem)
    upcnt=""
    if command -v pm_detect > /dev/null 2>&1 && command -v pm_check_updates_count > /dev/null 2>&1; then
      pm_detect || true
      upcnt=$(pm_check_updates_count 2> /dev/null || echo 0)
    fi
    printf "%s — load %s/%s/%s; mem %sMi/%sMi%s\n" "$host" "$l1" "$l5" "$l15" "$used_m" "$total_m" "${upcnt:+; updates ${upcnt}}"
    return
  fi
  print_human
  if [ $FULL -eq 1 ]; then
    # Services panel
    local services_file
    if [ -f "$HOME/.config/solen/services" ]; then services_file="$HOME/.config/solen/services"; elif [ -f "/etc/solen/services" ]; then services_file="/etc/solen/services"; fi
    if [ -n "${services_file:-}" ]; then
      w "$(ic services)${C_TITLE}""Services""${C_RESET}"
      while IFS= read -r line; do
        [ -z "$line" ] && continue
        grep -q '^#' <<< "$line" && continue
        label="${line%%;*}"
        target="${line#*;}"
        status="down"
        sym="✗"
        col="$C_ERR"
        if grep -q '\.' <<< "$target"; then
          systemctl is-active --quiet "$target" 2> /dev/null && {
            status="up"
            sym="✓"
            col="$C_OK"
          }
        else
          pgrep -f "$target" > /dev/null 2>&1 && {
            status="up"
            sym="✓"
            col="$C_OK"
          }
        fi
        w "  ${label}: ${col}${sym}${C_RESET} ${status}"
      done < "$services_file"
    fi
    # Containers
    if command -v docker > /dev/null 2>&1; then
      dr=$(docker ps -q 2> /dev/null | wc -l | tr -d ' ' || echo 0)
      dt=$(docker ps -aq 2> /dev/null | wc -l | tr -d ' ' || echo 0)
      w "$(ic docker)${C_TITLE}""Docker""${C_RESET}: running ${C_VAL}${dr}${C_RESET}/${C_VAL}${dt}${C_RESET}"
      docker ps --format '{{.Names}}' 2> /dev/null | head -n3 | awk '{printf "  - %s\n", $0}'
    fi
    if command -v podman > /dev/null 2>&1; then
      pr=$(podman ps -q 2> /dev/null | wc -l | tr -d ' ' || echo 0)
      pt=$(podman ps -aq 2> /dev/null | wc -l | tr -d ' ' || echo 0)
      w "$(ic podman)${C_TITLE}""Podman""${C_RESET}: running ${C_VAL}${pr}${C_RESET}/${C_VAL}${pt}${C_RESET}"
      podman ps --format '{{.Names}}' 2> /dev/null | head -n3 | awk '{printf "  - %s\n", $0}'
    fi
    # Updates
    upcnt=""
    if command -v pm_detect > /dev/null 2>&1 && command -v pm_check_updates_count > /dev/null 2>&1; then
      pm_detect || true
      upcnt=$(pm_check_updates_count 2> /dev/null || echo 0)
    fi
    if [ -n "$upcnt" ]; then w "$(ic updates)${C_TITLE}""Updates""${C_RESET}: ${C_VAL}${upcnt}${C_RESET}"; fi
  fi
}

main "$@"

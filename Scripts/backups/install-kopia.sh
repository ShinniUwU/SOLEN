#!/usr/bin/env bash

# SOLEN-META:
# name: backups/install-kopia
# summary: Install Kopia CLI via apt/dnf or download static binary
# requires: curl,tar,sudo
# tags: backup,kopia,install
# verbs: install
# since: 0.2.0
# breaking: false
# outputs: status, summary, actions
# root: false (uses sudo for system install)

set -euo pipefail

THIS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "${THIS_DIR}/../lib/solen.sh"
solen_init_flags

usage() {
  cat << EOF
Usage: $(basename "$0") [--method auto|apt|dnf|binary] [--dest <bindir>] [--version <v>] [--dry-run] [--json] [--yes]

Install Kopia CLI:
  - auto (default): apt on Debian/Ubuntu; dnf on Fedora/RHEL; else binary download
  - apt/dnf: install package via system manager
  - binary: download release tarball and install kopia to dest (default: /usr/local/bin or ~/.local/bin)

Environment:
  KOPIA_VERSION     Version tag (e.g., v0.17.0). If not set, latest is used for binary method.

Safety:
  - Dry-run by default if --yes not provided.
EOF
}

method="auto"
dest=""
version="${KOPIA_VERSION:-}"

while [[ $# -gt 0 ]]; do
  if solen_parse_common_flag "$1"; then
    shift
    continue
  fi
  case "$1" in
    --method)
      method="${2:-auto}"
      shift 2
      ;;
    --dest)
      dest="${2:-}"
      shift 2
      ;;
    --version)
      version="${2:-}"
      shift 2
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

pick_method() {
  case "$method" in
    apt | dnf | binary)
      echo "$method"
      return
      ;;
    auto)
      # Kopia isn't in the default Debian/Fedora repos (it needs kopia's own
      # repo), so only use the package manager when it can actually find it
      if command -v apt-cache > /dev/null 2>&1 && grep -q 'Candidate: [0-9]' < <(apt-cache policy kopia 2> /dev/null); then
        echo apt
        return
      fi
      if command -v dnf > /dev/null 2>&1 && dnf -q list --available kopia > /dev/null 2>&1; then
        echo dnf
        return
      fi
      echo binary
      return
      ;;
    *) echo binary ;;
  esac
}

chosen="$(pick_method)"

# Destination selection for binary install
if [[ -z "$dest" ]]; then
  if [[ ${EUID:-$(id -u 2> /dev/null || echo 1000)} -eq 0 ]]; then dest="/usr/local/bin"; else dest="${HOME}/.local/bin"; fi
fi

arch() {
  # Kopia release tarballs are named linux-x64 / linux-arm64 / linux-arm
  uname -m | sed 's/x86_64/x64/; s/amd64/x64/; s/aarch64/arm64/; s/armv7l/arm/; s/armv6l/arm/'
}

latest_version_cmd='curl -fsSL https://api.github.com/repos/kopia/kopia/releases/latest | sed -n "s/^  \"tag_name\": \"\\(.*\\)\",$/\1/p"'
if [[ -z "$version" && "$chosen" == "binary" ]]; then
  version_cmd="$latest_version_cmd"
  version_line=$(bash -c "$version_cmd" 2> /dev/null || true)
  if [[ -n "$version_line" ]]; then version="$version_line"; fi
fi
[[ -n "$version" ]] || version="v0.17.0"

tarname="kopia-${version#v}-linux-$(arch).tar.gz"
url="https://github.com/kopia/kopia/releases/download/${version}/${tarname}"
sums_url="https://github.com/kopia/kopia/releases/download/${version}/checksums.txt"

actions=""
case "$chosen" in
  apt)
    actions+=$'sudo apt update\n'
    actions+=$'sudo apt install -y kopia\n'
    ;;
  dnf)
    actions+=$'sudo dnf -y install kopia\n'
    ;;
  binary)
    # Extract into a securely-created temp dir (mktemp uses O_EXCL, so it
    # can't be pre-staged as a symlink) instead of a fixed, predictable
    # /tmp path that a local attacker could race to hijack.
    work_dir="$(mktemp -d)"
    extracted_dir="${work_dir}/kopia-${version#v}-linux-$(arch)"
    work_dir_q="$(printf '%q' "$work_dir")"
    dest_q="$(printf '%q' "$dest")"
    url_q="$(printf '%q' "$url")"
    tar_path_q="$(printf '%q' "${work_dir}/${tarname}")"
    extracted_dir_q="$(printf '%q' "$extracted_dir")"
    actions+="mkdir -p $dest_q"$'\n'
    actions+="curl -fsSL -o $tar_path_q $url_q"$'\n'
    # Verify against the release's published checksums before installing
    actions+="curl -fsSL $(printf '%q' "$sums_url") | grep -E $(printf '%q' "  ${tarname}\$") | sed $(printf '%q' "s|  |  ${work_dir}/|") | sha256sum -c -"$'\n'
    actions+="tar -C $work_dir_q -xzf $tar_path_q"$'\n'
    actions+="install -m 0755 ${extracted_dir_q}/kopia ${dest_q}/kopia"$'\n'
    actions+="rm -rf $work_dir_q"$'\n'
    ;;
esac

summary="install kopia via ${chosen} (to ${dest})"

if [[ $SOLEN_FLAG_DRYRUN -eq 1 || $SOLEN_FLAG_YES -eq 0 ]]; then
  if [[ $SOLEN_FLAG_JSON -eq 1 ]]; then
    solen_json_record ok "dry-run: $summary" "$actions" "\"would_change\":1"
  else
    solen_info "dry-run enforced (use --yes to apply)"
    printf '%s' "$actions"
  fi
  [[ -n "${work_dir:-}" ]] && rm -rf "$work_dir"
  exit 0
fi

changed=0
failed=0
while IFS= read -r line; do
  [[ -z "$line" ]] && continue
  if [[ "$line" == \#* ]]; then continue; fi
  [[ $SOLEN_FLAG_JSON -eq 1 ]] || solen_info "$line"
  set +e
  # JSON mode: keep stdout pure NDJSON; tool output goes to stderr (journal)
  if [[ $SOLEN_FLAG_JSON -eq 1 ]]; then bash -c "$line" >&2; else bash -c "$line"; fi
  rc=$?
  set -e
  if [[ $rc -eq 0 ]]; then
    changed=$((changed + 1))
  else
    failed=1
    solen_warn "step failed (rc=$rc): $line" >&2
    break
  fi
done <<< "$actions"
[[ -n "${work_dir:-}" ]] && rm -rf "$work_dir"

if [[ $failed -eq 1 ]]; then
  if [[ $SOLEN_FLAG_JSON -eq 1 ]]; then
    solen_json_record error "kopia install failed" "$actions" "\"changed\":${changed},\"code\":10"
  else
    solen_err "kopia install failed"
  fi
  exit 10
fi
if [[ $SOLEN_FLAG_JSON -eq 1 ]]; then
  solen_json_record ok "$summary" "$actions" "\"changed\":${changed}"
else
  solen_ok "$summary (changed=${changed})"
fi
exit 0

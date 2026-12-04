#!/usr/bin/env bash

# SOLEN-META:
# name: backups/run
# summary: Run or prune backups by profile (Kopia-backed; falls back to scaffold)
# requires: kopia,rsync
# tags: backup,retention
# verbs: backup
# since: 0.1.0
# breaking: false
# outputs: status, summary, metrics, actions
# root: false

set -euo pipefail

THIS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "${THIS_DIR}/../lib/solen.sh"
solen_init_flags

usage() {
  cat << EOF
Usage:
  $(basename "$0") run --profile <name> [--dest <path>] [--retention-days N] [--dry-run] [--json]
  $(basename "$0") prune --profile <name> [--dest <path>] [--retention-days N] [--dry-run] [--json]
  $(basename "$0") verify --profile <name> [--dest <path>] [--json]
  $(basename "$0") verify --all [--json]

Environment:
  SOLEN_BACKUPS_CONFIG   Path to profiles YAML (default: config/solen-backups.yaml)
  SOLEN_BACKUPS_DEST     Override destination root
  SOLEN_BACKUPS_RETENTION_DAYS  Override retention days

Safety:
  - Dry-run is enforced by default; use --yes or SOLEN_ASSUME_YES=1 to apply changes.
  - Policy gates: requires allow tokens backup-profile:<name> and backup-path:<dest>.

Notes:
  - Uses Kopia (filesystem repo by default under dest/kopia-repo). If Kopia not installed, acts as scaffold.
  - For S3, set env: SOLEN_KOPIA_S3_BUCKET, SOLEN_KOPIA_S3_REGION, [SOLEN_KOPIA_S3_PREFIX], [SOLEN_KOPIA_S3_ENDPOINT]
  - Repo password: set KOPIA_PASSWORD, or put it in KOPIA_PASSWORD_FILE (default ~/.serverutils/kopia-password,
    generated on first --yes run). The file is read into KOPIA_PASSWORD; kopia itself has no password-file variable.
  - Optional repo-per-profile: set SOLEN_KOPIA_REPO_PER_PROFILE=1 to use per-profile repo paths
EOF
}

cmd="${1:-}"
shift || true

profile=""
dest_override="${SOLEN_BACKUPS_DEST:-}"
ret_days="${SOLEN_BACKUPS_RETENTION_DAYS:-}"
repo_per_profile="${SOLEN_KOPIA_REPO_PER_PROFILE:-0}"
all_profiles=0
while [[ $# -gt 0 ]]; do
  if solen_parse_common_flag "$1"; then
    shift
    continue
  fi
  case "$1" in
    --profile)
      profile="${2:-}"
      shift 2
      ;;
    --dest)
      dest_override="${2:-}"
      shift 2
      ;;
    --retention-days)
      ret_days="${2:-}"
      shift 2
      ;;
    --all)
      all_profiles=1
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

[[ -n "$cmd" ]] || {
  solen_err "missing subcommand (run|prune)"
  usage
  exit 1
}
if [[ $all_profiles -eq 0 ]]; then
  [[ -n "$profile" ]] || {
    solen_err "missing --profile"
    usage
    exit 1
  }
fi

# Resolve config and dest
ROOT_DIR="$(cd "${THIS_DIR}/../.." && pwd)"
cfg_path="${SOLEN_BACKUPS_CONFIG:-${ROOT_DIR}/config/solen-backups.yaml}"
dest="${dest_override:-/var/backups/solen}"
ret_days="${ret_days:-7}"
if [[ ! "$ret_days" =~ ^[0-9]+$ ]]; then
  solen_err "invalid --retention-days: $ret_days (expected a non-negative integer)"
  exit 1
fi

# Policy tokens (scaffold): backup-profile:<name>, backup-path:<dest>
if ! solen_policy_allows_token "backup-profile:${profile}"; then
  if [[ ${SOLEN_FLAG_DRYRUN:-0} -eq 1 || ${SOLEN_FLAG_YES:-0} -eq 0 ]]; then
    policy_denied_profile=1
  else
    msg="policy refused: backup-profile:${profile}"
    [[ $SOLEN_FLAG_JSON -eq 1 ]] && solen_json_record error "$msg" "" "\"code\":4" || solen_err "$msg"
    exit 4
  fi
fi
if ! solen_policy_allows_token "backup-path:${dest}"; then
  if [[ ${SOLEN_FLAG_DRYRUN:-0} -eq 1 || ${SOLEN_FLAG_YES:-0} -eq 0 ]]; then
    policy_denied_dest=1
  else
    msg="policy refused: backup-path:${dest}"
    [[ $SOLEN_FLAG_JSON -eq 1 ]] && solen_json_record error "$msg" "" "\"code\":4" || solen_err "$msg"
    exit 4
  fi
fi

# Enforce dry-run by default (safety); require --yes for real changes
if [[ "$cmd" =~ ^(run|prune)$ ]]; then
  if [[ ${SOLEN_FLAG_DRYRUN:-0} -eq 0 && ${SOLEN_FLAG_YES:-0} -eq 0 ]]; then
    SOLEN_FLAG_DRYRUN=1
    if [[ $SOLEN_FLAG_JSON -eq 1 ]]; then
      solen_json_record warn "dry-run enforced (use --yes to apply changes)"
    else
      solen_warn "dry-run enforced (use --yes to apply changes)"
    fi
  fi
fi

# Helpers: parse YAML for sources and excludes
parse_profile_yaml() {
  # Emits lines: DEFEXCL <pattern> | SRC <path> | EXCL <path> <pattern>
  awk -v pname="$profile" '
    function trim(s){ sub(/^[[:space:]]+/,"",s); sub(/[[:space:]]+$/, "", s); return s }
    function stripq(s){ gsub(/^"|"$/, "", s); gsub(/^\047|\047$/, "", s); return s }
    # Value cleanup: quoted values end at the closing quote; unquoted values
    # drop a trailing " # comment" (YAML inline comment)
    function clean(s,  q, i){
      s=trim(s)
      q=substr(s,1,1)
      if (q=="\"" || q=="\047") { s=substr(s,2); i=index(s,q); if (i>0) s=substr(s,1,i-1); return s }
      sub(/[[:space:]]+#.*$/, "", s)
      return trim(s)
    }
    BEGIN{ in_def=0; in_def_ex=0; in_profiles=0; in_p=0; in_sources=0; in_src_ex=0; last_path="" }
    /^defaults:/ { in_def=1; in_def_ex=0; next }
    in_def && /^[^[:space:]]/ && $0 !~ /^defaults:/ { in_def=0; in_def_ex=0 }
    in_def && /exclude:/ {
      if ($0 ~ /\[/) { a=$0; sub(/^.*\[/,"",a); sub(/\].*$/, "", a); n=split(a, parts, /,[ ]*/);
        for (i=1;i<=n;i++){ p=clean(parts[i]); if (p!="") print "DEFEXCL " p }
      } else { in_def_ex=1 }
      next
    }
    in_def_ex && /^[[:space:]]*-[[:space:]]*/ { l=$0; sub(/^[[:space:]]*-[[:space:]]*/, "", l); l=clean(l); if(l!="") print "DEFEXCL " l; next }
    in_def_ex && !/^[[:space:]]*-[[:space:]]*/ { in_def_ex=0 }

    /^profiles:/ { in_profiles=1; next }
    in_profiles && /^[[:space:]]*-[[:space:]]*name:[[:space:]]*/ { name=$0; sub(/^[[:space:]]*-[[:space:]]*name:[[:space:]]*/, "", name); name=clean(name); in_p=(name==pname?1:0); in_sources=0; next }
    in_p && /^[[:space:]]*sources:[[:space:]]*$/ { in_sources=1; next }
    in_p && in_sources && /^[[:space:]]*-[[:space:]]*path:[[:space:]]*/ { p=$0; sub(/^[[:space:]]*-[[:space:]]*path:[[:space:]]*/, "", p); p=clean(p); last_path=p; if(p!="") print "SRC " p; next }
    in_p && in_sources && /^[[:space:]]*exclude:[[:space:]]*\[/ { a=$0; sub(/^.*\[/,"",a); sub(/\].*$/, "", a); n=split(a, parts, /,[ ]*/); for(i=1;i<=n;i++){ e=clean(parts[i]); if(e!="") print "EXCL " last_path " " e } next }
    in_p && in_sources && /^[[:space:]]*exclude:[[:space:]]*$/ { in_src_ex=1; next }
    in_src_ex && /^[[:space:]]*-[[:space:]]*/ { e=$0; sub(/^[[:space:]]*-[[:space:]]*/, "", e); e=clean(e); if(e!="") print "EXCL " last_path " " e; next }
    in_src_ex && !/^[[:space:]]*-[[:space:]]*/ { in_src_ex=0 }
  ' "$cfg_path"
}

declare -a SRC_PATHS=()
declare -A EXCLUDES_FOR=()
declare -a DEFAULT_EXCLUDES=()
while IFS= read -r line; do
  [[ -z "$line" ]] && continue
  case "$line" in
    DEFEXCL\ *) DEFAULT_EXCLUDES+=("${line#DEFEXCL }") ;;
    SRC\ *) SRC_PATHS+=("${line#SRC }") ;;
    EXCL\ *)
      rest="${line#EXCL }"
      pth="${rest%% *}"
      pat="${rest#* }"
      EXCLUDES_FOR["$pth"]+="|$pat"
      ;;
  esac
done < <(parse_profile_yaml)

if [[ $all_profiles -eq 1 && "$cmd" != "verify" ]]; then
  solen_err "--all is only supported with verify"
  exit 1
fi
if [[ ${#SRC_PATHS[@]} -eq 0 && $all_profiles -eq 0 ]]; then
  solen_err "no sources found for profile: ${profile} (config: ${cfg_path})"
  [[ $SOLEN_FLAG_JSON -eq 1 ]] && solen_json_record error "no sources for ${profile}" "" "\"code\":2"
  exit 2
fi

# Begin line
if [[ $all_profiles -eq 1 ]]; then
  begin_msg="begin: ${cmd} all profiles"
else
  begin_msg="begin: ${cmd} ${profile} with ${#SRC_PATHS[@]} source(s)"
fi
if [[ $SOLEN_FLAG_JSON -eq 1 ]]; then
  solen_json_record ok "$begin_msg"
else
  solen_info "$begin_msg"
fi

prune_planned=1

use_kopia=0
if command -v kopia > /dev/null 2>&1; then use_kopia=1; fi

# Repository selection (default: filesystem repo under dest/kopia-repo)
repo_kind="filesystem"
repo_path="${dest%/}/kopia-repo"
if [[ -n "${SOLEN_KOPIA_S3_BUCKET:-}" ]]; then
  repo_kind="s3"
  if [[ "$repo_per_profile" == "1" ]]; then
    repo_path="s3://${SOLEN_KOPIA_S3_BUCKET}/${SOLEN_KOPIA_S3_PREFIX:-solen}/${profile}"
  else
    repo_path="s3://${SOLEN_KOPIA_S3_BUCKET}/${SOLEN_KOPIA_S3_PREFIX:-solen}"
  fi
else
  if [[ "$repo_per_profile" == "1" ]]; then
    repo_path="${dest%/}/kopia-repo-${profile}"
  fi
fi

# Password resolution
KOPIA_PASSWORD_FILE_DEFAULT="${HOME}/.serverutils/kopia-password"
if [[ -z "${KOPIA_PASSWORD:-}" && -z "${KOPIA_PASSWORD_FILE:-}" ]]; then
  if [[ ! -f "$KOPIA_PASSWORD_FILE_DEFAULT" ]]; then
    if [[ $SOLEN_FLAG_DRYRUN -eq 0 && $SOLEN_FLAG_YES -eq 1 ]]; then
      mkdir -p "$(dirname "$KOPIA_PASSWORD_FILE_DEFAULT")"
      # Create with 600 perms before any content is written, closing the
      # window where the plaintext password would otherwise be
      # world/group-readable under the default umask.
      install -m 600 /dev/null "$KOPIA_PASSWORD_FILE_DEFAULT"
      # pipefail must be off for this pipeline: `head` closing its stdin
      # after 32 bytes sends `tr` a SIGPIPE (exit 141), which pipefail
      # would otherwise propagate as this pipeline's status under set -e.
      (
        set +o pipefail
        tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 32 > "$KOPIA_PASSWORD_FILE_DEFAULT"
      )
    fi
  fi
  KOPIA_PASSWORD_FILE="$KOPIA_PASSWORD_FILE_DEFAULT"
fi
# kopia reads only KOPIA_PASSWORD from the environment. Export it in-process
# (never on a command line, where it would show in plans, logs and ps).
if [[ -z "${KOPIA_PASSWORD:-}" && -r "${KOPIA_PASSWORD_FILE:-}" ]]; then
  KOPIA_PASSWORD="$(< "$KOPIA_PASSWORD_FILE")"
  export KOPIA_PASSWORD
fi

# Build planned actions
actions_list=""
if [[ $use_kopia -eq 1 ]]; then
  # choose sudo for filesystem repo in /var*
  use_sudo=0
  if [[ "$repo_kind" == "filesystem" ]] && [[ "$repo_path" == /var/* ]]; then use_sudo=1; fi
  SUDO=""
  [[ $use_sudo -eq 1 ]] && SUDO="sudo --preserve-env=KOPIA_PASSWORD"

  if [[ "$repo_kind" == "filesystem" ]]; then
    repo_path_q="$(printf '%q' "$repo_path")"
    actions_list+="$SUDO mkdir -p $repo_path_q"$'\n'
    actions_list+="${SUDO:+$SUDO }kopia repository connect filesystem --path $repo_path_q 2>/dev/null || ${SUDO:+$SUDO }kopia repository create filesystem --path $repo_path_q"$'\n'
  else
    # S3 repo: require bucket & region
    if [[ -z "${SOLEN_KOPIA_S3_REGION:-${AWS_REGION:-}}" ]]; then
      actions_list+="# ERROR: missing SOLEN_KOPIA_S3_REGION or AWS_REGION for S3 repo"$'\n'
    fi
    region="${SOLEN_KOPIA_S3_REGION:-${AWS_REGION:-}}"
    endpoint_opt=""
    [[ -n "${SOLEN_KOPIA_S3_ENDPOINT:-}" ]] && endpoint_opt=" --endpoint=$(printf '%q' "${SOLEN_KOPIA_S3_ENDPOINT}")"
    bucket_q="$(printf '%q' "${SOLEN_KOPIA_S3_BUCKET}")"
    prefix_q="$(printf '%q' "${SOLEN_KOPIA_S3_PREFIX:-solen}")"
    region_q="$(printf '%q' "$region")"
    actions_list+="kopia repository connect s3 --bucket $bucket_q --prefix $prefix_q --region $region_q${endpoint_opt} 2>/dev/null || kopia repository create s3 --bucket $bucket_q --prefix $prefix_q --region $region_q${endpoint_opt}"$'\n'
  fi
  # snapshots per source. Excludes and retention live in the per-source kopia
  # policy (`kopia snapshot create` has no exclude flag), so set the policy
  # first, then snapshot.
  for src in "${SRC_PATHS[@]}"; do
    src_q="$(printf '%q' "$src")"
    ignore_flags=()
    for ex in "${DEFAULT_EXCLUDES[@]}"; do ignore_flags+=("--add-ignore" "$ex"); done
    exlist="${EXCLUDES_FOR[$src]:-}"
    if [[ -n "$exlist" ]]; then
      IFS='|' read -r -a eps <<< "$exlist"
      for e in "${eps[@]}"; do [[ -n "$e" ]] && ignore_flags+=("--add-ignore" "$e"); done
    fi
    # Retention: keep one snapshot per day for ret_days days (nightly timer).
    # ret_days validated numeric above.
    policy_line="${SUDO:+$SUDO }kopia policy set $src_q --keep-daily ${ret_days}"
    if [[ ${#ignore_flags[@]} -gt 0 ]]; then
      policy_line+=" $(printf '%q ' "${ignore_flags[@]}")"
    fi
    actions_list+="${policy_line% }"$'\n'
    actions_list+="${SUDO:+$SUDO }kopia snapshot create $src_q"$'\n'
  done
  actions_list+="${SUDO:+$SUDO }kopia maintenance run"$'\n'
else
  # Scaffold fallback (rsync-style plan only)
  actions_list=$(
    cat << A
mkdir -p "${dest}/${profile}-YYYYMMDD-HHMMSS"
rsync -aAXH --delete <sources...> "${dest}/${profile}-.../"
ln -sfn "${dest}/${profile}-..." "${dest}/${profile}-latest"
find "${dest}" -maxdepth 1 -name "${profile}-*" -mtime +${ret_days} -type d -print -delete
A
  )
fi

if [[ "$cmd" == "run" ]]; then
  if [[ $SOLEN_FLAG_DRYRUN -eq 1 ]]; then
    rollup="would back up ${#SRC_PATHS[@]} source(s) using $([[ $use_kopia -eq 1 ]] && echo kopia || echo scaffold), would prune ${prune_planned}"
    echo "would change $((${#SRC_PATHS[@]} + prune_planned + 1)) items"
    if [[ $SOLEN_FLAG_JSON -eq 1 ]]; then
      if [[ ${policy_denied_profile:-0} -eq 1 || ${policy_denied_dest:-0} -eq 1 ]]; then
        solen_json_record warn "policy would refuse backup (dry-run)" "$actions_list" "\"metrics\":{\"sources\":${#SRC_PATHS[@]},\"prune_planned\":${prune_planned}}"
      else
        solen_json_record ok "$rollup" "$actions_list" "\"metrics\":{\"sources\":${#SRC_PATHS[@]},\"prune_planned\":${prune_planned}}"
      fi
    else
      if [[ ${policy_denied_profile:-0} -eq 1 || ${policy_denied_dest:-0} -eq 1 ]]; then
        solen_warn "policy would refuse backup (dry-run)"
      else
        solen_ok "$rollup"
      fi
    fi
    exit 0
  else
    if [[ $use_kopia -eq 0 ]]; then
      summary="backup complete (scaffold mode; kopia not installed)"
      if [[ $SOLEN_FLAG_JSON -eq 1 ]]; then
        solen_json_record ok "$summary" "$actions_list" "\"metrics\":{\"sources\":${#SRC_PATHS[@]}}"
      else
        solen_ok "$summary"
      fi
      exit 0
    fi
    # Execute planned actions line-by-line
    changed=0
    failed=0
    verified=0
    while IFS= read -r line; do
      [[ -z "$line" ]] && continue
      # echo command lines and skip comments; a planning error is a failure
      if [[ "$line" == \#* ]]; then
        solen_warn "skip: ${line#\# }" >&2
        [[ "$line" == "# ERROR"* ]] && failed=$((failed + 1))
        continue
      fi
      [[ $SOLEN_FLAG_JSON -eq 1 ]] || solen_info "$line"
      set +e
      # JSON mode: keep stdout pure NDJSON; tool output goes to stderr (journal)
      if [[ $SOLEN_FLAG_JSON -eq 1 ]]; then bash -c "$line" >&2; else bash -c "$line"; fi
      rc=$?
      set -e
      if [[ $rc -eq 0 ]]; then
        changed=$((changed + 1))
      else
        failed=$((failed + 1))
        solen_warn "step failed (rc=$rc): $line" >&2
      fi
    done <<< "$actions_list"
    # Post-run: verify snapshots exist (best-effort)
    for src in "${SRC_PATHS[@]}"; do
      set +e
      if [[ "$repo_kind" == "filesystem" && "$repo_path" == /var/* ]]; then
        SUDO="sudo --preserve-env=KOPIA_PASSWORD"
      else
        SUDO=""
      fi
      $SUDO kopia snapshot list "$src" > /dev/null 2>&1
      rc=$?
      set -e
      if [[ $rc -eq 0 ]]; then verified=$((verified + 1)); fi
    done
    st="ok"
    summary="backup complete (kopia)"
    if [[ $failed -gt 0 || $verified -lt ${#SRC_PATHS[@]} ]]; then
      st="error"
      summary="backup FAILED (kopia): ${failed} step(s) failed, ${verified}/${#SRC_PATHS[@]} sources verified"
    fi
    if [[ $SOLEN_FLAG_JSON -eq 1 ]]; then
      solen_json_record "$st" "$summary" "$actions_list" "\"metrics\":{\"sources\":${#SRC_PATHS[@]},\"changed\":${changed},\"failed\":${failed},\"verified\":${verified}}"
    elif [[ "$st" == ok ]]; then
      solen_ok "$summary (sources=${#SRC_PATHS[@]}, verified=${verified})"
    else
      solen_err "$summary"
    fi
    [[ "$st" == ok ]] || exit 10
    exit 0
  fi
elif [[ "$cmd" == "prune" ]]; then
  if [[ $SOLEN_FLAG_DRYRUN -eq 1 ]]; then
    rollup="would prune ${prune_planned} old sets"
    echo "would change ${prune_planned} items"
    if [[ $SOLEN_FLAG_JSON -eq 1 ]]; then
      solen_json_record ok "$rollup" "$actions_list" "\"metrics\":{\"prune_planned\":${prune_planned}}"
    else
      solen_ok "$rollup"
    fi
    exit 0
  else
    if [[ $use_kopia -eq 1 ]]; then
      # Connect (first planned line), then full maintenance, which deletes
      # snapshots/content already expired by the per-source retention policy.
      connect_line="$(printf '%s\n' "$actions_list" | grep -m1 'kopia repository connect' || true)"
      maint_line="$(printf '%s\n' "$actions_list" | grep -m1 'kopia maintenance run' || true)"
      [[ -n "$maint_line" ]] && maint_line+=" --full"
      rc=0
      set +e
      [[ -n "$connect_line" ]] && bash -c "$connect_line" > /dev/null
      rc=$?
      if [[ $rc -eq 0 && -n "$maint_line" ]]; then
        if [[ $SOLEN_FLAG_JSON -eq 1 ]]; then bash -c "$maint_line" >&2; else bash -c "$maint_line"; fi
        rc=$?
      fi
      set -e
      if [[ $rc -ne 0 ]]; then
        solen_err "kopia maintenance returned rc=$rc"
        [[ $SOLEN_FLAG_JSON -eq 1 ]] && solen_json_record error "prune/maintenance failed (kopia rc=$rc)" "$actions_list" "\"code\":10"
        exit 10
      fi
      summary="prune/maintenance complete (kopia)"
    else
      summary="prune complete (scaffold)"
    fi
    if [[ $SOLEN_FLAG_JSON -eq 1 ]]; then
      solen_json_record ok "$summary" "$actions_list" "\"metrics\":{\"pruned\":1}"
    else
      solen_ok "$summary"
    fi
    exit 0
  fi
elif [[ "$cmd" == "verify" ]]; then
  if ! command -v kopia > /dev/null 2>&1; then
    solen_err "kopia not installed"
    [[ $SOLEN_FLAG_JSON -eq 1 ]] && solen_json_record error "kopia not installed" "" "\"code\":2"
    exit 2
  fi
  # Same repo selection and privilege as the run plan, so verify reads the
  # kopia config the backup actually wrote (root's for /var repos).
  verify_sudo=()
  # shellcheck disable=SC2206
  [[ -n "${SUDO:-}" ]] && verify_sudo=($SUDO)
  kopia_v() { "${verify_sudo[@]}" kopia "$@"; }
  connect_repo_for() { # profile
    local p="$1"
    if [[ "$repo_kind" == filesystem ]]; then
      local rp="${dest%/}/kopia-repo"
      [[ "$repo_per_profile" == "1" ]] && rp="${dest%/}/kopia-repo-${p}"
      kopia_v repository connect filesystem --path "$rp" > /dev/null 2>&1 || true
    else
      local pre="${SOLEN_KOPIA_S3_PREFIX:-solen}"
      [[ "$repo_per_profile" == "1" ]] && pre="${pre}/${p}"
      local s3=(--bucket "${SOLEN_KOPIA_S3_BUCKET}" --prefix "$pre" --region "${SOLEN_KOPIA_S3_REGION:-${AWS_REGION:-}}")
      [[ -n "${SOLEN_KOPIA_S3_ENDPOINT:-}" ]] && s3+=("--endpoint=${SOLEN_KOPIA_S3_ENDPOINT}")
      kopia_v repository connect s3 "${s3[@]}" > /dev/null 2>&1 || true
    fi
  }
  latest_snapshot() { # src -> newest startTime or empty
    kopia_v snapshot list "$1" --json 2> /dev/null | jq -r 'map(.startTime) | max // empty' 2> /dev/null || true
  }
  if [[ $all_profiles -eq 1 ]]; then
    mapfile -t PROFILES < <(awk '/^[[:space:]]*-[[:space:]]*name:/{print $3}' "$cfg_path" | sed "s/[\"']//g")
  else
    PROFILES=("$profile")
  fi
  ok_total=0
  src_total=0
  actions=""
  for p in "${PROFILES[@]}"; do
    profile="$p"
    SRC_PATHS=()
    while IFS= read -r line; do
      case "$line" in SRC\ *) SRC_PATHS+=("${line#SRC }") ;; esac
    done < <(parse_profile_yaml)
    connect_repo_for "$p"
    for src in "${SRC_PATHS[@]}"; do
      src_total=$((src_total + 1))
      latest="$(latest_snapshot "$src")"
      if [[ -n "$latest" ]]; then
        ok_total=$((ok_total + 1))
        actions+="OK   [$p] $src -> $latest"$'\n'
      else
        actions+="MISS [$p] $src"$'\n'
      fi
    done
  done
  st="ok"
  [[ $ok_total -lt $src_total ]] && st="warn"
  summary="verify ${ok_total}/${src_total} sources have snapshots"
  if [[ $SOLEN_FLAG_JSON -eq 1 ]]; then
    solen_json_record "$st" "$summary" "$actions" "\"metrics\":{\"sources\":${src_total},\"ok\":${ok_total}}"
  else
    printf '%s' "$actions"
    if [[ "$st" == ok ]]; then solen_ok "$summary"; else solen_warn "$summary"; fi
  fi
  exit 0
else
  solen_err "unknown subcommand: $cmd"
  usage
  exit 1
fi

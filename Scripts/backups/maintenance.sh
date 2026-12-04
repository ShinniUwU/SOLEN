#!/usr/bin/env bash

# SOLEN-META:
# name: backups/maintenance
# summary: Run Kopia repository maintenance (quick by default) for the configured repo
# requires: kopia,sudo
# tags: backup,kopia,maintenance
# verbs: prune,maintain
# since: 0.2.0
# breaking: false
# outputs: status, summary, actions
# root: false (uses sudo when repo under /var)

set -euo pipefail

THIS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "${THIS_DIR}/../lib/solen.sh"
solen_init_flags

usage() {
  cat << EOF
Usage: $(basename "$0") [--dest <root>] [--quick|--full] [--dry-run] [--json] [--yes]

Determines the Kopia repo from dest (default: /var/backups/solen/kopia-repo filesystem repo),
or uses S3 configuration via environment variables like in backups/run.

Environment (S3 optional):
  SOLEN_KOPIA_S3_BUCKET, SOLEN_KOPIA_S3_REGION, [SOLEN_KOPIA_S3_PREFIX], [SOLEN_KOPIA_S3_ENDPOINT]
  KOPIA_PASSWORD, or KOPIA_PASSWORD_FILE (read into KOPIA_PASSWORD; default ~/.serverutils/kopia-password)
EOF
}

dest_root="/var/backups/solen"
mode="quick"

while [[ $# -gt 0 ]]; do
  if solen_parse_common_flag "$1"; then
    shift
    continue
  fi
  case "$1" in
    --dest)
      dest_root="${2:-/var/backups/solen}"
      shift 2
      ;;
    --quick)
      mode="quick"
      shift
      ;;
    --full)
      mode="full"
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

if [[ $SOLEN_FLAG_DRYRUN -eq 0 || $SOLEN_FLAG_YES -eq 1 ]]; then
  if ! command -v kopia > /dev/null 2>&1; then
    solen_err "kopia not installed"
    [[ $SOLEN_FLAG_JSON -eq 1 ]] && solen_json_record error "kopia not installed" "" "\"code\":2"
    exit 2
  fi
fi

repo_kind=filesystem
repo_path="${dest_root%/}/kopia-repo"
if [[ -n "${SOLEN_KOPIA_S3_BUCKET:-}" ]]; then repo_kind=s3; fi

KOPIA_PASSWORD_FILE_DEFAULT="${HOME}/.serverutils/kopia-password"
# kopia reads only KOPIA_PASSWORD; load it in-process, never on a command line
if [[ -z "${KOPIA_PASSWORD:-}" ]]; then
  pw_file="${KOPIA_PASSWORD_FILE:-$KOPIA_PASSWORD_FILE_DEFAULT}"
  if [[ -r "$pw_file" ]]; then
    KOPIA_PASSWORD="$(< "$pw_file")"
    export KOPIA_PASSWORD
  fi
fi

actions=""
SUDO=""
[[ "$repo_kind" == filesystem && "$repo_path" == /var/* ]] && SUDO="sudo --preserve-env=KOPIA_PASSWORD"
kopia_cmd="${SUDO:+$SUDO }kopia"
if [[ "$repo_kind" == filesystem ]]; then
  repo_path_q="$(printf '%q' "$repo_path")"
  actions+="${kopia_cmd} repository connect filesystem --path ${repo_path_q} 2>/dev/null || ${kopia_cmd} repository create filesystem --path ${repo_path_q}"$'\n'
else
  region="${SOLEN_KOPIA_S3_REGION:-${AWS_REGION:-}}"
  s3_opts="--bucket $(printf '%q' "${SOLEN_KOPIA_S3_BUCKET}") --prefix $(printf '%q' "${SOLEN_KOPIA_S3_PREFIX:-solen}") --region $(printf '%q' "$region")"
  [[ -n "${SOLEN_KOPIA_S3_ENDPOINT:-}" ]] && s3_opts+=" --endpoint=$(printf '%q' "${SOLEN_KOPIA_S3_ENDPOINT}")"
  actions+="${kopia_cmd} repository connect s3 ${s3_opts} 2>/dev/null || ${kopia_cmd} repository create s3 ${s3_opts}"$'\n'
fi
# quick is kopia's default; only --full is a flag
if [[ "$mode" == full ]]; then
  actions+="${kopia_cmd} maintenance run --full"$'\n'
else
  actions+="${kopia_cmd} maintenance run"$'\n'
fi

summary="kopia maintenance (${mode}) on ${repo_kind} repo"

if [[ $SOLEN_FLAG_DRYRUN -eq 1 || $SOLEN_FLAG_YES -eq 0 ]]; then
  if [[ $SOLEN_FLAG_JSON -eq 1 ]]; then
    solen_json_record ok "dry-run: $summary" "$actions" "\"would_change\":1"
  else
    solen_info "dry-run enforced (use --yes to apply)"
    printf '%s' "$actions"
  fi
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
    failed=$((failed + 1))
    solen_warn "step failed (rc=$rc): $line" >&2
  fi
done <<< "$actions"

maint_info=""
packs="" contents="" errors=0 compaction_mentions=0
set +e
maint_info=$($SUDO kopia maintenance info 2> /dev/null)
rc_info=$?
stats_json=$($SUDO kopia content stats --json 2> /dev/null)
rc_stats=$?
set -e
if [[ $rc_info -eq 0 && -n "$maint_info" ]]; then
  # grep exits 1 on zero matches; with pipefail + set -e that used to kill
  # every healthy run, so count with -c and tolerate "no match"
  errors=$(printf '%s\n' "$maint_info" | grep -ci 'error' || true)
  compaction_mentions=$(printf '%s\n' "$maint_info" | grep -ci 'compact' || true)
fi
if [[ $rc_stats -eq 0 && -n "$stats_json" ]]; then
  packs=$(printf '%s' "$stats_json" | jq -r '.packCount // empty' 2> /dev/null || true)
  contents=$(printf '%s' "$stats_json" | jq -r '.contentCount // .count // empty' 2> /dev/null || true)
  [[ "$packs" =~ ^[0-9]+$ ]] || packs=""
  [[ "$contents" =~ ^[0-9]+$ ]] || contents=""
fi

if [[ $SOLEN_FLAG_JSON -eq 1 ]]; then
  metrics="\"changed\":${changed},\"mode\":\"${mode}\",\"repo_kind\":\"${repo_kind}\""
  [[ -n "$packs" ]] && metrics="$metrics,\"packCount\":${packs}"
  [[ -n "$contents" ]] && metrics="$metrics,\"contentCount\":${contents}"
  metrics="$metrics,\"compaction_mentions\":${compaction_mentions},\"errors\":${errors},\"failed_steps\":${failed}"
  solen_json_record "$([[ $failed -gt 0 ]] && echo error || echo ok)" "$summary" "$actions" "${metrics}"
else
  extra=""
  [[ -n "$packs" ]] && extra="$extra packs=$packs"
  [[ -n "$contents" ]] && extra="$extra contents=$contents"
  [[ "$compaction_mentions" != "0" ]] && extra="$extra compaction_mentions=$compaction_mentions"
  [[ "$errors" != "0" ]] && extra="$extra errors=$errors"
  if [[ $failed -gt 0 ]]; then
    solen_err "$summary failed (${failed} step(s) failed${extra})"
  else
    solen_ok "$summary (changed=${changed}${extra})"
  fi
fi
[[ $failed -gt 0 ]] && exit 10
exit 0

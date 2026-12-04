#!/usr/bin/env bash

# SOLEN-META:
# name: docker/update-docker-compose-app
# summary: Pull latest images and restart a Docker Compose stack in a directory
# requires: docker,docker-compose
# tags: docker,update,deploy
# verbs: ensure,fix
# since: 0.1.0
# breaking: false
# outputs: status, summary, actions[]
# root: false

# Strict mode
set -euo pipefail

THIS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "${THIS_DIR}/../lib/solen.sh"
solen_init_flags

usage() {
  cat << EOF
Usage: $0 [--dry-run] [--json] [--yes] <path_to_compose_dir>

Pull latest images and restart a Docker Compose app in the given directory.
Requires: docker with the compose plugin ("docker compose"), or legacy docker-compose.
Compose file: compose.yaml, compose.yml, docker-compose.yaml or docker-compose.yml.
EOF
}

while [[ $# -gt 0 ]]; do
  if solen_parse_common_flag "$1"; then
    shift
    continue
  fi
  case "$1" in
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

if [[ $# -lt 1 ]]; then
  solen_err "missing target directory"
  usage
  exit 1
fi

TARGET_DIR="$1"

# Dependencies and env checks
if ! command -v docker > /dev/null 2>&1; then
  solen_err "docker not found"
  [[ $SOLEN_FLAG_JSON -eq 1 ]] && solen_json_record error "docker not found" "" "\"code\":2"
  exit 2
fi
# Prefer the Compose v2 plugin; docker-compose v1 is end-of-life
if docker compose version > /dev/null 2>&1; then
  COMPOSE=(docker compose)
elif command -v docker-compose > /dev/null 2>&1; then
  COMPOSE=(docker-compose)
else
  solen_err "docker compose not found (install the docker-compose-plugin package)"
  [[ $SOLEN_FLAG_JSON -eq 1 ]] && solen_json_record error "docker compose not found" "" "\"code\":2"
  exit 2
fi
if [[ ! -d "$TARGET_DIR" ]]; then
  solen_err "target directory not found: $TARGET_DIR"
  [[ $SOLEN_FLAG_JSON -eq 1 ]] && solen_json_record error "target directory not found" "" "\"code\":1"
  exit 1
fi
# Absolute path: the commands below cd into the directory, so a relative
# -f path would point at the wrong place afterwards
TARGET_DIR="$(cd "$TARGET_DIR" && pwd)"

COMPOSE_FILE=""
for cand in compose.yaml compose.yml docker-compose.yaml docker-compose.yml; do
  if [[ -f "${TARGET_DIR}/${cand}" ]]; then
    COMPOSE_FILE="${TARGET_DIR}/${cand}"
    break
  fi
done
if [[ -z "$COMPOSE_FILE" ]]; then
  solen_err "compose file not found in: $TARGET_DIR"
  [[ $SOLEN_FLAG_JSON -eq 1 ]] && solen_json_record error "compose file not found" "" "\"code\":1"
  exit 1
fi
compose_q="${COMPOSE[*]}"

# Policy: service restart requires allow for 'docker'
if ! solen_policy_allows_service_restart "docker"; then
  if [[ ${SOLEN_FLAG_DRYRUN:-0} -eq 1 || ${SOLEN_FLAG_YES:-0} -eq 0 ]]; then
    policy_denied_docker=1
  else
    local_msg="policy denies restarting docker services"
    solen_warn "$local_msg"
    if [[ $SOLEN_FLAG_JSON -eq 1 ]]; then
      solen_json_record error "$local_msg" "${compose_q} pull"$'\n'"${compose_q} up -d" "\"code\":4"
    fi
    exit 4
  fi
fi

# Build actions list
actions=$(
  cat << ACTIONS
cd "$TARGET_DIR"
${compose_q} -f "$COMPOSE_FILE" pull
${compose_q} -f "$COMPOSE_FILE" up -d
ACTIONS
)

if [[ $SOLEN_FLAG_DRYRUN -eq 1 ]]; then
  if [[ ${policy_denied_docker:-0} -eq 1 ]]; then
    solen_warn "policy would refuse docker restart (dry-run)"
    echo "would change 0 items"
  else
    solen_info "[dry-run] Would execute:"
    echo "would change 2 items"
  fi
  printf '%s\n' "$actions"
  if [[ $SOLEN_FLAG_JSON -eq 1 ]]; then
    if [[ ${policy_denied_docker:-0} -eq 1 ]]; then
      solen_json_record warn "policy would refuse docker restart (dry-run)" "$actions" "\"would_change\":0"
    else
      solen_json_record ok "would update compose app at $TARGET_DIR" "$actions" "\"would_change\":2"
    fi
  fi
  exit 0
fi

solen_info "pulling latest images"
set +e
(
  cd "$TARGET_DIR" && "${COMPOSE[@]}" -f "$COMPOSE_FILE" pull
)
rc_pull=$?
set -e

if [[ $rc_pull -ne 0 ]]; then
  solen_err "image pull failed"
  [[ $SOLEN_FLAG_JSON -eq 1 ]] && solen_json_record error "image pull failed" "$actions" "\"code\":10"
  exit 10
fi

solen_info "restarting stack"
set +e
(
  cd "$TARGET_DIR" && "${COMPOSE[@]}" -f "$COMPOSE_FILE" up -d
)
rc_up=$?
set -e

if [[ $rc_up -ne 0 ]]; then
  solen_err "stack restart failed"
  [[ $SOLEN_FLAG_JSON -eq 1 ]] && solen_json_record error "stack restart failed" "$actions" "\"code\":10"
  exit 10
fi

solen_ok "compose app updated"
if [[ $SOLEN_FLAG_JSON -eq 1 ]]; then
  solen_json_record ok "compose app updated at $TARGET_DIR" "$actions" "\"changed\":2"
fi
exit 0

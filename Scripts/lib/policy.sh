#!/usr/bin/env bash
# Minimal policy helpers for SOLEN
# Looks for a YAML policy file and answers allow/deny queries.
#
# Policy resolution precedence (first found wins):
#   1) $SOLEN_POLICY (set to /dev/null to disable policy)
#   2) $HOME/.serverutils/policy.yaml
#   3) /etc/solen/policy.yaml
#
# Behavior:
# - If no policy file is present, all checks allow by default (return 0).
# - If a list exists under allow.* for a given check, membership is required.
# - deny.* lists override and force a deny when matched.

__SOLEN_POLICY_LOADED=0
__SOLEN_POLICY_FILE=""
declare -a _SOLEN_ALLOW_TOKENS
declare -a _SOLEN_ALLOW_SERV_RESTART
declare -a _SOLEN_ALLOW_PATHS_PRUNE
declare -a _SOLEN_DENY_SERV_RESTART
declare -a _SOLEN_DENY_PATHS_PRUNE

solen__policy_path() {
  local p=""
  if [[ -n "${SOLEN_POLICY:-}" ]]; then
    [[ "${SOLEN_POLICY}" == "/dev/null" ]] && echo "" && return 0
    [[ -r "${SOLEN_POLICY}" ]] && echo "${SOLEN_POLICY}" && return 0
  fi
  if [[ -r "${HOME}/.serverutils/policy.yaml" ]]; then
    echo "${HOME}/.serverutils/policy.yaml"
    return 0
  fi
  if [[ -r "/etc/solen/policy.yaml" ]]; then
    echo "/etc/solen/policy.yaml"
    return 0
  fi
  echo ""
}

solen__arr_contains() { # arrname value
  local __arr_name="$1"
  shift
  local needle="$1"
  shift || true
  local v
  # iterate using indirect expansion
  local -n __arr_ref="${__arr_name}"
  for v in "${__arr_ref[@]}"; do
    [[ "$v" == "$needle" ]] && return 0
  done
  return 1
}

solen__path_has_prefix() { # haystack_path candidate_prefix
  local path="$1"
  local pref="$2"
  [[ -z "$path" || -z "$pref" ]] && return 1
  case "$path" in
    "$pref" | "$pref"/*) return 0 ;;
  esac
  return 1
}

solen__policy_add() { # mode sub key value -> append to the matching list
  local mode="$1" sub="$2" key="$3" val="$4"
  [[ -z "$val" ]] && return 0
  case "${mode}:${sub}:${key}" in
    allow::tokens) _SOLEN_ALLOW_TOKENS+=("$val") ;;
    allow:services:restart) _SOLEN_ALLOW_SERV_RESTART+=("$val") ;;
    deny:services:restart) _SOLEN_DENY_SERV_RESTART+=("$val") ;;
    allow:paths:prune) _SOLEN_ALLOW_PATHS_PRUNE+=("$val") ;;
    deny:paths:prune) _SOLEN_DENY_PATHS_PRUNE+=("$val") ;;
  esac
}

solen__policy_unquote() { # strip surrounding quotes, or a trailing " # comment"
  local v="$1"
  v="${v#"${v%%[![:space:]]*}"}"
  case "$v" in
    \"*) v="${v#\"}" && v="${v%%\"*}" ;;
    \'*) v="${v#\'}" && v="${v%%\'*}" ;;
    *)
      v="${v%%[[:space:]]#*}"
      v="${v%"${v##*[![:space:]]}"}"
      ;;
  esac
  printf '%s' "$v"
}

# Fallback YAML reader (no yq): a line-by-line state machine for the policy
# shape only. Every line is processed exactly once; a list ends at the next
# key, so a section that follows a multi-line list is not skipped.
solen__policy_load_awk() {
  local f="$1"
  local mode="" sub="" key="" line indent body k rest item
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line//$'\t'/  }"
    line="${line%$'\r'}"
    body="${line#"${line%%[![:space:]]*}"}"
    [[ -z "$body" || "$body" == \#* ]] && continue
    indent=$((${#line} - ${#body}))
    # list item under the current key
    if [[ "$body" == "- "* || "$body" == "-" ]]; then
      [[ -n "$key" ]] && solen__policy_add "$mode" "$sub" "$key" "$(solen__policy_unquote "${body#-}")"
      continue
    fi
    [[ "$body" == *:* ]] || continue
    k="${body%%:*}"
    rest="${body#*:}"
    if [[ $indent -eq 0 ]]; then
      mode=""
      sub=""
      key=""
      [[ "$k" == allow || "$k" == deny ]] && mode="$k"
      continue
    fi
    [[ -n "$mode" ]] || continue
    case "$k" in
      services | paths)
        sub="$k"
        key=""
        ;;
      tokens)
        sub=""
        key="tokens"
        ;;
      restart | prune | enable) key="$k" ;;
      *) key="" ;;
    esac
    # inline list: key: ["a", "b"]
    if [[ -n "$key" && "$rest" == *\[*\]* ]]; then
      rest="${rest#*[}"
      rest="${rest%]*}"
      local IFS=,
      for item in $rest; do
        solen__policy_add "$mode" "$sub" "$key" "$(solen__policy_unquote "$item")"
      done
      unset IFS
      key=""
    fi
  done < "$f"
}

solen__policy_load() {
  [[ $__SOLEN_POLICY_LOADED -eq 1 ]] && return 0
  __SOLEN_POLICY_FILE="$(solen__policy_path)"
  if [[ -z "$__SOLEN_POLICY_FILE" || ! -r "$__SOLEN_POLICY_FILE" ]]; then
    __SOLEN_POLICY_LOADED=1
    return 0
  fi
  # Clear arrays
  _SOLEN_ALLOW_TOKENS=()
  _SOLEN_ALLOW_SERV_RESTART=()
  _SOLEN_ALLOW_PATHS_PRUNE=()
  _SOLEN_DENY_SERV_RESTART=()
  _SOLEN_DENY_PATHS_PRUNE=()
  if command -v yq > /dev/null 2>&1; then
    # allow tokens
    while IFS= read -r t; do [[ -n "$t" && "$t" != "null" ]] && _SOLEN_ALLOW_TOKENS+=("$t"); done < <(yq -r '.allow.tokens[]? // empty' "$__SOLEN_POLICY_FILE" 2> /dev/null)
    # services.restart allow/deny
    while IFS= read -r s; do [[ -n "$s" && "$s" != "null" ]] && _SOLEN_ALLOW_SERV_RESTART+=("$s"); done < <(yq -r '.allow.services.restart[]? // empty' "$__SOLEN_POLICY_FILE" 2> /dev/null)
    while IFS= read -r s; do [[ -n "$s" && "$s" != "null" ]] && _SOLEN_DENY_SERV_RESTART+=("$s"); done < <(yq -r '.deny.services.restart[]? // empty' "$__SOLEN_POLICY_FILE" 2> /dev/null)
    # paths.prune allow/deny
    while IFS= read -r p; do [[ -n "$p" && "$p" != "null" ]] && _SOLEN_ALLOW_PATHS_PRUNE+=("$p"); done < <(yq -r '.allow.paths.prune[]? // empty' "$__SOLEN_POLICY_FILE" 2> /dev/null)
    while IFS= read -r p; do [[ -n "$p" && "$p" != "null" ]] && _SOLEN_DENY_PATHS_PRUNE+=("$p"); done < <(yq -r '.deny.paths.prune[]? // empty' "$__SOLEN_POLICY_FILE" 2> /dev/null)
  else
    solen__policy_load_awk "$__SOLEN_POLICY_FILE"
  fi
  __SOLEN_POLICY_LOADED=1
}

solen_policy_allows_token() { # token
  local token="$1"
  solen__policy_load
  # No policy => allow
  if [[ -z "$__SOLEN_POLICY_FILE" ]]; then return 0; fi
  # If allow list is empty or missing, allow
  local count=${#_SOLEN_ALLOW_TOKENS[@]}
  if ((count == 0)); then return 0; fi
  solen__arr_contains _SOLEN_ALLOW_TOKENS "$token"
}

solen_policy_allows_service_restart() { # service
  local svc="$1"
  solen__policy_load
  if [[ -z "$__SOLEN_POLICY_FILE" ]]; then return 0; fi
  # deny overrides
  if solen__arr_contains _SOLEN_DENY_SERV_RESTART "$svc"; then return 1; fi
  local count=${#_SOLEN_ALLOW_SERV_RESTART[@]}
  if ((count == 0)); then return 0; fi
  solen__arr_contains _SOLEN_ALLOW_SERV_RESTART "$svc"
}

solen_policy_allows_prune_path() { # path
  local path="$1"
  solen__policy_load
  if [[ -z "$__SOLEN_POLICY_FILE" ]]; then return 0; fi
  # deny overrides
  local p
  for p in "${_SOLEN_DENY_PATHS_PRUNE[@]}"; do
    if solen__path_has_prefix "$path" "$p"; then return 1; fi
  done
  local count=${#_SOLEN_ALLOW_PATHS_PRUNE[@]}
  if ((count == 0)); then return 0; fi
  for p in "${_SOLEN_ALLOW_PATHS_PRUNE[@]}"; do
    if solen__path_has_prefix "$path" "$p"; then return 0; fi
  done
  return 1
}

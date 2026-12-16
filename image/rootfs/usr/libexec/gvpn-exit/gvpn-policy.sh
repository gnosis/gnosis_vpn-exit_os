#!/usr/bin/env bash
# Loads the enabled block policies (policy.sh) into the GVPN_POLICY chain and
# refreshes the IP lists they name (`gvpn-policy.sh apply|refresh [NAME]`).
#
#   apply         fill every set from local data (no network), then replace
#                 GVPN_POLICY and the policy chains in one iptables-restore
#                 --noflush transaction. Used at boot, before the VPN server,
#                 and by gvpn-exit-policy after every change.
#   refresh       fetch the feeds of every enabled IP-list policy, refresh its
#                 cache and swap it into its set. Never touches the chains.
#   refresh NAME  the same for one policy; exits 1 when its fetch fails.
#
# apply runs under /run/gvpn-exit/policy.lock, which gvpn-exit-policy takes for
# every change. refresh downloads without it and takes it only to swap.
#
# Fail open, per policy: a policy that does not parse, has no file or that the
# firewall refuses is reported and skipped; the others still load. When the
# whole transaction is refused (a kernel without xt_string, for example), each
# policy is loaded on its own. A feed that fails keeps the last good list.
# apply exits 1 when an enabled policy is not loaded, which its unit counts as
# success: the policy fails open and gvpn-exit-status reports it. It exits 2
# when the firewall refuses even an empty GVPN_POLICY.
set -euo pipefail

SCRIPT_DIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
# shellcheck source=policy.sh
source "${SCRIPT_DIR}/policy.sh"
# parse_feed and covered_addresses: the feed parser and coverage count the
# baseline blocklist uses, so a policy list meets the same bar.
# shellcheck source=gvpn-blocklist-update.sh
source "${SCRIPT_DIR}/gvpn-blocklist-update.sh"

CACHE_DIR="${GVPN_BLOCKLIST_CACHE_DIR}"
POLICY_METRIC_FILE="${GVPN_BLOCKLIST_TEXTFILE_DIR}/gvpn-policy.prom"
POLICY_LOCK="${GVPN_RUN_DIR}/policy.lock"
STAGING="gvpn-pstage-$$"
WORK=""

policy_cleanup() {
  [[ -n "${WORK}" ]] && rm -rf "${WORK}"
  ipset destroy "${STAGING}" 2>/dev/null || true
}
# Replaces the trap of the sourced blocklist script, whose staging set is not
# ours.
trap policy_cleanup EXIT

cache_file() {
  echo "${CACHE_DIR}/policy-$1.cidr"
}

# ensure_set NAME TYPE...: create the set NAME unless it exists. The kernel
# refuses `create -exist` for a set that exists with other parameters, such as
# a maxelem the policy changed; the swap brings the new parameters in.
ensure_set() {
  local name="$1"
  shift
  ipset list -n "${name}" > /dev/null 2>&1 || ipset create "${name}" "$@" -exist
}

# swap_set LIVE TYPE ENTRIES_FILE: build a staging set of TYPE ("hash:net
# family inet maxelem N" or "bitmap:port range 0-65535") from the entries and
# swap it into LIVE atomically.
swap_set() {
  local live="$1" type="$2" entries="$3" restore
  local -a type_args
  read -r -a type_args <<< "${type}"
  ipset destroy "${STAGING}" 2>/dev/null || true
  restore="${WORK}/ipset.restore"
  {
    echo "create ${STAGING} ${type}"
    sed "s|^|add ${STAGING} |" "${entries}"
  } > "${restore}"
  ipset restore -exist < "${restore}" || return 1
  ensure_set "${live}" "${type_args[@]}" || return 1
  ipset swap "${STAGING}" "${live}" || return 1
  ipset destroy "${STAGING}" 2>/dev/null || true
}

# load_port_set SET SPEC: a bitmap:port set holding the ports of SPEC.
load_port_set() {
  local set="$1" spec="$2" entries
  entries="${WORK}/ports"
  tr ',' '\n' <<< "${spec}" | tr ':' '-' > "${entries}"
  swap_set "${set}" "bitmap:port range 0-65535" "${entries}"
}

# list_ok FILE: the list holds P_MIN_ENTRIES..P_MAX_ENTRIES entries and covers
# at most P_MAX_COVERAGE_PCT of IPv4.
list_ok() {
  local file="$1" count covered
  count="$(wc -l < "${file}")"
  if (( count < P_MIN_ENTRIES || count > P_MAX_ENTRIES )); then
    echo "${count} entries, outside ${P_MIN_ENTRIES}-${P_MAX_ENTRIES}"
    return 1
  fi
  covered="$(covered_addresses "${file}")"
  if (( covered > P_MAX_COVERAGE_PCT * 42949673 )); then
    echo "covers more than ${P_MAX_COVERAGE_PCT}% of IPv4"
    return 1
  fi
}

list_set_type() {
  echo "hash:net family inet maxelem ${P_MAX_ENTRIES}"
}

# load_list_from_cache NAME: the IP-list set from its cache. The set always
# exists afterwards, so the rules that name it load even without data.
load_list_from_cache() {
  local name="$1" set cache why
  local -a type_args
  set="$(policy_set "${name}")"
  cache="$(cache_file "${name}")"
  read -r -a type_args <<< "$(list_set_type)"
  ensure_set "${set}" "${type_args[@]}" || return 1
  if [[ ! -s "${cache}" ]]; then
    echo "${name}: no list data yet; the set stays empty until a refresh"
    return 0
  fi
  if ! why="$(list_ok "${cache}")"; then
    echo "${name}: cache ${why}; keeping the set as it is"
    return 0
  fi
  swap_set "${set}" "$(list_set_type)" "${cache}" || echo "${name}: the cache failed ipset validation; keeping the set as it is"
}

# prepare_sets NAME: every set NAME's rules name, filled from local data.
# PREPARED_SETS lists them afterwards.
prepare_sets() {
  local name="$1" set
  set="$(policy_set "${name}")"
  PREPARED_SETS=""
  if (( ${#P_FEEDS[@]} > 0 )); then
    load_list_from_cache "${name}" || return 1
    PREPARED_SETS+=" ${set}"
  fi
  if [[ -n "${P_BLOCK_TCP}${P_ALLOW_TCP}" ]]; then
    load_port_set "${set}-tcp" "${P_BLOCK_TCP}${P_ALLOW_TCP}" || return 1
    PREPARED_SETS+=" ${set}-tcp"
  fi
  if [[ -n "${P_BLOCK_UDP}${P_ALLOW_UDP}" ]]; then
    load_port_set "${set}-udp" "${P_BLOCK_UDP}${P_ALLOW_UDP}" || return 1
    PREPARED_SETS+=" ${set}-udp"
  fi
  return 0
}

restore() {
  iptables-restore --noflush
}

write_metrics() {
  local name file failed tmp="${POLICY_METRIC_FILE}.tmp"
  local -a loaded=()
  mapfile -t loaded < <(iptables -S GVPN_POLICY 2>/dev/null | loaded_policies || true)
  {
    mkdir -p "${GVPN_BLOCKLIST_TEXTFILE_DIR}" &&
    {
      echo '# HELP gvpn_policy_loaded Whether an enabled block policy is loaded (1) or not (0).'
      echo '# TYPE gvpn_policy_loaded gauge'
      while IFS= read -r name; do
        [[ " ${loaded[*]} " == *" ${name} "* ]] && echo "gvpn_policy_loaded{policy=\"${name}\"} 1" \
          || echo "gvpn_policy_loaded{policy=\"${name}\"} 0"
      done < <(enabled_policies)
      echo '# HELP gvpn_policy_fetch_failed Whether the last feed fetch of an IP-list policy failed (1) or not (0).'
      echo '# TYPE gvpn_policy_fetch_failed gauge'
      while IFS= read -r name; do
        file="$(policy_file "${name}")" && parse_policy "${file}" 2>/dev/null || continue
        (( ${#P_FEEDS[@]} > 0 )) || continue
        failed=0
        [[ -e "$(cache_file "${name}").failed" ]] && failed=1
        echo "gvpn_policy_fetch_failed{policy=\"${name}\"} ${failed}"
      done < <(enabled_policies)
    } > "${tmp}" && mv "${tmp}" "${POLICY_METRIC_FILE}"
  } || { rm -f "${tmp}"; echo "WARN cannot write ${POLICY_METRIC_FILE}"; }
}

cmd_apply() {
  local name file rc=0 stale="" chain set in_use=" " keep=" " loaded
  local -a valid=()
  local -A sets_of=()
  WORK="$(mktemp -d)"
  while IFS= read -r name; do
    if ! file="$(policy_file "${name}")"; then
      echo "${name}: no such policy; skipped"
      rc=1
      continue
    fi
    # Not in a command substitution: parse_policy sets the P_* variables
    # prepare_sets reads.
    if ! parse_policy "${file}" 2> "${WORK}/err"; then
      echo "${name}: invalid; skipped ($(< "${WORK}/err"))"
      rc=1
      continue
    fi
    if ! prepare_sets "${name}"; then
      echo "${name}: cannot create its sets; skipped"
      rc=1
      continue
    fi
    valid+=("${name}")
    sets_of["${name}"]="${PREPARED_SETS}"
    in_use+="$(policy_chain "${name}") "
  done < <(enabled_policies)

  for chain in $(iptables -S 2>/dev/null | sed -n 's/^-N \(GVPN_P_[a-z0-9-]*\)$/\1/p'); do
    [[ "${in_use}" == *" ${chain} "* ]] || stale+="${chain} "
  done

  if ! render_restore "${stale}" "${valid[@]}" | restore; then
    echo "the firewall refused the policies together; loading each on its own"
    render_restore "${stale}" | restore || { echo "ERROR the firewall refused an empty GVPN_POLICY"; write_metrics; return 2; }
    for name in "${valid[@]}"; do
      if ! render_restore_one "${name}" | restore; then
        echo "${name}: the firewall refused its rules; skipped"
        rc=1
      fi
    done
  fi

  # Everything that belongs to no loaded policy goes: the chains of disabled
  # policies and of policies the fallback refused, and the sets of both and
  # the ones a policy stopped using. A chain goes before the sets it names.
  loaded=" $(iptables -S GVPN_POLICY 2>/dev/null | loaded_policies | tr '\n' ' ' || true) "
  for name in "${valid[@]}"; do
    [[ "${loaded}" == *" ${name} "* ]] || continue
    echo "${name}: loaded"
    keep+="$(policy_chain "${name}")${sets_of[${name}]} "
  done
  for chain in $(iptables -S 2>/dev/null | sed -n 's/^-N \(GVPN_P_[a-z0-9-]*\)$/\1/p'); do
    [[ "${keep}" == *" ${chain} "* ]] && continue
    iptables -F "${chain}" 2>/dev/null || true
    iptables -X "${chain}" 2>/dev/null || true
  done
  for set in $(ipset list -n 2>/dev/null | grep '^gvpn-p-' || true); do
    [[ "${keep}" == *" ${set} "* ]] || ipset destroy "${set}" 2>/dev/null || true
  done
  write_metrics
  return "${rc}"
}

# fetch_list NAME: download NAME's feeds into ${WORK}/NAME.cidr and check the
# list against the policy's bounds. Runs without the policy lock: a slow feed
# must not hold up a policy change or the boot load.
fetch_list() {
  local name="$1" all url why
  all="${WORK}/${name}.cidr"
  : > "${all}"
  for url in "${P_FEEDS[@]}"; do
    # https on every redirect too, as for the baseline blocklist.
    if ! curl -fsSL --proto =https --proto-redir =https \
      --max-time "${CURL_TIMEOUT}" --max-filesize "${MAX_FILESIZE}" \
      --retry 3 --retry-delay 5 "${url}" > "${WORK}/feed"; then
      echo "${name}: cannot fetch ${url}; keeping the last good list"
      return 1
    fi
    parse_feed < "${WORK}/feed" >> "${all}"
  done
  sort -u "${all}" -o "${all}"
  if ! why="$(list_ok "${all}")"; then
    echo "${name}: the fetched list has ${why}; keeping the last good list"
    return 1
  fi
}

# publish_list NAME: swap the fetched list into NAME's set and make it the
# cache. Runs under the policy lock.
publish_list() {
  local name="$1" cache all
  cache="$(cache_file "${name}")"
  all="${WORK}/${name}.cidr"
  mkdir -p "${CACHE_DIR}"
  if ! swap_set "$(policy_set "${name}")" "$(list_set_type)" "${all}"; then
    echo "${name}: the list failed ipset validation; keeping the last good list"
    return 1
  fi
  cp "${all}" "${cache}.tmp" && mv "${cache}.tmp" "${cache}"
  rm -f "${cache}.failed"
  echo "${name}: $(wc -l < "${cache}") entries"
}

# list_policy NAME: NAME parses and is an IP-list policy; P_* hold it.
list_policy() {
  local file
  file="$(policy_file "$1")" && parse_policy "${file}" 2>/dev/null && (( ${#P_FEEDS[@]} > 0 ))
}

cmd_refresh() {
  local only="${1:-}" name rc=0
  local -a names=() fetched=() failed=()
  WORK="$(mktemp -d)"
  if [[ -n "${only}" ]]; then
    names=("${only}")
    list_policy "${only}" || { echo "${only}: no such IP-list policy, or it is invalid"; return 1; }
  else
    mapfile -t names < <(enabled_policies)
  fi
  for name in "${names[@]}"; do
    list_policy "${name}" || continue
    if fetch_list "${name}"; then fetched+=("${name}"); else failed+=("${name}"); fi
  done

  take_lock
  mkdir -p "${CACHE_DIR}"
  for name in "${failed[@]}"; do
    touch "$(cache_file "${name}")".failed
    rc=1
  done
  for name in "${fetched[@]}"; do
    # The policy may have changed while the feeds downloaded: publish only
    # what is still an enabled IP list and still within its bounds.
    if [[ -z "${only}" && " $(enabled_policies | tr '\n' ' ') " != *" ${name} "* ]] \
      || ! list_policy "${name}" || ! list_ok "${WORK}/${name}.cidr" > /dev/null; then
      continue
    fi
    if ! publish_list "${name}"; then
      touch "$(cache_file "${name}")".failed
      rc=1
    fi
  done
  write_metrics
  # The timer fails open, like the baseline blocklist; an operator who names
  # a policy is told that it failed.
  [[ -n "${only}" ]] && return "${rc}"
  return 0
}

take_lock() {
  mkdir -p "${GVPN_RUN_DIR}"
  exec 9> "${POLICY_LOCK}"
  flock 9
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  case "${1:-}" in
    apply) take_lock; cmd_apply ;;
    refresh) shift; cmd_refresh "$@" ;;
    *) echo "usage: ${0} apply | refresh [NAME]" >&2; exit 64 ;;
  esac
fi

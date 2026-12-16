#!/usr/bin/env bash
# Block policies: the parser for policy files, the operator's choices and the
# iptables-restore text a policy compiles to. Sourced, never executed.
#
# The image ships the catalog under /usr. The operator's choices
# (policies.conf) and custom policies (custom.d/) live under /var, which every
# bootc deployment shares, so they survive upgrades and rollbacks. Because an
# older image can meet a file written for a newer one, a policy that does not
# parse is refused on its own and never takes another policy with it.
#
# A policy file is data, never sourced as shell. Every field that reaches the
# restore text is checked against a pattern that cannot leave its place in it.

# shellcheck source=lib.sh
source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/lib.sh"

GVPN_POLICY_CATALOG="${GVPN_POLICY_CATALOG:-/usr/share/gvpn-exit/policies.d}"
GVPN_POLICY_DIR="${GVPN_POLICY_DIR:-/var/lib/gvpn-exit/policies}"
# The newest policy file format this parser reads.
GVPN_POLICY_FORMAT=1

# At most 20 characters: the chain GVPN_P_<name> stays within the 28 of an
# iptables chain name, the set gvpn-p-<name>-tcp within the 31 of an ipset.
policy_name_ok() {
  [[ "$1" =~ ^[a-z0-9][a-z0-9-]{0,19}$ ]]
}

policy_chain() {
  echo "GVPN_P_$1"
}

policy_set() {
  echo "gvpn-p-$1"
}

# policy_file NAME: the file that defines NAME. A custom policy overrides the
# catalog policy of the same name.
policy_file() {
  local name="$1"
  policy_name_ok "${name}" || return 1
  if [[ -f "${GVPN_POLICY_DIR}/custom.d/${name}.policy" ]]; then
    echo "${GVPN_POLICY_DIR}/custom.d/${name}.policy"
  elif [[ -f "${GVPN_POLICY_CATALOG}/${name}.policy" ]]; then
    echo "${GVPN_POLICY_CATALOG}/${name}.policy"
  else
    return 1
  fi
}

# policy_source NAME: catalog, custom, or override (a custom file that
# replaces a catalog policy).
policy_source() {
  local name="$1" custom=0 catalog=0
  [[ -f "${GVPN_POLICY_DIR}/custom.d/${name}.policy" ]] && custom=1
  [[ -f "${GVPN_POLICY_CATALOG}/${name}.policy" ]] && catalog=1
  if (( custom && catalog )); then
    echo override
  elif (( custom )); then
    echo custom
  elif (( catalog )); then
    echo catalog
  else
    return 1
  fi
}

# ports_ok SPEC: a comma-separated list of ports and ascending ranges A:B,
# each port 1..65535 without leading zeros: ipset reads 025 as octal, port 21.
ports_ok() {
  local spec="$1" item low high
  local -a items
  [[ "${spec}" =~ ^[0-9:]+(,[0-9:]+)*$ ]] || return 1
  IFS=, read -r -a items <<< "${spec}"
  for item in "${items[@]}"; do
    [[ "${item}" =~ ^([1-9][0-9]{0,4})(:([1-9][0-9]{0,4}))?$ ]] || return 1
    low=$((10#${BASH_REMATCH[1]}))
    high=$((10#${BASH_REMATCH[3]:-${BASH_REMATCH[1]}}))
    (( low >= 1 && high <= 65535 )) || return 1
    if [[ -n "${BASH_REMATCH[2]}" ]] && (( low >= high )); then
      return 1
    fi
  done
}

# hex_pattern_ok VALUE: a double-quoted --hex-string pattern. Printable ASCII
# without quotes, backslashes or bars, and |..| blocks of hex byte pairs
# separated by single spaces. A backslash escape such as \x13 is four literal
# characters to iptables, so it is refused rather than matching nothing.
hex_pattern_ok() {
  local LC_ALL=C value="$1"
  local plain='[^"\|]' hex='\|[0-9A-Fa-f]{2}( [0-9A-Fa-f]{2})*\|'
  local re="^\"(${plain}|${hex})+\"\$"
  [[ "${value}" =~ ^[[:print:]]+$ && "${value}" =~ ${re} ]]
}

# parse_policy FILE
# Read FILE into the P_* variables. On the first error, print FILE:LINE and
# what is wrong to stderr and return 1.
# shellcheck disable=SC2034 # the P_* variables are read by the scripts that source this file
parse_policy() {
  local file="$1" line directive rest proto value n=0
  P_FORMAT=""
  P_DESCRIPTION=""
  P_DEFAULT=off
  P_DEPRECATED=""
  P_FEEDS=()
  P_MIN_ENTRIES=1
  P_MAX_ENTRIES=65536
  P_MAX_COVERAGE_PCT=25
  P_BLOCK_TCP=""
  P_BLOCK_UDP=""
  P_ALLOW_TCP=""
  P_ALLOW_UDP=""
  P_HEX=()
  [[ -r "${file}" ]] || { echo "${file}: cannot read" >&2; return 1; }
  while IFS= read -r line || [[ -n "${line}" ]]; do
    n=$((n + 1))
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [[ -z "${line}" || "${line}" == \#* ]] && continue
    directive="${line%%[[:space:]]*}"
    rest="${line#"${directive}"}"
    rest="${rest#"${rest%%[![:space:]]*}"}"
    case "${directive}" in
      format)
        [[ "${rest}" == "${GVPN_POLICY_FORMAT}" ]] \
          || { echo "${file}:${n}: unsupported format ${rest}, this image reads format ${GVPN_POLICY_FORMAT}" >&2; return 1; }
        P_FORMAT="${rest}" ;;
      description)
        [[ "${rest}" =~ ^[[:print:]]*$ ]] || { echo "${file}:${n}: description is not printable" >&2; return 1; }
        P_DESCRIPTION="${rest}" ;;
      default)
        [[ "${rest}" == on || "${rest}" == off ]] || { echo "${file}:${n}: default is on or off" >&2; return 1; }
        P_DEFAULT="${rest}" ;;
      deprecated)
        policy_name_ok "${rest}" || { echo "${file}:${n}: deprecated names no valid policy" >&2; return 1; }
        P_DEPRECATED="${rest}" ;;
      feed)
        https_url_ok "${rest}" || { echo "${file}:${n}: a feed is one https URL" >&2; return 1; }
        P_FEEDS+=("${rest}") ;;
      min-entries|max-entries)
        [[ "${rest}" =~ ^[1-9][0-9]{0,6}$ ]] || { echo "${file}:${n}: ${directive} is a number from 1" >&2; return 1; }
        if [[ "${directive}" == min-entries ]]; then P_MIN_ENTRIES="${rest}"; else P_MAX_ENTRIES="${rest}"; fi ;;
      max-coverage-pct)
        [[ "${rest}" =~ ^([1-9][0-9]?|100)$ ]] || { echo "${file}:${n}: max-coverage-pct is 1 to 100" >&2; return 1; }
        P_MAX_COVERAGE_PCT="${rest}" ;;
      block-ports|allow-ports-only)
        proto="${rest%%[[:space:]]*}"
        value="${rest#"${proto}"}"
        value="${value#"${value%%[![:space:]]*}"}"
        [[ "${proto}" == tcp || "${proto}" == udp ]] || { echo "${file}:${n}: ${directive} takes tcp or udp" >&2; return 1; }
        ports_ok "${value}" || { echo "${file}:${n}: '${value}' is not a list of ports 1-65535 and ascending ranges A:B" >&2; return 1; }
        case "${directive}:${proto}" in
          block-ports:tcp) P_BLOCK_TCP="${P_BLOCK_TCP:+${P_BLOCK_TCP},}${value}" ;;
          block-ports:udp) P_BLOCK_UDP="${P_BLOCK_UDP:+${P_BLOCK_UDP},}${value}" ;;
          allow-ports-only:tcp) P_ALLOW_TCP="${P_ALLOW_TCP:+${P_ALLOW_TCP},}${value}" ;;
          allow-ports-only:udp) P_ALLOW_UDP="${P_ALLOW_UDP:+${P_ALLOW_UDP},}${value}" ;;
        esac ;;
      match-hex)
        proto="${rest%%[[:space:]]*}"
        value="${rest#"${proto}"}"
        value="${value#"${value%%[![:space:]]*}"}"
        [[ "${proto}" == tcp || "${proto}" == udp ]] || { echo "${file}:${n}: match-hex takes tcp or udp" >&2; return 1; }
        hex_pattern_ok "${value}" || { echo "${file}:${n}: ${value} is not a quoted pattern of text and |hex bytes|" >&2; return 1; }
        value="${value#\"}"
        P_HEX+=("${proto} ${value%\"}") ;;
      *)
        echo "${file}:${n}: unknown directive '${directive}'" >&2
        return 1 ;;
    esac
  done < "${file}"
  [[ -n "${P_FORMAT}" ]] || { echo "${file}: no format line" >&2; return 1; }
  if (( P_MIN_ENTRIES > P_MAX_ENTRIES )); then
    echo "${file}: min-entries ${P_MIN_ENTRIES} is more than max-entries ${P_MAX_ENTRIES}" >&2
    return 1
  fi
  if [[ -n "${P_BLOCK_TCP}" && -n "${P_ALLOW_TCP}" ]] || [[ -n "${P_BLOCK_UDP}" && -n "${P_ALLOW_UDP}" ]]; then
    echo "${file}: a protocol is either blocked by port or allowed by port, not both" >&2
    return 1
  fi
  if [[ -z "${P_DEPRECATED}" ]] && (( ${#P_FEEDS[@]} == 0 && ${#P_HEX[@]} == 0 )) \
    && [[ -z "${P_BLOCK_TCP}${P_BLOCK_UDP}${P_ALLOW_TCP}${P_ALLOW_UDP}" ]]; then
    echo "${file}: no rule (feed, block-ports, allow-ports-only or match-hex)" >&2
    return 1
  fi
}

# render_policy_rules NAME: the -A lines of NAME's chain, from the P_*
# variables parse_policy set. TCP is answered with a reset so applications
# fail fast; everything else is dropped, because an ICMP answer to every
# blocked UDP packet would come back through the tunnel and spend the client's
# bandwidth. A chain only rejects or drops, so no policy can let a packet skip
# the policies after it.
render_policy_rules() {
  local name="$1" chain set entry proto pattern
  chain="$(policy_chain "${name}")"
  set="$(policy_set "${name}")"
  if (( ${#P_FEEDS[@]} > 0 )); then
    echo "-A ${chain} -p tcp -m set --match-set ${set} dst -j REJECT --reject-with tcp-reset"
    echo "-A ${chain} -m set --match-set ${set} dst -j DROP"
  fi
  [[ -n "${P_BLOCK_TCP}" ]] && echo "-A ${chain} -p tcp -m set --match-set ${set}-tcp dst -j REJECT --reject-with tcp-reset"
  [[ -n "${P_BLOCK_UDP}" ]] && echo "-A ${chain} -p udp -m set --match-set ${set}-udp dst -j DROP"
  [[ -n "${P_ALLOW_TCP}" ]] && echo "-A ${chain} -p tcp -m set ! --match-set ${set}-tcp dst -j REJECT --reject-with tcp-reset"
  [[ -n "${P_ALLOW_UDP}" ]] && echo "-A ${chain} -p udp -m set ! --match-set ${set}-udp dst -j DROP"
  for entry in "${P_HEX[@]}"; do
    proto="${entry%% *}"
    pattern="${entry#* }"
    if [[ "${proto}" == tcp ]]; then
      # Only the first packets of a connection, counted in packets: conntrack
      # counts a packet before FORWARD sees it, so a byte limit would let one
      # large first packet past.
      echo "-A ${chain} -p tcp -m connbytes --connbytes 0:8 --connbytes-dir original --connbytes-mode packets -m string --algo kmp --hex-string \"${pattern}\" -j REJECT --reject-with tcp-reset"
    else
      # No connbytes on UDP: a client that retries a dropped query on the same
      # flow would pass once the counter is past the window. The payload offset
      # bounds the search instead (20 bytes IPv4 + 8 bytes UDP header).
      echo "-A ${chain} -p udp -m string --algo kmp --from 28 --to 160 --hex-string \"${pattern}\" -j DROP"
    fi
  done
  return 0
}

# policy_rules NAME: the declaration of NAME's chain, its jump from
# GVPN_POLICY and its rules.
policy_rules() {
  local name="$1" file chain
  file="$(policy_file "${name}")" || return 1
  parse_policy "${file}" || return 1
  chain="$(policy_chain "${name}")"
  echo ":${chain} - [0:0]"
  echo "-A GVPN_POLICY -m comment --comment gvpn-policy:${name} -j ${chain}"
  render_policy_rules "${name}"
}

# render_restore STALE NAME...
# One iptables-restore --noflush transaction that empties GVPN_POLICY, empties
# the chains in STALE (a space-separated list of chains no enabled policy
# uses any more) and loads every NAME. Declaring a chain flushes it.
render_restore() {
  local stale="$1" chain name lines
  shift
  echo '*filter'
  echo ':GVPN_POLICY - [0:0]'
  for chain in ${stale}; do
    echo ":${chain} - [0:0]"
  done
  for name in "$@"; do
    lines="$(policy_rules "${name}")" || return 1
    echo "${lines}"
  done
  echo COMMIT
}

# render_restore_one NAME: a transaction that adds NAME to GVPN_POLICY and
# leaves the policies already there in place.
render_restore_one() {
  local lines
  lines="$(policy_rules "$1")" || return 1
  printf '%s\n%s\n%s\n' '*filter' "${lines}" COMMIT
}

# known_policies: every name the catalog and custom.d define, once.
known_policies() {
  local file
  for file in "${GVPN_POLICY_CATALOG}"/*.policy "${GVPN_POLICY_DIR}/custom.d"/*.policy; do
    [[ -f "${file}" ]] || continue
    file="${file##*/}"
    echo "${file%.policy}"
  done | sort -u
}

# policy_target NAME: the policy NAME stands for. A deprecated policy stands
# for its replacement; every other name, also one without a file, for itself.
# An unparseable custom override falls back to the catalog file, whose alias
# this image can still read.
policy_target() {
  local name="$1" file catalog
  if ! file="$(policy_file "${name}")"; then
    echo "${name}"
    return 0
  fi
  if ! parse_policy "${file}" 2>/dev/null; then
    catalog="${GVPN_POLICY_CATALOG}/${name}.policy"
    if [[ "${file}" == "${catalog}" ]] || ! parse_policy "${catalog}" 2>/dev/null; then
      echo "${name}"
      return 0
    fi
  fi
  if [[ -n "${P_DEPRECATED}" ]]; then
    echo "${P_DEPRECATED}"
  else
    echo "${name}"
  fi
}

# enabled_policies: the policies that are on, in order. A policy whose
# default is on starts enabled; then each enable or disable line of
# policies.conf applies in turn, so the operator's last word per policy
# wins. Each line is read as the policy its name stands for, so `disable smtp`
# also undoes an earlier `enable` of a deprecated name of smtp. A name with no
# file stays in the list, so the caller can report it.
enabled_policies() {
  local name verb rest file catalog conf="${GVPN_POLICY_DIR}/policies.conf" kept
  local -a enabled=()
  while IFS= read -r name; do
    file="$(policy_file "${name}")" || continue
    if ! parse_policy "${file}" 2>/dev/null; then
      # A custom override this image cannot parse (for example one written for
      # a newer format) must not hide the catalog policy's default.
      catalog="${GVPN_POLICY_CATALOG}/${name}.policy"
      [[ "${file}" != "${catalog}" ]] || continue
      parse_policy "${catalog}" 2>/dev/null || continue
    fi
    [[ "${P_DEFAULT}" == on ]] || continue
    name="${P_DEPRECATED:-${name}}"
    [[ " ${enabled[*]} " == *" ${name} "* ]] || enabled+=("${name}")
  done < <(known_policies)
  if [[ -f "${conf}" ]]; then
    while read -r verb name rest || [[ -n "${verb}" ]]; do
      [[ -z "${verb}" || "${verb}" == \#* ]] && continue
      if [[ ( "${verb}" != enable && "${verb}" != disable ) || -n "${rest}" ]] \
        || ! policy_name_ok "${name:-}"; then
        continue
      fi
      name="$(policy_target "${name}")"
      kept=()
      for file in "${enabled[@]}"; do
        [[ "${file}" == "${name}" ]] || kept+=("${file}")
      done
      enabled=("${kept[@]}")
      [[ "${verb}" == enable ]] && enabled+=("${name}")
    done < "${conf}"
  fi
  (( ${#enabled[@]} == 0 )) || printf '%s\n' "${enabled[@]}"
}

# loaded_policies < `iptables -S GVPN_POLICY`: the policies GVPN_POLICY jumps
# to, in order. iptables-nft prints the comment with quotes, legacy without.
loaded_policies() {
  sed -n 's/^-A GVPN_POLICY .*--comment "\{0,1\}gvpn-policy:\([a-z0-9-]*\)"\{0,1\} .*/\1/p'
}

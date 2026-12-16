#!/usr/bin/env bats
# policy.sh: the strict parser for block policy files, the operator's choices
# in policies.conf and the iptables-restore text a policy compiles to. A
# policy file is data written by an operator; it must never reach the restore
# input as anything but the fields the parser allows.

load helpers

setup() {
  setup_sandbox
  POLICY_LIB="${LIBEXEC}/policy.sh"
  CUSTOM="${GVPN_POLICY_DIR}/custom.d"
  mkdir -p "${CUSTOM}"
  # Tests add their own choices after this line, so only what they enable is
  # on; the catalog test covers the default-on policy.
  echo 'disable tor-default-exit' > "${GVPN_POLICY_DIR}/policies.conf"
}

teardown() {
  teardown_sandbox
}

# custom NAME LINE...: write a custom policy file.
custom() {
  local name="$1"
  shift
  printf '%s\n' "$@" > "${CUSTOM}/${name}.policy"
}

lib() {
  in_script "${POLICY_LIB}" "$@"
}

# parse_ok LINE...: the lines form a valid policy.
parse_ok() {
  custom probe "$@"
  lib parse_policy "${CUSTOM}/probe.policy"
}

# render NAME: the rules NAME compiles to.
render() {
  bash -c 'source "$1"; parse_policy "$(policy_file "$2")" && render_policy_rules "$2"' _ "${POLICY_LIB}" "$1"
}

@test "every catalog policy parses and only tor-default-exit is on by default" {
  local file count=0 expected
  for file in "${GVPN_POLICY_CATALOG}"/*.policy; do
    run bash -c 'source "$1"; parse_policy "$2" && echo "${P_DEFAULT}"' _ "${POLICY_LIB}" "${file}"
    [ "${status}" -eq 0 ] || { echo "${file}: ${output}"; false; }
    expected=off
    [ "$(basename "${file}")" != tor-default-exit.policy ] || expected=on
    [ "${output}" = "${expected}" ] || { echo "${file} is ${output} by default"; false; }
    count=$((count + 1))
  done
  [ "${count}" -eq 6 ]
}

# Tor's default ExitPolicy rejects these ports; Tor carries TCP only.
@test "tor-default-exit blocks the ports of the Tor default exit policy over TCP only" {
  run bash -c 'source "$1"; parse_policy "$(policy_file tor-default-exit)" && echo "${P_BLOCK_TCP}|${P_BLOCK_UDP}|${P_ALLOW_TCP}${P_ALLOW_UDP}"' _ "${POLICY_LIB}"
  [ "${status}" -eq 0 ]
  [ "${output}" = '25,119,135:139,445,563,1214,4661:4666,6346:6429,6699,6881:6999||' ]
}

@test "windows-shares blocks RPC and SMB over TCP and NetBIOS over UDP" {
  run bash -c 'source "$1"; parse_policy "$(policy_file windows-shares)" && echo "${P_BLOCK_TCP}|${P_BLOCK_UDP}"' _ "${POLICY_LIB}"
  [ "${status}" -eq 0 ]
  [ "${output}" = '135,139,445|137,138' ]
}

@test "a policy needs a format line and at least one rule" {
  run parse_ok 'description no format' 'block-ports tcp 25'
  [ "${status}" -ne 0 ]
  run parse_ok 'format 1' 'description nothing to block'
  [ "${status}" -ne 0 ]
  run parse_ok 'format 1' 'block-ports tcp 25'
  [ "${status}" -eq 0 ]
}

# Policy data lives in /var, shared by every deployment: an older image meets
# a file written for a newer one and must refuse that policy alone.
@test "a newer format or an unknown directive is refused with its line" {
  run parse_ok 'format 2' 'block-ports tcp 25'
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"probe.policy:1:"*"format 2"* ]]
  run parse_ok 'format 1' 'block-ports tcp 25' 'exec rm -rf /'
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"probe.policy:3:"*"unknown directive"* ]]
}

@test "feeds must be https" {
  run parse_ok 'format 1' 'feed http://example.org/list.txt'
  [ "${status}" -ne 0 ]
  run parse_ok 'format 1' 'feed https://example.org/list.txt'
  [ "${status}" -eq 0 ]
}

@test "ports are 1 to 65535 and ranges ascend" {
  # ipset reads a leading zero as octal: 025 would block port 21.
  for spec in 0 65536 '25,' '30:20' 'abc' '25 26' '-1' 025 080 '1:025' 00025; do
    run parse_ok 'format 1' "block-ports tcp ${spec}"
    [ "${status}" -ne 0 ] || { echo "accepted '${spec}'"; false; }
  done
  run parse_ok 'format 1' 'block-ports tcp 1,25,6881:6999,65535'
  [ "${status}" -eq 0 ]
  run parse_ok 'format 1' 'block-ports icmp 1'
  [ "${status}" -ne 0 ]
}

# A list can never pass bounds whose minimum exceeds the maximum, so every
# fetch would be refused.
@test "min-entries may not exceed max-entries" {
  run parse_ok 'format 1' 'feed https://example.org/l.txt' 'min-entries 500' 'max-entries 100'
  [ "${status}" -ne 0 ]
  run parse_ok 'format 1' 'feed https://example.org/l.txt' 'min-entries 70000'
  [ "${status}" -ne 0 ]
  run parse_ok 'format 1' 'feed https://example.org/l.txt' 'min-entries 100' 'max-entries 100'
  [ "${status}" -eq 0 ]
}

@test "one protocol is either blocked by port or allowed by port, not both" {
  run parse_ok 'format 1' 'block-ports tcp 25' 'allow-ports-only tcp 443'
  [ "${status}" -ne 0 ]
  run parse_ok 'format 1' 'block-ports tcp 25' 'allow-ports-only udp 443'
  [ "${status}" -eq 0 ]
}

# The pattern goes into the restore text between double quotes. A quote or a
# backslash would end it or be read as an escape; `\x13` in --string is four
# literal characters and matches no BitTorrent handshake at all.
@test "match-hex refuses quotes, backslashes and malformed hex blocks" {
  local pattern
  for pattern in '"a\"b"' '"\x13BitTorrent"' '"|13"' '"|1|"' '"|zz|"' '"a||b"' '""' 'unquoted'; do
    run parse_ok 'format 1' "match-hex tcp ${pattern}"
    [ "${status}" -ne 0 ] || { echo "accepted ${pattern}"; false; }
  done
  run parse_ok 'format 1' 'match-hex tcp "|13|BitTorrent protocol"' 'match-hex udp "|00 00 04 17|x"'
  [ "${status}" -eq 0 ]
}

@test "policy names fit the chain and set name limits" {
  run lib policy_name_ok abcdefghij0123456789
  [ "${status}" -eq 0 ]
  for name in abcdefghij0123456789x Upper -lead 'a b' 'a/b' ''; do
    run lib policy_name_ok "${name}"
    [ "${status}" -ne 0 ] || { echo "accepted '${name}'"; false; }
  done
  # iptables chain names: 28 characters; ipset names: 31.
  [ "$(lib policy_chain abcdefghij0123456789 | wc -c)" -le 29 ]
  [ "$(lib policy_set abcdefghij0123456789)-tcp" = "gvpn-p-abcdefghij0123456789-tcp" ]
  [ "$(printf '%s' "gvpn-p-abcdefghij0123456789-tcp" | wc -c)" -le 31 ]
}

@test "bittorrent matches handshakes by hex near the start of a flow, never as literal escapes" {
  run render bittorrent
  [ "${status}" -eq 0 ]
  echo "${output}"
  [[ "${output}" != *'\x'* ]]
  # TCP: the first packets of the connection only, counted in packets so one
  # large first packet cannot push the flow past the window.
  grep -qxF -- '-A GVPN_P_bittorrent -p tcp -m connbytes --connbytes 0:8 --connbytes-dir original --connbytes-mode packets -m string --algo kmp --hex-string "|13|BitTorrent protocol" -j REJECT --reject-with tcp-reset' <<< "${output}"
  # UDP: bounded by payload offset, no connbytes, dropped without an ICMP answer.
  grep -qxF -- '-A GVPN_P_bittorrent -p udp -m string --algo kmp --from 28 --to 160 --hex-string "|13|BitTorrent protocol" -j DROP' <<< "${output}"
  grep -qxF -- '-A GVPN_P_bittorrent -p udp -m string --algo kmp --from 28 --to 160 --hex-string "|00 00 04 17 27 10 19 80|" -j DROP' <<< "${output}"
  grep -qF -- '--hex-string "d1:ad2:id20:"' <<< "${output}"
  ! grep -E -- '-p udp .*connbytes' <<< "${output}"
}

# xt_multiport takes 15 ports, and negated multiport rules cannot be split, so
# an allowlist is one negated set match per protocol.
@test "reduced-exit rejects every port outside its sets with one rule per protocol" {
  run render reduced-exit
  [ "${status}" -eq 0 ]
  [ "$(grep -c . <<< "${output}")" -eq 2 ]
  grep -qxF -- '-A GVPN_P_reduced-exit -p tcp -m set ! --match-set gvpn-p-reduced-exit-tcp dst -j REJECT --reject-with tcp-reset' <<< "${output}"
  grep -qxF -- '-A GVPN_P_reduced-exit -p udp -m set ! --match-set gvpn-p-reduced-exit-udp dst -j DROP' <<< "${output}"
  ! grep -q multiport <<< "${output}"
}

# --reject-with tcp-reset without -p tcp makes iptables-restore refuse the
# whole transaction.
@test "an IP list resets TCP and drops the rest" {
  run render firehol-webclient
  [ "${status}" -eq 0 ]
  [ "${output}" = "-A GVPN_P_firehol-webclient -p tcp -m set --match-set gvpn-p-firehol-webclient dst -j REJECT --reject-with tcp-reset
-A GVPN_P_firehol-webclient -m set --match-set gvpn-p-firehol-webclient dst -j DROP" ]
}

@test "every tcp-reset in the catalog sits on a tcp rule" {
  local file
  for file in "${GVPN_POLICY_CATALOG}"/*.policy; do
    run render "$(basename "${file}" .policy)"
    [ "${status}" -eq 0 ] || { echo "${file}: ${output}"; false; }
    while IFS= read -r line; do
      [[ "${line}" != *tcp-reset* || "${line}" == *" -p tcp "* ]] || { echo "${line}"; false; }
    done <<< "${output}"
  done
}

@test "the restore text jumps to one subchain per policy and flushes stale ones" {
  run bash -c 'source "$1"; render_restore "GVPN_P_old" smtp bittorrent' _ "${POLICY_LIB}"
  [ "${status}" -eq 0 ]
  [ "${lines[0]}" = '*filter' ]
  [ "${lines[1]}" = ':GVPN_POLICY - [0:0]' ]
  grep -qx ':GVPN_P_old - \[0:0\]' <<< "${output}"
  [ "$(grep '^-A GVPN_POLICY ' <<< "${output}")" = '-A GVPN_POLICY -m comment --comment gvpn-policy:smtp -j GVPN_P_smtp
-A GVPN_POLICY -m comment --comment gvpn-policy:bittorrent -j GVPN_P_bittorrent' ]
  # A subchain only rejects or drops: an ACCEPT or RETURN would let a packet
  # skip the policies after it.
  ! grep -E -- '-j (ACCEPT|RETURN)' <<< "${output}"
  [ "${lines[-1]}" = COMMIT ]
}

@test "enabled policies: catalog default, then the operator's last line per policy" {
  custom always 'format 1' 'default on' 'block-ports tcp 1'
  run lib enabled_policies
  [ "${output}" = always ]

  printf '%s\n' 'enable smtp' 'disable always' '# a comment' '' 'enable bittorrent' 'disable bittorrent' >> "${GVPN_POLICY_DIR}/policies.conf"
  run lib enabled_policies
  [ "${output}" = smtp ]
}

@test "a custom policy overrides the catalog policy of the same name" {
  custom smtp 'format 1' 'block-ports tcp 2525'
  [ "$(lib policy_file smtp)" = "${CUSTOM}/smtp.policy" ]
  [ "$(lib policy_source smtp)" = override ]
  [ "$(lib policy_source bittorrent)" = catalog ]
  custom mine 'format 1' 'block-ports tcp 1'
  [ "$(lib policy_source mine)" = custom ]
}

@test "an enabled deprecated policy resolves to its replacement" {
  custom oldname 'format 1' 'deprecated smtp'
  echo 'enable oldname' >> "${GVPN_POLICY_DIR}/policies.conf"
  run lib enabled_policies
  [ "${output}" = smtp ]
}

# list shows the deprecated name off and its replacement on, so disabling the
# replacement must undo an earlier enable of the old name.
@test "disabling the replacement turns off a deprecated name enabled earlier" {
  custom oldname 'format 1' 'deprecated smtp'
  printf '%s\n' 'enable oldname' 'disable smtp' >> "${GVPN_POLICY_DIR}/policies.conf"
  run lib enabled_policies
  [ -z "${output}" ]
}

# A custom override written for a newer image fails to parse after a rollback;
# the catalog still says whether the policy is on, so the callers report it as
# enabled but not loaded instead of silently dropping it.
@test "an unparseable custom override keeps the catalog policy's default" {
  rm "${GVPN_POLICY_DIR}/policies.conf"
  custom tor-default-exit 'format 2' 'block-ports tcp 25'
  run lib enabled_policies
  [ "${output}" = tor-default-exit ]
}

@test "a valid custom override replaces the catalog policy's default" {
  rm "${GVPN_POLICY_DIR}/policies.conf"
  custom tor-default-exit 'format 1' 'default off' 'block-ports tcp 25'
  run lib enabled_policies
  [ -z "${output}" ]
}

@test "an enabled name without a policy file is still reported as enabled" {
  echo 'enable gone' >> "${GVPN_POLICY_DIR}/policies.conf"
  run lib enabled_policies
  [ "${output}" = gone ]
  run lib policy_file gone
  [ "${status}" -ne 0 ]
}

@test "loaded policies are read from the GVPN_POLICY jumps, quoted or not" {
  run bash -c 'source "$1"; printf "%s\n" "-N GVPN_POLICY" "-A GVPN_POLICY -m comment --comment gvpn-policy:smtp -j GVPN_P_smtp" "-A GVPN_POLICY -m comment --comment \"gvpn-policy:bittorrent\" -j GVPN_P_bittorrent" | loaded_policies' _ "${POLICY_LIB}"
  [ "${output}" = $'smtp\nbittorrent' ]
}

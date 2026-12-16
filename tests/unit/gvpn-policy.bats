#!/usr/bin/env bats
# gvpn-policy.sh loads the enabled block policies into GVPN_POLICY and
# refreshes the IP lists they name. It fails open per policy: a policy that
# cannot load costs that policy, never the others or the VPN.

load helpers

setup() {
  setup_sandbox
  WORKER="${LIBEXEC}/gvpn-policy.sh"
  mkdir -p "${GVPN_POLICY_DIR}/custom.d"
  # Tests add their own choices after this line, so only what they enable
  # loads; one test covers a device without choices.
  echo 'disable tor-default-exit' > "${GVPN_POLICY_DIR}/policies.conf"
  printf 'GVPN_BLOCKLIST_CACHE_DIR=%s\nGVPN_BLOCKLIST_TEXTFILE_DIR=%s\n' \
    "${SANDBOX}/cache" "${SANDBOX}/textfile" > "${GVPN_EXIT_OVERRIDES}"
  mock_firewall
}

teardown() {
  teardown_sandbox
}

enable() {
  local name
  for name in "$@"; do echo "enable ${name}" >> "${GVPN_POLICY_DIR}/policies.conf"; done
}

# A list of COUNT distinct /24s.
cidrs() {
  local i
  for i in $(seq 1 "$1"); do echo "203.$((i / 256)).$((i % 256)).0/24"; done
}

@test "a device without operator choices loads tor-default-exit" {
  rm "${GVPN_POLICY_DIR}/policies.conf"
  run "${WORKER}" apply
  echo "${output}"
  [ "${status}" -eq 0 ]
  [ "$(grep '^-A GVPN_POLICY ' <<< "$(last_restore)")" = '-A GVPN_POLICY -m comment --comment gvpn-policy:tor-default-exit -j GVPN_P_tor-default-exit' ]
  grep -qx 'add gvpn-pstage-[0-9]* 6881-6999' "${SANDBOX}/ipset.in"
}

@test "with nothing enabled, apply leaves an empty GVPN_POLICY" {
  run "${WORKER}" apply
  [ "${status}" -eq 0 ]
  [ "$(last_restore)" = $'*filter\n:GVPN_POLICY - [0:0]\nCOMMIT' ]
  grep -qx 'iptables-restore --noflush' "${MOCK_LOG}"
}

@test "apply fills a port policy's set before the rules that name it load" {
  enable smtp
  run "${WORKER}" apply
  echo "${output}"
  [ "${status}" -eq 0 ]
  grep -qx 'create gvpn-pstage-[0-9]* bitmap:port range 0-65535' "${SANDBOX}/ipset.in"
  grep -qx 'add gvpn-pstage-[0-9]* 25' "${SANDBOX}/ipset.in"
  grep -q '^ipset swap gvpn-pstage-[0-9]* gvpn-p-smtp-tcp$' "${MOCK_LOG}"
  [ "$(grep -n 'ipset swap' "${MOCK_LOG}" | cut -d: -f1)" -lt "$(grep -n 'iptables-restore' "${MOCK_LOG}" | cut -d: -f1)" ]
  grep -qxF -- '-A GVPN_POLICY -m comment --comment gvpn-policy:smtp -j GVPN_P_smtp' <<< "$(last_restore)"
}

@test "port ranges go into the set as ipset ranges" {
  printf '%s\n' 'format 1' 'block-ports udp 6881:6889,7000' > "${GVPN_POLICY_DIR}/custom.d/ranges.policy"
  enable ranges
  run "${WORKER}" apply
  [ "${status}" -eq 0 ]
  grep -qx 'add gvpn-pstage-[0-9]* 6881-6889' "${SANDBOX}/ipset.in"
  grep -qx 'add gvpn-pstage-[0-9]* 7000' "${SANDBOX}/ipset.in"
}

@test "a disabled policy's chain is flushed in the same load, then deleted" {
  printf '%s\n' '-P FORWARD DROP' '-N GVPN_POLICY' '-N GVPN_P_old' '-N GVPN_PRIVATE' > "${SANDBOX}/chains"
  printf '%s\n' gvpn-blocklist gvpn-p-old-tcp gvpn-self > "${SANDBOX}/sets"
  run "${WORKER}" apply
  [ "${status}" -eq 0 ]
  grep -qx ':GVPN_P_old - \[0:0\]' <<< "$(last_restore)"
  grep -qx 'iptables -X GVPN_P_old' "${MOCK_LOG}"
  grep -qx 'ipset destroy gvpn-p-old-tcp' "${MOCK_LOG}"
  ! grep -q 'ipset destroy gvpn-blocklist' "${MOCK_LOG}"
  ! grep -q 'ipset destroy gvpn-self' "${MOCK_LOG}"
  ! grep -q 'iptables -X GVPN_PRIVATE' "${MOCK_LOG}"
}

# A custom override for a newer image fails to parse after a rollback. The
# catalog default still enables the policy, so apply reports it and metrics
# show it as not loaded.
@test "an unparseable override of a default-on policy is reported as not loaded" {
  rm "${GVPN_POLICY_DIR}/policies.conf"
  printf '%s\n' 'format 2' 'block-ports tcp 25' > "${GVPN_POLICY_DIR}/custom.d/tor-default-exit.policy"
  run "${WORKER}" apply
  echo "${output}"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"tor-default-exit: invalid; skipped"* ]]
  grep -qx 'gvpn_policy_loaded{policy="tor-default-exit"} 0' "${SANDBOX}/textfile/gvpn-policy.prom"
}

@test "an invalid or missing policy is skipped and the others still load" {
  printf '%s\n' 'format 1' 'match-hex tcp "\x13Bit"' > "${GVPN_POLICY_DIR}/custom.d/broken.policy"
  enable broken smtp gone
  run "${WORKER}" apply
  echo "${output}"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"broken: invalid"* ]]
  [[ "${output}" == *"gone: no such policy"* ]]
  [ "$(cat "${SANDBOX}/policy.chain")" = '-A GVPN_POLICY -m comment --comment gvpn-policy:smtp -j GVPN_P_smtp' ]
}

# A kernel without xt_string refuses the whole transaction; every other
# policy must still load.
@test "when the policies do not load together, each loads on its own" {
  enable bittorrent smtp
  export IPT_REFUSE='-m string'
  run "${WORKER}" apply
  echo "${output}"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"bittorrent: the firewall refused its rules"* ]]
  [ "$(cat "${SANDBOX}/policy.chain")" = '-A GVPN_POLICY -m comment --comment gvpn-policy:smtp -j GVPN_P_smtp' ]
}

@test "a firewall that refuses even an empty GVPN_POLICY exits 2" {
  enable smtp
  export IPT_REFUSE='GVPN_POLICY'
  run "${WORKER}" apply
  [ "${status}" -eq 2 ]
}

@test "an IP list loads from its cache within the policy's own bounds" {
  enable firehol-webclient
  mkdir -p "${SANDBOX}/cache"
  cidrs 600 > "${SANDBOX}/cache/policy-firehol-webclient.cidr"
  run "${WORKER}" apply
  echo "${output}"
  [ "${status}" -eq 0 ]
  grep -q '^ipset swap gvpn-pstage-[0-9]* gvpn-p-firehol-webclient$' "${MOCK_LOG}"
  grep -qx 'add gvpn-pstage-[0-9]* 203.0.1.0/24' "${SANDBOX}/ipset.in"
}

# The kernel refuses `ipset create -exist` for a set that exists with another
# maxelem, so a policy whose max-entries changed must reach its live set
# through the swap alone.
@test "an IP list whose max-entries changed swaps into its existing set" {
  printf '%s\n' 'format 1' 'feed https://lists.example.org/x.txt' 'max-entries 20000' > "${GVPN_POLICY_DIR}/custom.d/biglist.policy"
  enable biglist
  echo 'hash:net family inet maxelem 16384' > "${SANDBOX}/sets.d/gvpn-p-biglist"
  mkdir -p "${SANDBOX}/cache"
  cidrs 600 > "${SANDBOX}/cache/policy-biglist.cidr"
  run "${WORKER}" apply
  echo "${output}"
  [ "${status}" -eq 0 ]
  [ "$(cat "${SANDBOX}/sets.d/gvpn-p-biglist")" = 'hash:net family inet maxelem 20000' ]
  grep -qxF -- '-A GVPN_POLICY -m comment --comment gvpn-policy:biglist -j GVPN_P_biglist' "${SANDBOX}/policy.chain"
}

@test "an IP list without data loads with an empty set" {
  enable firehol-webclient
  run "${WORKER}" apply
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"firehol-webclient: no list data yet"* ]]
  grep -q '^ipset create gvpn-p-firehol-webclient hash:net family inet maxelem 16384 -exist$' "${MOCK_LOG}"
  ! grep -q 'ipset swap' "${MOCK_LOG}"
  grep -qxF -- '-A GVPN_POLICY -m comment --comment gvpn-policy:firehol-webclient -j GVPN_P_firehol-webclient' "${SANDBOX}/policy.chain"
}

@test "a cache below the policy's minimum keeps the set as it is" {
  enable firehol-webclient
  mkdir -p "${SANDBOX}/cache"
  cidrs 10 > "${SANDBOX}/cache/policy-firehol-webclient.cidr"
  run "${WORKER}" apply
  [ "${status}" -eq 0 ]
  ! grep -q 'ipset swap' "${MOCK_LOG}"
}

@test "refresh fetches over https only and publishes the cache" {
  enable firehol-webclient
  mock_cmd curl 'echo "# firehol_webclient"; echo "#"; for i in $(seq 1 700); do echo "198.$((i / 256)).$((i % 256)).0/24"; done'
  run "${WORKER}" refresh
  echo "${output}"
  [ "${status}" -eq 0 ]
  grep -q -- '--proto =https --proto-redir =https .*https://raw.githubusercontent.com/firehol/blocklist-ipsets/master/firehol_webclient.netset' "${MOCK_LOG}"
  [ "$(wc -l < "${SANDBOX}/cache/policy-firehol-webclient.cidr")" -eq 700 ]
  grep -q '^ipset swap gvpn-pstage-[0-9]* gvpn-p-firehol-webclient$' "${MOCK_LOG}"
  grep -qx 'gvpn_policy_fetch_failed{policy="firehol-webclient"} 0' "${SANDBOX}/textfile/gvpn-policy.prom"
}

@test "a failed fetch keeps the cache and reports the failure" {
  enable firehol-webclient
  mkdir -p "${SANDBOX}/cache"
  cidrs 600 > "${SANDBOX}/cache/policy-firehol-webclient.cidr"
  mock_cmd curl 'exit 22'
  run "${WORKER}" refresh
  # The timer run fails open, like the baseline blocklist.
  [ "${status}" -eq 0 ]
  [ "$(wc -l < "${SANDBOX}/cache/policy-firehol-webclient.cidr")" -eq 600 ]
  grep -qx 'gvpn_policy_fetch_failed{policy="firehol-webclient"} 1' "${SANDBOX}/textfile/gvpn-policy.prom"
  # A named refresh is the operator asking: it says that it failed.
  run "${WORKER}" refresh firehol-webclient
  [ "${status}" -eq 1 ]
}

@test "refresh never touches the chains" {
  enable firehol-webclient smtp
  mock_cmd curl 'exit 22'
  run "${WORKER}" refresh
  ! grep -q iptables-restore "${MOCK_LOG}"
}

@test "metrics say which enabled policies are loaded" {
  enable smtp bittorrent
  export IPT_REFUSE='-m string'
  run "${WORKER}" apply
  grep -qx 'gvpn_policy_loaded{policy="smtp"} 1' "${SANDBOX}/textfile/gvpn-policy.prom"
  grep -qx 'gvpn_policy_loaded{policy="bittorrent"} 0' "${SANDBOX}/textfile/gvpn-policy.prom"
}

@test "apply waits for a change that holds the policy lock" {
  enable smtp
  mkdir -p "${GVPN_RUN_DIR}"
  hold_lock "${GVPN_RUN_DIR}/policy.lock"
  "${WORKER}" apply > "${SANDBOX}/apply.out" 2>&1 &
  local worker=$!
  sleep 0.5
  ! grep -q iptables-restore "${MOCK_LOG}"
  release_lock
  wait "${worker}"
  grep -q iptables-restore "${MOCK_LOG}"
}

# A slow feed must not hold the lock that every policy change and the boot
# load wait for: the download runs unlocked, only the swap takes the lock.
@test "refresh downloads without the policy lock and swaps under it" {
  enable firehol-webclient
  mock_cmd curl 'for i in $(seq 1 700); do echo "198.$((i / 256)).$((i % 256)).0/24"; done'
  mkdir -p "${GVPN_RUN_DIR}"
  hold_lock "${GVPN_RUN_DIR}/policy.lock"
  "${WORKER}" refresh > "${SANDBOX}/refresh.out" 2>&1 &
  local worker=$! i
  for i in $(seq 1 50); do grep -q '^curl ' "${MOCK_LOG}" && break; sleep 0.1; done
  sleep 0.3
  grep -q '^curl ' "${MOCK_LOG}"
  ! grep -q 'ipset swap' "${MOCK_LOG}"
  release_lock
  wait "${worker}"
  grep -q '^ipset swap gvpn-pstage-[0-9]* gvpn-p-firehol-webclient$' "${MOCK_LOG}"
}

# A policy the firewall refuses in the one-by-one fallback keeps no jump, so
# its old chain and sets would linger with their old rules.
@test "a policy refused in the fallback loses its old chain and sets" {
  printf '%s\n' '-N GVPN_POLICY' '-N GVPN_P_smtp' '-N GVPN_P_bittorrent' > "${SANDBOX}/chains"
  enable smtp bittorrent
  export IPT_REFUSE='-m string'
  run "${WORKER}" apply
  grep -qx 'iptables -F GVPN_P_bittorrent' "${MOCK_LOG}"
  grep -qx 'iptables -X GVPN_P_bittorrent' "${MOCK_LOG}"
  ! grep -q 'iptables -X GVPN_P_smtp' "${MOCK_LOG}"
}

@test "a set the policy no longer uses is destroyed" {
  printf '%s\n' 'format 1' 'block-ports udp 7000' > "${GVPN_POLICY_DIR}/custom.d/ranges.policy"
  enable ranges
  echo 'bitmap:port range 0-65535' > "${SANDBOX}/sets.d/gvpn-p-ranges-tcp"
  run "${WORKER}" apply
  [ "${status}" -eq 0 ]
  grep -qx 'ipset destroy gvpn-p-ranges-tcp' "${MOCK_LOG}"
  ! grep -q 'ipset destroy gvpn-p-ranges-udp' "${MOCK_LOG}"
}

@test "a refused policy is not reported loaded because a longer name loaded" {
  printf '%s\n' 'format 1' 'block-ports tcp 2525' > "${GVPN_POLICY_DIR}/custom.d/smtp-extra.policy"
  enable smtp smtp-extra
  export IPT_REFUSE='^-A GVPN_P_smtp '
  run "${WORKER}" apply
  echo "${output}"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"smtp-extra: loaded"* ]]
  ! grep -qx 'smtp: loaded' <<< "${output}"
}

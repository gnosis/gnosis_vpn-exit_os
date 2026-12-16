#!/usr/bin/env bats
# gvpn-exit-policy: the operator turns block policies on and off by name and
# adds custom ones. Choices go to policies.conf under /var, so they survive
# upgrades and rollbacks; every change is applied at once.

load helpers

setup() {
  setup_sandbox
  CLI="${ROOTFS}/usr/bin/gvpn-exit-policy"
  CONF="${GVPN_POLICY_DIR}/policies.conf"
  mkdir -p "${GVPN_POLICY_DIR}/custom.d"
  # The worker: records its calls; `apply` fails when APPLY_FAILS is set, and
  # records whether the policy lock was free while it ran.
  mock_cmd gvpn-policy '
if [[ "$1" == apply && -n "${APPLY_FAILS:-}" ]]; then echo "bittorrent: the firewall refused its rules"; exit 1; fi
mkdir -p "${GVPN_RUN_DIR}"
flock -n "${GVPN_RUN_DIR}/policy.lock" true || echo "worker locked out" >> "${MOCK_LOG}"
exit 0'
  export GVPN_POLICY_BIN="${MOCK_BIN}/gvpn-policy"
  mock_cmd iptables 'exit 0'
}

teardown() {
  teardown_sandbox
}

@test "list shows every catalog policy with its state" {
  echo 'enable smtp' > "${CONF}"
  run "${CLI}" list
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"smtp"*"on"* ]]
  [[ "${output}" == *"bittorrent"*"off"* ]]
  [[ "${output}" == *"reduced-exit"* && "${output}" == *"firehol-webclient"* ]]
}

@test "enable writes the choice and applies it" {
  run "${CLI}" enable smtp
  echo "${output}"
  [ "${status}" -eq 0 ]
  [ "$(cat "${CONF}")" = 'enable smtp' ]
  grep -qx 'gvpn-policy apply' "${MOCK_LOG}"
  ! grep -q 'worker locked out' "${MOCK_LOG}"
}

@test "enable fetches an IP list once before applying it" {
  run "${CLI}" enable firehol-webclient
  [ "${status}" -eq 0 ]
  [ "$(cat "${MOCK_LOG}")" = $'gvpn-policy refresh firehol-webclient\ngvpn-policy apply' ]
}

@test "enabling a deprecated name fetches the list of its replacement" {
  printf '%s\n' 'format 1' 'deprecated firehol-webclient' > "${GVPN_POLICY_DIR}/custom.d/old-drop.policy"
  run "${CLI}" enable old-drop
  echo "${output}"
  [ "${status}" -eq 0 ]
  grep -qx 'gvpn-policy refresh firehol-webclient' "${MOCK_LOG}"
  # The choice names the replacement, so removing the alias later leaves no
  # missing enabled policy behind.
  [ "$(cat "${CONF}")" = 'enable firehol-webclient' ]
}

@test "disable removes an earlier choice of a deprecated alias" {
  printf '%s\n' 'format 1' 'deprecated smtp' > "${GVPN_POLICY_DIR}/custom.d/old-smtp.policy"
  printf '%s\n' 'enable old-smtp' 'enable bittorrent' > "${CONF}"
  run "${CLI}" disable smtp
  echo "${output}"
  [ "${status}" -eq 0 ]
  [ "$(cat "${CONF}")" = $'enable bittorrent\ndisable smtp' ]
}

@test "disabling a deprecated name writes its replacement" {
  printf '%s\n' 'format 1' 'deprecated smtp' > "${GVPN_POLICY_DIR}/custom.d/old-smtp.policy"
  printf '%s\n' 'enable smtp' > "${CONF}"
  run "${CLI}" disable old-smtp
  echo "${output}"
  [ "${status}" -eq 0 ]
  [ "$(cat "${CONF}")" = 'disable smtp' ]
}

@test "enable then disable leaves one line per policy" {
  "${CLI}" enable smtp
  "${CLI}" enable bittorrent
  "${CLI}" disable smtp
  [ "$(cat "${CONF}")" = $'enable bittorrent\ndisable smtp' ]
}

@test "enable refuses an unknown or invalid policy and changes nothing" {
  run "${CLI}" enable nosuch
  [ "${status}" -ne 0 ]
  printf '%s\n' 'format 1' 'match-hex tcp "\x13"' > "${GVPN_POLICY_DIR}/custom.d/broken.policy"
  run "${CLI}" enable broken
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"broken.policy:2:"* ]]
  run "${CLI}" enable '../etc'
  [ "${status}" -ne 0 ]
  [ ! -e "${CONF}" ]
  ! grep -q 'gvpn-policy' "${MOCK_LOG}"
}

@test "a policy the firewall refuses is reported and the command fails" {
  export APPLY_FAILS=1
  mock_cmd logger 'cat >> "${SANDBOX}/logged"'
  run "${CLI}" enable bittorrent
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"bittorrent: the firewall refused its rules"* ]]
  # The choice stays: the next boot, or a fixed image, loads it.
  [ "$(cat "${CONF}")" = 'enable bittorrent' ]
  # In the journal next to the boot load, where status points the operator.
  grep -qx 'logger -t gvpn-policy.sh' "${MOCK_LOG}"
  grep -q 'bittorrent: the firewall refused its rules' "${SANDBOX}/logged"
}

@test "add checks a custom policy, installs it under its file name and does not enable it" {
  printf '%s\n' 'format 1' 'description no IRC' 'block-ports tcp 6660:6669,6697' > "${SANDBOX}/no-irc.policy"
  run "${CLI}" add "${SANDBOX}/no-irc.policy"
  echo "${output}"
  [ "${status}" -eq 0 ]
  cmp "${SANDBOX}/no-irc.policy" "${GVPN_POLICY_DIR}/custom.d/no-irc.policy"
  [ "$(stat -c %a "${GVPN_POLICY_DIR}/custom.d/no-irc.policy")" = 600 ]
  [ ! -e "${CONF}" ]
}

@test "add refuses a file that does not parse or has no valid name" {
  printf '%s\n' 'format 9' 'block-ports tcp 1' > "${SANDBOX}/future.policy"
  run "${CLI}" add "${SANDBOX}/future.policy"
  [ "${status}" -ne 0 ]
  printf '%s\n' 'format 1' 'block-ports tcp 1' > "${SANDBOX}/Bad Name.policy"
  run "${CLI}" add "${SANDBOX}/Bad Name.policy"
  [ "${status}" -ne 0 ]
  printf '%s\n' 'format 1' 'block-ports tcp 1' > "${SANDBOX}/plain.txt"
  run "${CLI}" add "${SANDBOX}/plain.txt"
  [ "${status}" -ne 0 ]
  [ -z "$(ls "${GVPN_POLICY_DIR}/custom.d")" ]
}

@test "remove deletes a custom policy and its choice, never a catalog one" {
  printf '%s\n' 'format 1' 'block-ports tcp 1' > "${GVPN_POLICY_DIR}/custom.d/mine.policy"
  printf '%s\n' 'enable mine' 'enable smtp' > "${CONF}"
  run "${CLI}" remove mine
  [ "${status}" -eq 0 ]
  [ ! -e "${GVPN_POLICY_DIR}/custom.d/mine.policy" ]
  [ "$(cat "${CONF}")" = 'enable smtp' ]
  grep -qx 'gvpn-policy apply' "${MOCK_LOG}"
  run "${CLI}" remove smtp
  [ "${status}" -ne 0 ]
  [ -f "${GVPN_POLICY_CATALOG}/smtp.policy" ]
}

@test "show prints the policy and says when it is best effort" {
  run "${CLI}" show bittorrent
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"best effort"* ]]
  [[ "${output}" == *"|13|BitTorrent protocol"* ]]
}

@test "an unknown command is a usage error" {
  run "${CLI}" frobnicate
  [ "${status}" -eq 64 ]
}

# A running apply must read a custom policy whole, never half-copied.
@test "add waits for the policy lock" {
  printf '%s\n' 'format 1' 'block-ports tcp 1' > "${SANDBOX}/mine.policy"
  mkdir -p "${GVPN_RUN_DIR}"
  hold_lock "${GVPN_RUN_DIR}/policy.lock"
  "${CLI}" add "${SANDBOX}/mine.policy" > "${SANDBOX}/add.out" 2>&1 &
  local cli=$!
  sleep 0.5
  [ ! -e "${GVPN_POLICY_DIR}/custom.d/mine.policy" ]
  release_lock
  wait "${cli}"
  [ -f "${GVPN_POLICY_DIR}/custom.d/mine.policy" ]
}

# A later policy of the same name must not start from the old list.
@test "remove deletes the cached list of a custom IP-list policy" {
  echo "GVPN_BLOCKLIST_CACHE_DIR=${SANDBOX}/cache" > "${GVPN_EXIT_OVERRIDES}"
  mkdir -p "${SANDBOX}/cache"
  printf '%s\n' 'format 1' 'feed https://lists.example.org/x.txt' > "${GVPN_POLICY_DIR}/custom.d/mine.policy"
  touch "${SANDBOX}/cache/policy-mine.cidr" "${SANDBOX}/cache/policy-mine.cidr.failed"
  run "${CLI}" remove mine
  [ "${status}" -eq 0 ]
  [ ! -e "${SANDBOX}/cache/policy-mine.cidr" ]
  [ ! -e "${SANDBOX}/cache/policy-mine.cidr.failed" ]
}

# After a rollback to an image whose catalog lacks a policy, the choice stays
# and status reports it; list must show it too.
@test "list shows an enabled policy that has no file" {
  echo 'enable newer-policy' > "${CONF}"
  run "${CLI}" list
  [ "${status}" -eq 0 ]
  grep -E '^newer-policy +on +NO +missing ' <<< "${output}"
}

# Without root the choices cannot be read, and every policy would look off.
@test "list without access to the choices says to use sudo" {
  [[ "$(id -u)" != 0 ]] || skip "root reads the directory anyway"
  echo 'enable smtp' > "${CONF}"
  chmod 000 "${GVPN_POLICY_DIR}"
  run "${CLI}" list
  chmod 700 "${GVPN_POLICY_DIR}"
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"sudo"* ]]
}

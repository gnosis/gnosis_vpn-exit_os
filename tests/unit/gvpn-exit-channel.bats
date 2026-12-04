#!/usr/bin/env bats
# gvpn-exit-channel: move a device between the canary and stable tags of the
# repository it follows, through the same download-only staging and apply path
# as every update.

load helpers

REPO="registry.example/gvpn-exit-os"

setup() {
  setup_sandbox
  CLI="${ROOTFS}/usr/bin/gvpn-exit-channel"
  provision_sandbox
  BOOTC_STATE="${SANDBOX}/bootc.json"
  export BOOTC_STATE REPO
  track "${REPO}:canary"
  # Each tag serves its own digest and version label.
  mock_cmd skopeo '
ref="${@: -1}"
case "${ref}" in
  *:canary) echo "{\"Digest\":\"sha256:canary\",\"Labels\":{\"org.opencontainers.image.version\":\"c1\"}}" ;;
  *:stable) echo "{\"Digest\":\"sha256:stable\",\"Labels\":{\"org.opencontainers.image.version\":\"s1\"}}" ;;
  *) exit 1 ;;
esac'
  # switch stages the reference download-only, as bootc 1.16.10 and later do,
  # and records whether the update lock was held while it ran.
  mock_cmd bootc '
case "$1" in
  status) cat "${BOOTC_STATE}" ;;
  switch)
    ref="${@: -1}"
    if flock -n "${GVPN_RUN_DIR}/update.lock" true; then echo "bootc unlocked" >> "${MOCK_LOG}"; fi
    digest="sha256:${ref##*:}"
    jq --arg ref "${ref}" --arg digest "${digest}" \
      ".spec.image.image = \$ref | .status.staged = {image: {image: {image: \$ref}, imageDigest: \$digest}, downloadOnly: true}" \
      "${BOOTC_STATE}" > "${BOOTC_STATE}.new" && mv "${BOOTC_STATE}.new" "${BOOTC_STATE}" ;;
esac'
  mock_cmd systemctl
}

teardown() {
  teardown_sandbox
}

# track REF: the device follows REF and runs the image its canary tag served.
track() {
  jq -n --arg ref "$1" \
    '{spec: {image: {image: $ref}}, status: {booted: {image: {image: {image: $ref}, imageDigest: "sha256:canary", version: "c1"}}, staged: null}}' \
    > "${BOOTC_STATE}"
}

@test "switch stages the other channel download-only under the update lock, then applies it" {
  run "${CLI}" switch stable <<< stable
  echo "${output}"
  [ "${status}" -eq 0 ]
  grep -qx "bootc switch --download-only ${REPO}:stable" "${MOCK_LOG}"
  ! grep -q 'bootc unlocked' "${MOCK_LOG}"
  grep -qx 'systemctl start gvpn-exit-update-apply-now.service' "${MOCK_LOG}"
}

@test "switch goes back from stable to canary the same way" {
  track "${REPO}:stable"
  run "${CLI}" switch canary <<< canary
  [ "${status}" -eq 0 ]
  grep -qx "bootc switch --download-only ${REPO}:canary" "${MOCK_LOG}"
  grep -qx 'systemctl start gvpn-exit-update-apply-now.service' "${MOCK_LOG}"
}

@test "switch shows what the device runs and what the channel serves before it asks" {
  run "${CLI}" switch stable <<< stable
  [[ "${output}" == *"sha256:canary"* ]]
  [[ "${output}" == *"c1"* ]]
  [[ "${output}" == *"sha256:stable"* ]]
  [[ "${output}" == *"s1"* ]]
}

@test "switch changes nothing without the typed confirmation" {
  run "${CLI}" switch stable <<< yes
  [ "${status}" -ne 0 ]
  ! grep -q 'bootc switch' "${MOCK_LOG}"
  ! grep -q 'systemctl start' "${MOCK_LOG}"
}

@test "switch --yes skips the confirmation" {
  run "${CLI}" switch stable --yes < /dev/null
  [ "${status}" -eq 0 ]
  grep -qx "bootc switch --download-only ${REPO}:stable" "${MOCK_LOG}"
}

@test "switch --no-apply stages and leaves the apply to the maintenance window" {
  run "${CLI}" switch stable --yes --no-apply
  [ "${status}" -eq 0 ]
  grep -qx "bootc switch --download-only ${REPO}:stable" "${MOCK_LOG}"
  ! grep -q 'systemctl start' "${MOCK_LOG}"
  [[ "${output}" == *"maintenance window"* ]]
}

@test "switch refuses the channel the device already follows" {
  run "${CLI}" switch canary --yes
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"already follows"* ]]
  ! grep -q 'bootc switch' "${MOCK_LOG}"
}

@test "switch refuses a channel other than canary or stable" {
  run "${CLI}" switch latest --yes
  [ "${status}" -eq 64 ]
  ! grep -q 'bootc switch' "${MOCK_LOG}"
}

@test "switch refuses a device that follows no channel tag" {
  track "${REPO}@sha256:pinned"
  run "${CLI}" switch stable --yes
  [ "${status}" -ne 0 ]
  ! grep -q 'bootc switch' "${MOCK_LOG}"
}

@test "switch keeps the registry port when it names the other channel" {
  track "registry.example:5000/gvpn-exit-os:canary"
  run "${CLI}" switch stable --yes
  [ "${status}" -eq 0 ]
  grep -qx "bootc switch --download-only registry.example:5000/gvpn-exit-os:stable" "${MOCK_LOG}"
}

@test "switch refuses a channel whose digest greenboot rejected on this device" {
  echo sha256:stable > "${GVPN_STATE_DIR}/rejected-digests"
  run "${CLI}" switch stable --yes
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"rejected"* ]]
  ! grep -q 'bootc switch' "${MOCK_LOG}"
}

@test "switch refuses when the channel cannot be resolved" {
  mock_cmd skopeo 'exit 1'
  run "${CLI}" switch stable --yes
  [ "${status}" -ne 0 ]
  ! grep -q 'bootc switch' "${MOCK_LOG}"
}

@test "switch does not apply a staged deployment that is not download-only" {
  mock_cmd bootc '
case "$1" in
  status) cat "${BOOTC_STATE}" ;;
  switch)
    jq ".spec.image.image = \"${REPO}:stable\" | .status.staged = {image: {image: {image: \"${REPO}:stable\"}, imageDigest: \"sha256:stable\"}, downloadOnly: false}" \
      "${BOOTC_STATE}" > "${BOOTC_STATE}.new" && mv "${BOOTC_STATE}.new" "${BOOTC_STATE}" ;;
esac'
  run "${CLI}" switch stable --yes
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"download-only"* ]]
  ! grep -q 'systemctl start' "${MOCK_LOG}"
}

@test "switch does not apply when bootc staged nothing" {
  mock_cmd bootc '[[ "$1" == status ]] && cat "${BOOTC_STATE}"; exit 0'
  run "${CLI}" switch stable --yes
  [ "${status}" -ne 0 ]
  ! grep -q 'systemctl start' "${MOCK_LOG}"
}

@test "switch refuses a device that is not provisioned" {
  rm "${GVPN_IDENTITY_DIR}/provisioned"
  run "${CLI}" switch stable --yes
  [ "${status}" -ne 0 ]
  ! grep -q 'bootc switch' "${MOCK_LOG}"
}

@test "status shows the followed channel and what both channels serve" {
  run "${CLI}" status
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"${REPO}:canary"* ]]
  [[ "${output}" == *"canary"*"sha256:canary"*"c1"* ]]
  [[ "${output}" == *"stable"*"sha256:stable"*"s1"* ]]
}

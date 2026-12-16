#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=SCRIPTDIR/../../../../libexec/gvpn-exit/checks.sh
source "${GVPN_LIBEXEC_DIR:-/usr/libexec/gvpn-exit}/checks.sh"
# shellcheck source=SCRIPTDIR/../../../../libexec/gvpn-exit/policy.sh
source "${GVPN_LIBEXEC_DIR:-/usr/libexec/gvpn-exit}/policy.sh"

# Wanted check: every enabled block policy is loaded. Never required: the
# policy files live in /var and are shared by every deployment, so the
# rollback target would meet the same file, and the policies fail open.
if ! is_provisioned; then
  echo "unprovisioned, skipping"
  exit 0
fi

loaded=" $(iptables -S GVPN_POLICY 2>/dev/null | loaded_policies | tr '\n' ' ' || true) "
missing=()
while IFS= read -r name; do
  [[ "${loaded}" == *" ${name} "* ]] || missing+=("${name}")
done < <(enabled_policies)
if (( ${#missing[@]} > 0 )); then
  echo "enabled block policies not loaded: ${missing[*]}"
  exit 1
fi
echo "every enabled block policy is loaded"

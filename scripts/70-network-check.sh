#!/usr/bin/env bash
# Module 7. Tests the NetworkPolicies and the prod EgressFirewall from inside
# the pods: every flow of the architecture must be open, everything else closed.
# Uses python3 (or curl in the nginx pod) rather than a shell: in prod, a shell
# in a pod is killed by ACS (module 7, runtime).
# Usage: 70-network-check.sh [dev|uat|prod]   (default prod)
source "$(dirname "$0")/lib.sh"
require oc
load_config
check_oc
env="${1:-prod}"
ns="nimba-${env}"
rds="$(jq -r '.rds_address.value' "${GEN_DIR}/infra.json" 2>/dev/null || true)"
redis="$(jq -r '.redis_address.value' "${GEN_DIR}/infra.json" 2>/dev/null || true)"
[[ -n "${rds}" && -n "${redis}" ]] || die ".generated/infra.json missing: run scripts/10-infra.sh"
fails=0

probe() { # probe <from> <host> <port>: prints open|closed
  local from="$1" host="$2" port="$3"
  if [[ "${from}" == frontend ]]; then
    if occ -n "${ns}" exec "deploy/${from}" -- curl -s -o /dev/null -m 4 "telnet://${host}:${port}" </dev/null 2>/dev/null; then echo open; else
      # curl exits 28 (timeout) or 7 (refused) when closed; 0 or 52/56 when the TCP connection worked
      local rc=$?; [[ ${rc} -eq 52 || ${rc} -eq 56 ]] && echo open || echo closed; fi
  else
    occ -n "${ns}" exec "deploy/${from}" -- python3 -c \
      "import socket,sys
try:
    socket.create_connection(('${host}', ${port}), 4); print('open')
except Exception:
    print('closed')" 2>/dev/null || echo closed
  fi
}

check() { # check <from> <host> <port> <expected> <why>
  local got
  got="$(probe "$1" "$2" "$3")"
  if [[ "${got}" == "$4" ]]; then
    printf '  \033[1;32m%-6s\033[0m %-9s -> %-40s %-6s %s\n' PASS "$1" "$2:$3" "${got}" "$5"
  else
    printf '  \033[1;31m%-6s\033[0m %-9s -> %-40s %-6s %s (expected %s)\n' FAIL "$1" "$2:$3" "${got}" "$5" "$4"
    fails=$((fails + 1))
  fi
}

log "${ns}: allowed flows"
check frontend catalog 8080 open   "frontend calls the catalog"
check frontend orders 8080 open    "frontend calls orders"
check orders catalog 8080 open     "orders reads prices"
check orders cart 8080 open        "orders reads and clears the cart"
check payment orders 8080 open     "payment reports the result"
check catalog "${rds}" 5432 open   "catalog -> RDS"
check cart "${redis}" 6379 open    "cart -> Redis"
check orders "sqs.${AWS_REGION}.amazonaws.com" 443 open "orders -> SQS"
log "${ns}: denied flows"
check catalog cart 8080 closed     "no reason for catalog to call cart"
check payment catalog 8080 closed  "payment only talks to orders"
check cart "${rds}" 5432 closed    "cart has no database"
check catalog "${redis}" 6379 closed "catalog has no cache"
check catalog 1.1.1.1 443 closed   "catalog has no Internet access"
check frontend 1.1.1.1 443 closed  "frontend has no Internet access"
if [[ "${env}" == prod ]]; then
  check orders example.com 443 closed "prod EgressFirewall: only AWS endpoints"
fi
[[ ${fails} -eq 0 ]] && ok "network: all checks passed in ${ns}" || die "${fails} network check(s) failed in ${ns}"

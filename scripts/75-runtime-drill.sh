#!/usr/bin/env bash
# Module 7. Runtime detection: opens a shell in a production pod, as an
# attacker who stole a kubeconfig would. ACS sees the process (Collector, eBPF),
# matches the policy "nimba - prod: interactive shell in a pod" and kills the pod.
source "$(dirname "$0")/lib.sh"
require oc jq curl
load_env
check_oc
central_ready || die "ACS is not running (scripts/50-acs.sh)"
ns=nimba-prod
before="$(occ -n "${ns}" get pod -l app.kubernetes.io/name=catalog -o jsonpath='{.items[0].metadata.name}')"
[[ -n "${before}" ]] || die "no catalog pod in ${ns}"
log "shell in ${ns}/${before}"
occ -n "${ns}" exec "${before}" -- sh -c 'id; sleep 20' || true
gone() { ! occ -n "${ns}" get pod "${before}" >/dev/null 2>&1 || [[ -n "$(occ -n "${ns}" get pod "${before}" -o jsonpath='{.metadata.deletionTimestamp}')" ]]; }
wait_for 120 "pod ${before} killed by ACS" gone
wait_for 180 "Deployment replaced it" deploy_ready "${ns}" catalog
q="$(jq -rn '"Policy:nimba - prod: interactive shell in a pod+Namespace:nimba-prod" | @uri')"
acs_api GET "/v1/alerts?query=${q}" | jq -r '.alerts[]? | "  alert \(.id): \(.policy.name), deployment \(.deployment.name), \(.time)"' | head -3
ok "the attacker lost the pod; the on-call engineer has an alert with the process, user and time"

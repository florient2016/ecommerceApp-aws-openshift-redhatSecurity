#!/usr/bin/env bash
# The evidence for the auditor: one line per threat of the article, with the
# control and its current state, measured on the cluster and in AWS.
source "$(dirname "$0")/lib.sh"
require aws oc jq
load_env
check_oc
rows=()
row() { rows+=("$(printf '%-4s %-62s %s' "$1" "$2" "$3")"); }
yes() { "$@" >/dev/null 2>&1 && echo OK || echo MISSING; }

es_all_ready() {
  local e
  for e in "${ENVS[@]}"; do
    occ get ns "nimba-${e}" >/dev/null 2>&1 || continue
    [[ "$(occ -n "nimba-${e}" get externalsecrets -o json | jq '[.items[] | select(.status.conditions[]? | select(.type=="Ready" and .status!="True"))] | length')" == 0 ]] || return 1
  done
}
row M1 "secrets synchronised from Secrets Manager (all ExternalSecrets Ready)" "$(yes es_all_ready)"
keys="$(occ get pods -A -o json | jq '[.items[] | select(.metadata.namespace | startswith("nimba-")) | .spec.containers[].env[]? | select(.name == "AWS_ACCESS_KEY_ID")] | length')"
row M2 "no AWS access key in any nimba pod (found: ${keys})" "$([[ ${keys} == 0 ]] && echo OK || echo FAIL)"
row M2 "IAM user nimba-naive deleted" "$(aws iam get-user --user-name nimba-naive >/dev/null 2>&1 && echo FAIL || echo OK)"
changed="$(aws secretsmanager describe-secret --secret-id nimba/prod/orders-db --query LastChangedDate --output text 2>/dev/null || echo '')"
row M3 "prod orders-db password last changed ${changed:0:10}" "$([[ -n "${changed}" ]] && echo OK || echo UNKNOWN)"
unsigned=0
for s in "${SERVICES[@]}"; do
  d="$(occ -n nimba-prod get deploy "${s}" -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null | sed 's/.*@//')"
  [[ -z "${d}" ]] && { unsigned=$((unsigned + 1)); continue; }
  aws ecr describe-images --repository-name "nimba/${s}" --image-ids "imageTag=${d/:/-}.sig" >/dev/null 2>&1 || unsigned=$((unsigned + 1))
done
row M4 "prod images with a Chains signature in ECR (missing: ${unsigned})" "$([[ ${unsigned} == 0 ]] && echo OK || echo FAIL)"
row M4 "Kyverno verifies signatures in prod (Enforce)" "$([[ "$(occ get clusterpolicy nimba-prod-verify-signature -o jsonpath='{.spec.rules[0].verifyImages[0].failureAction}' 2>/dev/null)" == Enforce ]] && echo OK || echo NOT-ENFORCED)"
if central_ready 2>/dev/null; then
  pol="$(acs_api GET /v1/policies | jq -r '[.policies[] | select(.name | startswith("nimba - ")) | select(.disabled | not)] | length')"
  row M5 "ACS nimba policies enabled (${pol}/5)" "$([[ ${pol} == 5 ]] && echo OK || echo FAIL)"
  viol="$(acs_api GET "/v1/alerts?query=$(jq -rn '"Namespace:nimba-prod+Lifecycle Stage:DEPLOY+Violation State:ACTIVE" | @uri')" | jq '.alerts | length')"
  row M5 "active deploy-time violations in prod: ${viol}" "$([[ ${viol} == 0 ]] && echo OK || echo REVIEW)"
  row M9 "ACS runtime policy 'shell in prod pod' kills the pod" "$(acs_api GET /v1/policies | jq -e '.policies[] | select(.name == "nimba - prod: interactive shell in a pod") | select(.disabled | not)' >/dev/null && echo OK || echo FAIL)"
else
  row M5 "ACS Central" "NOT RUNNING"
fi
enforced="$(occ get clusterpolicy -o json 2>/dev/null | jq '[.items[] | select(.metadata.name | startswith("nimba-")) | .spec.rules[] | (.validate.failureAction // .verifyImages[0].failureAction)] | map(select(. == "Enforce")) | length')"
row M6 "Kyverno rules in Enforce: ${enforced:-0} (registry, digest, signature, pod security, resources, services)" "$([[ ${enforced:-0} -ge 6 ]] && echo OK || echo NOT-ENFORCED)"
pfail="$(occ -n nimba-prod get policyreports.wgpolicyk8s.io -o json 2>/dev/null | jq '[.items[].results[]? | select(.result == "fail")] | length')"
row M7 "Kyverno report: failed checks in prod: ${pfail:-?}" "$([[ ${pfail:-1} == 0 ]] && echo OK || echo REVIEW)"
np=0; for e in "${ENVS[@]}"; do occ -n "nimba-${e}" get networkpolicy default-deny-all >/dev/null 2>&1 && np=$((np + 1)); done
row M8 "default-deny NetworkPolicy in ${np}/3 environments" "$([[ ${np} == 3 ]] && echo OK || echo FAIL)"
row M8 "EgressFirewall in prod" "$(yes occ -n nimba-prod get egressfirewall default)"
cfail="$(occ -n openshift-compliance get compliancecheckresults.compliance.openshift.io -l compliance.openshift.io/check-status=FAIL --no-headers 2>/dev/null | wc -l)"
row M10 "Compliance Operator: failed node checks ${cfail} (details: .generated/compliance-report.md)" "$(occ -n openshift-compliance get compliancesuite nimba-node-compliance >/dev/null 2>&1 && echo REPORTED || echo NOT-RUN)"
printf '\n%s\n' "Threat control                                                         state"
printf '%s\n' "${rows[@]}"

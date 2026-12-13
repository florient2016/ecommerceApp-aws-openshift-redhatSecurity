#!/usr/bin/env bash
# Module 6. Kyverno admission policies on the nimba namespaces.
# Usage: 60-kyverno.sh audit    install, policies report only (first step, always)
#        60-kyverno.sh enforce  policies block (after the reports are clean)
source "$(dirname "$0")/lib.sh"
require aws oc jq helm
load_env
check_oc
mode="${1:-audit}"
case "${mode}" in audit) FAILURE_ACTION=Audit ;; enforce) FAILURE_ACTION=Enforce ;; *) die "usage: $0 audit|enforce" ;; esac
export FAILURE_ACTION

if ! helm status kyverno -n kyverno >/dev/null 2>&1; then
  log "Kyverno chart ${KYVERNO_CHART_VERSION}"
  helm repo add kyverno https://kyverno.github.io/kyverno/ >/dev/null 2>&1 || true
  helm repo update kyverno >/dev/null
  helm upgrade --install kyverno kyverno/kyverno -n kyverno --create-namespace \
    --version "${KYVERNO_CHART_VERSION}" -f "${DEPLOY_DIR}/kyverno/values.yaml" \
    --kubeconfig "${KUBE_FILE}" --wait --timeout 10m >/dev/null
fi
wait_for 300 "Kyverno admission controller ready" deploy_ready kyverno kyverno-admission-controller

render "${DEPLOY_DIR}/kyverno/ecr-pull.yaml.tpl" ACCOUNT_ID AWS_REGION | occ apply -f - >/dev/null
wait_for 180 "kyverno/nimba-ecr-pull synchronised" es_ready kyverno nimba-ecr-pull

[[ -s "${GEN_DIR}/cosign.pub" ]] || sm_get "${APP_NAME}/cicd/cosign" | jq -r '."cosign.pub"' > "${GEN_DIR}/cosign.pub"
COSIGN_PUB_INDENTED="$(sed 's/^/                      /' "${GEN_DIR}/cosign.pub")"
export COSIGN_PUB_INDENTED
for tpl in "${DEPLOY_DIR}"/kyverno/policies/*.yaml.tpl; do
  render "${tpl}" FAILURE_ACTION ECR_REGISTRY COSIGN_PUB_INDENTED
  echo "---"
done > "${GEN_DIR}/kyverno-policies.yaml"
occ apply -f "${GEN_DIR}/kyverno-policies.yaml" >/dev/null
policy_ready() { [[ "$(occ get clusterpolicy "$1" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}')" == "True" ]]; }
for p in $(occ get clusterpolicy -o name | grep '/nimba-' | cut -d/ -f2); do wait_for 120 "policy ${p} ready" policy_ready "${p}"; done
ok "Kyverno policies applied in ${FAILURE_ACTION} mode"

log "policy reports of the nimba namespaces (fail = would be blocked in Enforce)"
sleep 20
for e in "${ENVS[@]}"; do
  occ -n "nimba-${e}" get policyreports.wgpolicyk8s.io -o json 2>/dev/null \
    | jq -r --arg ns "nimba-${e}" '[.items[].results[]? | select(.result == "fail")] | group_by(.policy)[] | "  \($ns)  \(.[0].policy): \(length) fail"'
done
[[ "${mode}" == "audit" ]] && echo "When the reports show no 'fail' for prod: scripts/60-kyverno.sh enforce"

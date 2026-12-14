#!/usr/bin/env bash
# Module 5. The project policies in ACS:
#   - signature integration: the cosign public key of Tekton Chains;
#   - build:   fixable critical CVE -> the pipeline fails (roxctl image check);
#   - deploy:  unsigned image or fixable critical CVE in nimba-prod -> refused by the admission controller;
#   - runtime: shell in a prod pod -> pod killed; package manager at runtime -> alert.
# Idempotent: a policy that exists (same name) is updated.
source "$(dirname "$0")/lib.sh"
require oc jq curl
load_env
check_oc
central_ready || die "Central is not ready: scripts/50-acs.sh"
[[ -s "${GEN_DIR}/cosign.pub" ]] || sm_get "${APP_NAME}/cicd/cosign" | jq -r '."cosign.pub"' > "${GEN_DIR}/cosign.pub"

COSIGN_PUB_JSON="$(jq -Rs . < "${GEN_DIR}/cosign.pub" | sed 's/^"//; s/"$//')"
export COSIGN_PUB_JSON
body="$(render "${DEPLOY_DIR}/acs/signature-integration.json.tpl" COSIGN_PUB_JSON)"
id="$(acs_api GET /v1/signatureintegrations | jq -r '.integrations[]? | select(.name == "nimba-tekton-chains") | .id')"
if [[ -n "${id}" ]]; then
  acs_api PUT "/v1/signatureintegrations/${id}" "$(jq --arg id "${id}" '.id = $id' <<<"${body}")" >/dev/null
else
  id="$(acs_api POST /v1/signatureintegrations "${body}" | jq -r .id)"
fi
SIGNATURE_INTEGRATION_ID="${id}"
export SIGNATURE_INTEGRATION_ID
ok "signature integration nimba-tekton-chains: ${id}"

existing="$(acs_api GET '/v1/policies' | jq -c '[.policies[] | {name, id}]')"
for tpl in "${DEPLOY_DIR}"/acs/policies/*.json.tpl; do
  if grep -q 'SIGNATURE_INTEGRATION_ID' "${tpl}"; then
    body="$(render "${tpl}" SIGNATURE_INTEGRATION_ID)"
  else
    body="$(render "${tpl}")"
  fi
  name="$(jq -r .name <<<"${body}")"
  pid="$(jq -r --arg n "${name}" '.[] | select(.name == $n) | .id' <<<"${existing}")"
  if [[ -n "${pid}" ]]; then
    acs_api PUT "/v1/policies/${pid}" "$(jq --arg id "${pid}" '.id = $id' <<<"${body}")" >/dev/null
    ok "updated: ${name}"
  else
    acs_api POST /v1/policies "${body}" >/dev/null
    ok "created: ${name}"
  fi
done

log "what ACS thinks of the images running in prod right now"
acs_api GET "/v1/alerts?query=$(jq -rn --arg q 'Namespace:nimba-prod+Violation State:ACTIVE' '$q|@uri')" \
  | jq -r '.alerts[]? | "  \(.policy.name)  <-  \(.deployment.name)"' | sort -u | head -20
echo "Rebuild through the pipeline (now with the ACS check): scripts/42-build.sh all"

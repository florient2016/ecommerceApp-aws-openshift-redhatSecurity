#!/usr/bin/env bash
# Module 5. Red Hat Advanced Cluster Security, self-hosted and slimmed down to
# fit a 2 x m5.xlarge cluster: Central + Scanner V4 (one replica each) and the
# secured cluster services. dev and uat are paused first to make room.
source "$(dirname "$0")/lib.sh"
require aws oc jq curl
load_env
check_oc

log "making room: dev and uat paused until module 7 is done (scripts/env-resume.sh dev uat)"
pause_env dev
pause_env uat

install_operator rhacs-operator rhacs-operator all
occ create namespace "${ACS_NS}" --dry-run=client -o yaml | occ apply -f - >/dev/null
occ apply -f "${DEPLOY_DIR}/acs/central.yaml" >/dev/null
wait_for 1500 "ACS Central up (first start: 5 to 15 minutes, Scanner V4 downloads its vulnerability data)" central_ready
ok "Central: https://$(acs_host)  (user admin, password: oc -n ${ACS_NS} get secret central-htpasswd -o jsonpath='{.data.password}' | base64 -d)"

# Init bundle: the certificates the secured cluster uses to authenticate to Central.
if ! occ -n "${ACS_NS}" get secret sensor-tls >/dev/null 2>&1; then
  name="nimba-$(date -u +%Y%m%d%H%M%S)"
  acs_api POST /v1/cluster-init/init-bundles "$(jq -n --arg n "${name}" '{name:$n}')" \
    | jq -r .kubectlBundle | base64 -d | occ -n "${ACS_NS}" apply -f - >/dev/null
  ok "init bundle ${name} applied"
fi
export CLUSTER_NAME
render "${DEPLOY_DIR}/acs/securedcluster.yaml.tpl" CLUSTER_NAME | occ apply -f - >/dev/null
wait_for 900 "Sensor connected" deploy_ready "${ACS_NS}" sensor
wait_for 600 "admission controller ready" deploy_ready "${ACS_NS}" admission-control
cluster_healthy() { acs_api GET /v1/clusters | jq -e --arg c "${CLUSTER_NAME}" '.clusters[] | select(.name == $c) | select(.healthStatus.sensorHealthStatus == "HEALTHY")' >/dev/null; }
wait_for 600 "cluster ${CLUSTER_NAME} HEALTHY in Central" cluster_healthy

# Token for the pipeline: role "Continuous Integration" (image scan and check only).
if ! sm_field_set "${APP_NAME}/cicd/acs" ROX_API_TOKEN; then
  token="$(acs_api POST /v1/apitokens/generate "$(jq -n '{name:"nimba-tekton", roles:["Continuous Integration"]}')" | jq -r .token)"
  [[ -n "${token}" && "${token}" != null ]] || die "could not create the ACS API token"
  sm_put "${APP_NAME}/cicd/acs" "$(jq -n --arg t "${token}" '{ROX_API_TOKEN:$t, ROX_CENTRAL_ENDPOINT:"central.stackrox.svc:443"}')"
  ok "ACS API token stored in Secrets Manager nimba/cicd/acs"
fi
occ -n nimba-cicd create configmap acs-ca --from-literal=ca.pem="$(occ -n "${ACS_NS}" get secret central-tls -o jsonpath='{.data.ca\.pem}' | base64 -d)" \
  --dry-run=client -o yaml | occ apply -f - >/dev/null
occ -n nimba-cicd annotate externalsecret acs-api force-sync="$(date +%s)" --overwrite >/dev/null
wait_for 120 "nimba-cicd/acs-api synchronised" es_ready nimba-cicd acs-api

echo
occ adm top pods -n "${ACS_NS}" 2>/dev/null || true
echo "Next: scripts/55-acs-policies.sh"

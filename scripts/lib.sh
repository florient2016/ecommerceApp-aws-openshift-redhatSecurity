#!/usr/bin/env bash
# Shared helpers, sourced by every script.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TF_DIR="${REPO_ROOT}/terraform"
GEN_DIR="${REPO_ROOT}/.generated"
DEPLOY_DIR="${REPO_ROOT}/deploy"
APP_NAME="nimba"
# shellcheck disable=SC2034 # used by the scripts that source this file
ENVS=(dev uat prod)
# shellcheck disable=SC2034
SERVICES=(frontend catalog cart orders payment)
mkdir -p "${GEN_DIR}"

log()  { printf '\033[1;34m[%s]\033[0m %s\n' "$(date +%H:%M:%S)" "$*"; }
ok()   { printf '\033[1;32m[ OK ]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[WARN]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[FAIL]\033[0m %s\n' "$*" >&2; exit 1; }

# load_config: reads config/common.env, no AWS call.
# CONFIG_SUFFIX=".example" reads the example file (used by scripts/lint.sh).
load_config() {
  local cfg="${REPO_ROOT}/config/common.env${CONFIG_SUFFIX:-}"
  [[ -f "${cfg}" ]] || die "config/common.env missing: cp config/common.env.example config/common.env"
  # shellcheck source=/dev/null
  source "${cfg}"
  : "${OWNER:?}" "${CLUSTER_NAME:?}" "${AWS_REGION:?}" "${KUBE_FILE:?}"
  : "${GIT_REPO_URL:?}" "${GIT_BRANCH:?}" "${GITHUB_USER:?}"
  KYVERNO_CHART_VERSION="${KYVERNO_CHART_VERSION:-3.8.2}"
  CONTAINER_TOOL="${CONTAINER_TOOL:-podman}"
  export OWNER CLUSTER_NAME AWS_REGION KUBE_FILE GIT_REPO_URL GIT_BRANCH GITHUB_USER KYVERNO_CHART_VERSION CONTAINER_TOOL
  export AWS_DEFAULT_REGION="${AWS_REGION}"
}

# load_env: load_config + AWS identity and the names derived from the account.
load_env() {
  load_config
  ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)" || die "no AWS session (aws sso login / aws configure)"
  STATE_BUCKET="${APP_NAME}-tfstate-${ACCOUNT_ID}-${AWS_REGION}"
  ECR_REGISTRY="${ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com"
  export ACCOUNT_ID STATE_BUCKET ECR_REGISTRY
}

require() {
  local missing=0 c
  for c in "$@"; do
    command -v "$c" >/dev/null 2>&1 || { warn "missing command: $c"; missing=1; }
  done
  [[ ${missing} -eq 0 ]] || die "install the missing tools first (scripts/install-prereqs.sh)"
}

confirm() {
  [[ "${AUTO_APPROVE:-false}" == "true" ]] && return 0
  local answer
  read -r -p "$1 [y/N] " answer
  [[ "${answer}" =~ ^[yYoO] ]]
}

# wait_for <timeout-s> <description> <command...>: retries every 10 s.
wait_for() {
  local timeout="$1" desc="$2" start=${SECONDS}
  shift 2
  until "$@" >/dev/null 2>&1; do
    (( SECONDS - start > timeout )) && die "timeout after ${timeout}s: ${desc}"
    sleep 10
  done
  ok "${desc} ($(( SECONDS - start ))s)"
}

# render <template> <VAR...>: replaces ${VAR} by its value, only for the listed
# variables, and refuses to output a manifest with a placeholder left.
render() {
  local file="$1" content v
  shift
  content="$(<"${file}")"
  for v in "$@"; do
    [[ -n "${!v-}" ]] || die "render ${file##*/}: variable ${v} is empty"
    content="${content//"\${${v}}"/${!v}}"
  done
  if grep -qE '\$\{[A-Z_]+\}' <<<"${content}"; then
    die "unresolved placeholder in ${file}: $(grep -oE '\$\{[A-Z_]+\}' <<<"${content}" | sort -u | tr '\n' ' ')"
  fi
  printf '%s\n' "${content}"
}

# ------------------------------------------------------------------ cluster

# occ <args>: oc on the project kubeconfig, never on the default one.
occ() { oc --kubeconfig "${KUBE_FILE}" "$@"; }

discover_cluster() {
  local out="${GEN_DIR}/cluster.json"
  rosa describe cluster -c "${CLUSTER_NAME}" -o json > "${out}" 2>/dev/null || { rm -f "${out}"; return 1; }
  [[ "$(jq -r '.hypershift.enabled // false' "${out}")" == "true" ]] || warn "${CLUSTER_NAME} is not a ROSA HCP cluster: this project was written for HCP"
  [[ "$(jq -r '.region.id' "${out}")" == "${AWS_REGION}" ]] || die "${CLUSTER_NAME} is not in ${AWS_REGION} (config/common.env)"
  [[ "$(jq -r '.aws.sts.oidc_endpoint_url // empty' "${out}")" != "" ]] || die "${CLUSTER_NAME} has no STS OIDC endpoint: STS mode is required"
}

oidc_endpoint() { jq -r '.aws.sts.oidc_endpoint_url' "${GEN_DIR}/cluster.json" | sed 's|^https://||; s|/$||'; }
private_subnets_json() { jq -c '[.aws.subnet_ids[]?] // []' "${GEN_DIR}/cluster.json"; }

# check_oc: the kubeconfig must work and point to CLUSTER_NAME.
check_oc() {
  [[ -f "${KUBE_FILE}" ]] || die "${KUBE_FILE} missing: KUBECONFIG=${KUBE_FILE} oc login <api-url of ${CLUSTER_NAME}>"
  occ whoami >/dev/null 2>&1 || die "OpenShift session expired: KUBECONFIG=${KUBE_FILE} oc login <api-url>"
  [[ -f "${GEN_DIR}/cluster.json" ]] || discover_cluster || die "cluster ${CLUSTER_NAME} not found in ROSA (rosa login?)"
  local want have
  want="$(jq -r '.api.url' "${GEN_DIR}/cluster.json")"
  have="$(occ whoami --show-server)"
  [[ "${want%/}" == "${have%/}" ]] || die "${KUBE_FILE} points to ${have}, but ${CLUSTER_NAME} is ${want}"
}

# install_operator <namespace> <package> <own|all|global>
#   own    : namespace + OperatorGroup watching that namespace only
#   all    : namespace + OperatorGroup watching all namespaces
#   global : subscription in openshift-operators
install_operator() {
  local ns="$1" pkg="$2" mode="$3" channel
  channel="$(occ get packagemanifest "${pkg}" -n openshift-marketplace -o jsonpath='{.status.defaultChannel}' 2>/dev/null)"
  [[ -n "${channel}" ]] || die "operator ${pkg} not found in the catalog"
  if csv_succeeded "${ns}" "${pkg}"; then ok "operator ${pkg} already installed"; return 0; fi
  log "operator ${pkg}, channel ${channel}"
  export OPERATOR_NS="${ns}" OPERATOR_PKG="${pkg}" OPERATOR_CHANNEL="${channel}"
  case "${mode}" in
    own)    OPERATOR_TARGETS="[\"${ns}\"]" render "${DEPLOY_DIR}/operator.yaml.tpl" OPERATOR_NS OPERATOR_PKG OPERATOR_CHANNEL OPERATOR_TARGETS | occ apply -f - >/dev/null ;;
    all)    OPERATOR_TARGETS="[]" render "${DEPLOY_DIR}/operator.yaml.tpl" OPERATOR_NS OPERATOR_PKG OPERATOR_CHANNEL OPERATOR_TARGETS | occ apply -f - >/dev/null ;;
    global) render "${DEPLOY_DIR}/subscription-global.yaml.tpl" OPERATOR_PKG OPERATOR_CHANNEL | occ apply -f - >/dev/null ;;
    *) die "install_operator: mode ${mode}" ;;
  esac
  wait_for 900 "${pkg} installed" csv_succeeded "${ns}" "${pkg}"
}

csv_succeeded() {
  local csv
  csv="$(occ -n "$1" get subscription.operators.coreos.com "$2" -o jsonpath='{.status.installedCSV}' 2>/dev/null)"
  [[ -n "${csv}" ]] && [[ "$(occ -n "$1" get csv "${csv}" -o jsonpath='{.status.phase}' 2>/dev/null)" == "Succeeded" ]]
}

# es_ready <namespace> <externalsecret>
es_ready() {
  [[ "$(occ -n "$1" get externalsecret "$2" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null)" == "True" ]]
}

deploy_ready() {
  local want have
  want="$(occ -n "$1" get deploy "$2" -o jsonpath='{.spec.replicas}' 2>/dev/null)"
  have="$(occ -n "$1" get deploy "$2" -o jsonpath='{.status.availableReplicas}' 2>/dev/null)"
  [[ -n "${want}" && "${want}" == "${have:-0}" ]]
}

# ------------------------------------------------------------------ Terraform

bootstrap_state_bucket() {
  local stack="${TF_DIR}/00-bootstrap"
  log "Bootstrap: state bucket ${STATE_BUCKET}"
  jq -n --arg owner "${OWNER}" --arg region "${AWS_REGION}" '{owner:$owner, aws_region:$region}' > "${GEN_DIR}/bootstrap.tfvars.json"
  terraform -chdir="${stack}" init -input=false >/dev/null
  terraform -chdir="${stack}" apply -input=false -auto-approve -var-file="${GEN_DIR}/bootstrap.tfvars.json"
  local _
  for _ in $(seq 1 12); do
    aws s3api head-bucket --bucket "${STATE_BUCKET}" >/dev/null 2>&1 && break
    sleep 5
  done
  ok "state bucket: ${STATE_BUCKET}"
}

tf_init() {
  local stack="$1"
  aws s3api head-bucket --bucket "${STATE_BUCKET}" >/dev/null 2>&1 || bootstrap_state_bucket
  terraform -chdir="${TF_DIR}/${stack}" init -input=false -reconfigure \
    -backend-config="bucket=${STATE_BUCKET}" \
    -backend-config="key=${APP_NAME}/${stack}/terraform.tfstate" \
    -backend-config="region=${AWS_REGION}" \
    -backend-config="encrypt=true" \
    -backend-config="use_lockfile=true" >/dev/null
}

# infra <jq path>: a value of the Terraform outputs saved by 10-infra.sh.
infra() {
  [[ -f "${GEN_DIR}/infra.json" ]] || die ".generated/infra.json missing: run scripts/10-infra.sh first"
  jq -r "${1} // empty" "${GEN_DIR}/infra.json"
}

# ------------------------------------------------------------------ Secrets Manager

# sm_get <name>: the JSON document of a secret.
sm_get() { aws secretsmanager get-secret-value --secret-id "$1" --query SecretString --output text; }
# sm_has_value <name>: true when the secret has a current value.
sm_has_value() { aws secretsmanager get-secret-value --secret-id "$1" --query VersionId --output text >/dev/null 2>&1; }
# sm_field_set <name> <field>: true when the secret's JSON has a non-empty field.
# Writing '{}' to a secret therefore asks the scripts to generate it again.
sm_field_set() { sm_get "$1" 2>/dev/null | jq -e --arg f "$2" '.[$f] // empty | length > 0' >/dev/null 2>&1; }
# sm_put <name> <json>: new version of an existing secret (created by Terraform).
sm_put() { aws secretsmanager put-secret-value --secret-id "$1" --secret-string "$2" >/dev/null; }

# ------------------------------------------------------------------ GitOps repository

# personalize_repo: writes the account, the region and the VPC CIDR into the
# manifests that Argo CD reads from Git (they ship with 000000000000, us-east-1
# and 10.0.0.0/16). Idempotent. Prints the files it changed.
personalize_repo() {
  local cidr f
  cidr="$(infra '.vpc_cidr.value')"
  while IFS= read -r f; do
    sed -i.bak \
      -e "s/000000000000/${ACCOUNT_ID}/g" \
      -e "s/us-east-1/${AWS_REGION}/g" \
      -e "s|10\.0\.0\.0/16|${cidr}|g" "${f}"
    if cmp -s "${f}" "${f}.bak"; then rm -f "${f}.bak"; else rm -f "${f}.bak"; echo "${f#"${REPO_ROOT}"/}"; fi
  done < <(find "${DEPLOY_DIR}/app" "${DEPLOY_DIR}/cicd" -name '*.yaml' -type f)
}

# git_push_changes <message> <paths...>: commits and pushes to the fork Argo CD reads.
git_push_changes() {
  local msg="$1"
  shift
  git -C "${REPO_ROOT}" add -- "$@"
  if git -C "${REPO_ROOT}" diff --cached --quiet; then ok "Git: nothing to commit"; return 0; fi
  git -C "${REPO_ROOT}" commit -q -m "${msg}"
  git -C "${REPO_ROOT}" push -q origin "HEAD:${GIT_BRANCH}"
  ok "Git: pushed \"${msg}\""
}

# overlay_digest <env> <service>: digest currently declared for the service.
overlay_digest() {
  awk -v svc="$2" '
    $1 == "-" && $2 == "name:" { cur = $3 }
    cur == svc && $1 == "digest:" { print $2; exit }' "${DEPLOY_DIR}/app/overlays/$1/kustomization.yaml"
}

# set_overlay_digest <env> <service> <digest>
set_overlay_digest() {
  python3 - "${DEPLOY_DIR}/app/overlays/$1/kustomization.yaml" "$2" "$3" <<'PY'
import re, sys
path, service, digest = sys.argv[1:4]
text = open(path).read()
pattern = re.compile(r"(- name: %s\n\s+newName: [^\n]+\n\s+digest: )sha256:[0-9a-f]{64}" % re.escape(service))
new, n = pattern.subn(lambda m: m.group(1) + digest, text)
if n != 1:
    sys.exit(f"image {service} not found in {path}")
open(path, "w").write(new)
PY
}

# argocd_synced <app>: Synced and Healthy.
argocd_synced() {
  [[ "$(occ -n openshift-gitops get applications.argoproj.io "$1" -o jsonpath='{.status.sync.status}/{.status.health.status}' 2>/dev/null)" == "Synced/Healthy" ]]
}

# ------------------------------------------------------------------ ACS

ACS_NS="stackrox"
acs_host() { occ -n "${ACS_NS}" get route central -o jsonpath='{.spec.host}'; }
acs_password() { occ -n "${ACS_NS}" get secret central-htpasswd -o jsonpath='{.data.password}' | base64 -d; }

# acs_api <method> <path> [json-body]: Central REST API as admin, through the route.
acs_api() {
  local method="$1" path="$2" body="${3:-}"
  local args=(-sS --fail-with-body -k -u "admin:$(acs_password)" -X "${method}" "https://$(acs_host)${path}")
  [[ -n "${body}" ]] && args+=(-H 'Content-Type: application/json' --data "${body}")
  curl "${args[@]}"
}

central_ready() {
  [[ "$(occ -n "${ACS_NS}" get central stackrox-central-services -o jsonpath='{.status.conditions[?(@.type=="Deployed")].status}' 2>/dev/null)" == "True" ]] \
    && deploy_ready "${ACS_NS}" central && acs_api GET /v1/ping >/dev/null 2>&1
}

# ------------------------------------------------------------------ database

# run_sql_job <name> <sql-file>: runs SQL on RDS as the master user, from a
# short-lived Job inside the cluster (RDS is private). The master password is
# read from the secret RDS manages, put in a Secret for the duration of the Job,
# and deleted with the namespace.
run_sql_job() {
  local name="$1" sql="$2" ns="${APP_NAME}-bootstrap" master host
  master="$(aws secretsmanager get-secret-value --secret-id "$(infra '.rds_master_secret_arn.value')" --query SecretString --output text)"
  host="$(infra '.rds_address.value')"
  occ create namespace "${ns}" --dry-run=client -o yaml | occ apply -f - >/dev/null
  occ -n "${ns}" create secret generic "${name}" \
    --from-literal=PGUSER="$(jq -r .username <<<"${master}")" \
    --from-literal=PGPASSWORD="$(jq -r .password <<<"${master}")" \
    --from-file=init.sql="${sql}" --dry-run=client -o yaml | occ apply -f - >/dev/null
  occ -n "${ns}" delete job "${name}" --ignore-not-found >/dev/null
  cat <<YAML | occ apply -f - >/dev/null
apiVersion: batch/v1
kind: Job
metadata:
  name: ${name}
  namespace: ${ns}
spec:
  backoffLimit: 2
  ttlSecondsAfterFinished: 600
  template:
    spec:
      restartPolicy: Never
      securityContext:
        runAsNonRoot: true
        seccompProfile: { type: RuntimeDefault }
      containers:
        - name: psql
          image: registry.redhat.io/rhel9/postgresql-16:latest
          command: ["psql", "-v", "ON_ERROR_STOP=1", "-f", "/sql/init.sql"]
          env:
            - { name: PGHOST, value: "${host}" }
            - { name: PGDATABASE, value: postgres }
            - { name: PGSSLMODE, value: require }
          envFrom:
            - secretRef: { name: ${name} }
          securityContext:
            allowPrivilegeEscalation: false
            capabilities: { drop: ["ALL"] }
          resources:
            requests: { cpu: 20m, memory: 64Mi }
            limits: { memory: 128Mi }
          volumeMounts:
            - { name: sql, mountPath: /sql }
      volumes:
        - name: sql
          secret:
            secretName: ${name}
            items: [{ key: init.sql, path: init.sql }]
YAML
  if ! occ -n "${ns}" wait --for=condition=complete "job/${name}" --timeout=300s >/dev/null 2>&1; then
    occ -n "${ns}" logs "job/${name}" --tail=30 >&2 || true
    occ delete namespace "${ns}" --wait=false >/dev/null
    die "SQL job ${name} failed"
  fi
  occ -n "${ns}" logs "job/${name}" | sed 's/^/  psql: /'
  occ delete namespace "${ns}" --wait=false >/dev/null
  ok "SQL job ${name} done (namespace ${ns} and its secret deleted)"
}

# sql_quote <text>: single-quoted SQL literal.
sql_quote() { printf "'%s'" "${1//\'/\'\'}"; }

# ------------------------------------------------------------------ environments

# pause_env <env>: stops Argo CD auto-sync and scales the environment to zero,
# to free CPU and memory (ACS modules). resume_env does the opposite.
pause_env() {
  local e="$1"
  if occ -n openshift-gitops get applications.argoproj.io "nimba-${e}" >/dev/null 2>&1; then
    occ -n openshift-gitops patch applications.argoproj.io "nimba-${e}" --type merge -p '{"spec":{"syncPolicy":{"automated":null}}}' >/dev/null
  fi
  occ -n "nimba-${e}" scale deploy --all --replicas=0 >/dev/null 2>&1 || true
  ok "nimba-${e} paused (auto-sync off, 0 pod)"
}

resume_env() {
  local e="$1"
  if occ -n openshift-gitops get applications.argoproj.io "nimba-${e}" >/dev/null 2>&1; then
    occ -n openshift-gitops patch applications.argoproj.io "nimba-${e}" --type merge \
      -p '{"spec":{"syncPolicy":{"automated":{"prune":true,"selfHeal":true}}}}' >/dev/null
    ok "nimba-${e} resumed (Argo CD restores the replicas from Git)"
  else
    occ -n "nimba-${e}" scale deploy --all --replicas=1 >/dev/null 2>&1 || true
    ok "nimba-${e} resumed"
  fi
}

# drill_pod <namespace> <name> <image> [privileged]: a pod manifest that passes
# every rule except the one under test.
drill_pod() {
  local ns="$1" name="$2" image="$3" priv="${4:-}"
  local sc='{ allowPrivilegeEscalation: false, runAsNonRoot: true, capabilities: { drop: ["ALL"] }, seccompProfile: { type: RuntimeDefault } }'
  [[ "${priv}" == "privileged" ]] && sc='{ privileged: true, runAsUser: 0 }'
  cat <<YAML
apiVersion: v1
kind: Pod
metadata:
  name: ${name}
  namespace: ${ns}
  labels: { app.kubernetes.io/name: drill, app.kubernetes.io/part-of: nimba-shop }
spec:
  containers:
    - name: drill
      image: "${image}"
      securityContext: ${sc}
      resources:
        requests: { cpu: 10m, memory: 32Mi }
        limits: { memory: 64Mi }
YAML
}

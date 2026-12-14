#!/usr/bin/env bash
# Removes everything this project created, and nothing else:
#   cluster: Argo CD applications, nimba namespaces, ACS, Kyverno, Compliance
#            Operator scans, the Chains signing secret;
#   AWS:     the Terraform stack (RDS, Redis, SQS, ECR with its images, KMS key
#            scheduled for deletion in 7 days, secrets, IAM roles), the IAM user of module 2.
# Kept: the cluster itself, the OpenShift GitOps / Pipelines / External Secrets
# operators (shared platform; --operators removes External Secrets and Compliance),
# and the Terraform state bucket (--with-state deletes it too).
source "$(dirname "$0")/lib.sh"
require aws oc jq terraform
load_env
with_state=false; operators=false
for a in "$@"; do
  case "${a}" in --with-state) with_state=true ;; --operators) operators=true ;; *) die "unknown option ${a}" ;; esac
done
confirm "Destroy the Nimba Shop platform (cluster objects + AWS resources) in ${ACCOUNT_ID}/${AWS_REGION}?" || die "aborted"

if check_oc 2>/dev/null; then
  log "Argo CD applications (cascade delete of the nimba namespaces' content)"
  for e in "${ENVS[@]}"; do
    occ -n openshift-gitops delete applications.argoproj.io "nimba-${e}" --ignore-not-found --wait=true --timeout=300s >/dev/null || true
  done
  occ -n openshift-gitops delete appprojects.argoproj.io nimba --ignore-not-found >/dev/null || true
  occ delete -f "${DEPLOY_DIR}/gitops/rbac.yaml" --ignore-not-found >/dev/null 2>&1 || true

  log "Kyverno"
  occ get clusterpolicy -o name 2>/dev/null | grep '/nimba-' | xargs -r oc --kubeconfig "${KUBE_FILE}" delete >/dev/null 2>&1 || true
  if command -v helm >/dev/null 2>&1 && helm status kyverno -n kyverno --kubeconfig "${KUBE_FILE}" >/dev/null 2>&1; then
    helm uninstall kyverno -n kyverno --kubeconfig "${KUBE_FILE}" --wait >/dev/null || true
  fi
  occ delete validatingwebhookconfiguration,mutatingwebhookconfiguration -l webhook.kyverno.io/managed-by=kyverno --ignore-not-found >/dev/null 2>&1 || true
  occ delete namespace kyverno --ignore-not-found --wait=false >/dev/null

  log "ACS"
  occ -n stackrox delete securedcluster --all --ignore-not-found --wait=true --timeout=300s >/dev/null 2>&1 || true
  occ -n stackrox delete central --all --ignore-not-found --wait=true --timeout=300s >/dev/null 2>&1 || true
  occ delete namespace stackrox --ignore-not-found --wait=false >/dev/null
  occ -n rhacs-operator delete subscription.operators.coreos.com rhacs-operator --ignore-not-found >/dev/null 2>&1 || true
  occ -n rhacs-operator delete csv --all >/dev/null 2>&1 || true
  occ delete namespace rhacs-operator --ignore-not-found --wait=false >/dev/null

  log "Compliance Operator scans"
  occ -n openshift-compliance delete scansettingbinding nimba-node-compliance --ignore-not-found >/dev/null 2>&1 || true
  occ -n openshift-compliance delete scansetting nimba-weekly --ignore-not-found >/dev/null 2>&1 || true

  log "Tekton Chains signing key (the TektonConfig chain settings are kept)"
  occ delete -f "${DEPLOY_DIR}/cicd/chains/signing.yaml" --ignore-not-found >/dev/null 2>&1 || true

  log "namespaces"
  for ns in nimba-dev nimba-uat nimba-prod nimba-cicd nimba-naive nimba-bootstrap; do
    occ delete namespace "${ns}" --ignore-not-found --wait=false >/dev/null
  done
  gone() { ! occ get namespace nimba-dev nimba-uat nimba-prod nimba-cicd >/dev/null 2>&1; }
  wait_for 600 "nimba namespaces deleted" gone || true

  if ${operators}; then
    log "operators: Compliance, External Secrets"
    occ -n openshift-compliance delete subscription.operators.coreos.com compliance-operator --ignore-not-found >/dev/null 2>&1 || true
    occ -n openshift-compliance delete csv --all >/dev/null 2>&1 || true
    occ delete namespace openshift-compliance --ignore-not-found --wait=false >/dev/null
    occ delete externalsecretsconfig cluster --ignore-not-found >/dev/null 2>&1 || true
    occ -n external-secrets-operator delete subscription.operators.coreos.com openshift-external-secrets-operator --ignore-not-found >/dev/null 2>&1 || true
    occ -n external-secrets-operator delete csv --all >/dev/null 2>&1 || true
    occ delete namespace external-secrets-operator external-secrets --ignore-not-found --wait=false >/dev/null
  fi
else
  warn "cluster not reachable: cluster objects skipped (AWS resources are still deleted)"
fi

log "IAM user of module 2"
if aws iam get-user --user-name nimba-naive >/dev/null 2>&1; then
  for k in $(aws iam list-access-keys --user-name nimba-naive --query 'AccessKeyMetadata[].AccessKeyId' --output text); do
    aws iam delete-access-key --user-name nimba-naive --access-key-id "${k}"
  done
  aws iam delete-user-policy --user-name nimba-naive --policy-name sqs-dev 2>/dev/null || true
  aws iam delete-user --user-name nimba-naive
fi

log "Terraform: AWS services"
if aws s3api head-bucket --bucket "${STATE_BUCKET}" >/dev/null 2>&1; then
  [[ -f "${GEN_DIR}/infra.tfvars.json" ]] || die ".generated/infra.tfvars.json missing: run scripts/10-infra.sh once to recreate it, then destroy"
  tf_init 10-aws-services
  terraform -chdir="${TF_DIR}/10-aws-services" destroy -input=false -auto-approve -var-file="${GEN_DIR}/infra.tfvars.json"
  if ${with_state}; then
    jq -n --arg owner "${OWNER}" --arg region "${AWS_REGION}" '{owner:$owner, aws_region:$region}' > "${GEN_DIR}/bootstrap.tfvars.json"
    terraform -chdir="${TF_DIR}/00-bootstrap" init -input=false >/dev/null
    terraform -chdir="${TF_DIR}/00-bootstrap" destroy -input=false -auto-approve -var-file="${GEN_DIR}/bootstrap.tfvars.json"
  fi
fi
rm -f "${GEN_DIR}/infra.json" "${GEN_DIR}/cosign.pub" "${GEN_DIR}/naive-tag"
ok "destroyed. Check: scripts/check-leftovers.sh"

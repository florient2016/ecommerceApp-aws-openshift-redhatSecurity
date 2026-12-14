#!/usr/bin/env bash
# Module 3. Secrets done right: External Secrets Operator reads AWS Secrets
# Manager with an IAM role per service account (no AWS key), the AWS access key
# of module 2 is destroyed, and nimba-dev runs the same images without a single
# password in a manifest.
source "$(dirname "$0")/lib.sh"
require aws oc jq python3
load_env
check_oc

install_operator external-secrets-operator openshift-external-secrets-operator all
occ apply -f "${DEPLOY_DIR}/platform/external-secrets-config.yaml" >/dev/null
wait_for 600 "External Secrets controller running" deploy_ready external-secrets external-secrets

log "application namespaces"
occ apply -f "${DEPLOY_DIR}/platform/namespaces.yaml" >/dev/null

log "the manifests get your account, region and VPC CIDR"
personalize_repo | sed 's/^/  changed: /'

# Same images as module 2 (unsigned, they come from a laptop): only the way the
# secrets reach them changes in this module. Module 4 replaces them.
tag="$(cat "${GEN_DIR}/naive-tag" 2>/dev/null || true)"
if [[ -n "${tag}" ]] && [[ "$(overlay_digest dev catalog)" == sha256:000000* ]]; then
  for s in "${SERVICES[@]}"; do
    d="$(aws ecr describe-images --repository-name "nimba/${s}" --image-ids "imageTag=${tag}" --query 'imageDetails[0].imageDigest' --output text)"
    set_overlay_digest dev "${s}" "${d}"
  done
  ok "overlay dev: digests of the ${tag} images"
fi

log "nimba-dev, deployed from deploy/app/overlays/dev (Argo CD takes over in module 4)"
occ apply -k "${DEPLOY_DIR}/app/overlays/dev" >/dev/null
for es in catalog-db orders-db redis payment nimba-ecr-pull; do
  wait_for 180 "ExternalSecret ${es} synchronised" es_ready nimba-dev "${es}"
done
for s in "${SERVICES[@]}"; do wait_for 300 "nimba-dev/${s} ready" deploy_ready nimba-dev "${s}"; done

log "module 2 clean-up: the naive namespace and the AWS access key"
occ delete namespace "${APP_NAME}-naive" --ignore-not-found --wait=false >/dev/null
if aws iam get-user --user-name "${APP_NAME}-naive" >/dev/null 2>&1; then
  for k in $(aws iam list-access-keys --user-name "${APP_NAME}-naive" --query 'AccessKeyMetadata[].AccessKeyId' --output text); do
    aws iam delete-access-key --user-name "${APP_NAME}-naive" --access-key-id "${k}"
  done
  aws iam delete-user-policy --user-name "${APP_NAME}-naive" --policy-name sqs-dev 2>/dev/null || true
  aws iam delete-user --user-name "${APP_NAME}-naive"
  ok "IAM user ${APP_NAME}-naive and its access key deleted"
fi
rm -rf "${GEN_DIR}/naive"

cat <<TXT

$(printf '\033[1;32m')What changed$(printf '\033[0m')
  - Git contains no password: $(git -C "${REPO_ROOT}" grep -nE 'DB_PASSWORD=|AWS_SECRET_ACCESS_KEY=' -- deploy app | wc -l) match for DB_PASSWORD= / AWS_SECRET_ACCESS_KEY= in deploy/ and app/
  - the secret in the cluster is owned by an ExternalSecret:
      $(occ -n nimba-dev get secret catalog-db -o jsonpath='{.metadata.ownerReferences[0].kind}/{.metadata.ownerReferences[0].name}')
  - orders gets temporary AWS credentials from its role, no key:
      $(occ -n nimba-dev exec deploy/orders -- printenv AWS_ROLE_ARN)
  - the ECR pull secret is renewed every 8 hours by the operator:
      $(occ -n nimba-dev get externalsecret nimba-ecr-pull -o jsonpath='refreshed {.status.refreshTime}')
Next: scripts/35-rotate-db-password.sh dev catalog, then module 4 (scripts/40-cicd.sh).
TXT

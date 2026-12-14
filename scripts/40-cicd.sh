#!/usr/bin/env bash
# Module 4. The secure supply chain:
#   OpenShift Pipelines builds each service in the cluster and pushes to ECR,
#   Tekton Chains signs the image and its SLSA provenance with a cosign key kept
#   in Secrets Manager, and OpenShift GitOps (Argo CD) deploys from Git.
# Requires: a clone of YOUR fork of this repository (GIT_REPO_URL), with push rights.
source "$(dirname "$0")/lib.sh"
require aws oc jq git cosign openssl python3
load_env
check_oc
[[ "$(git -C "${REPO_ROOT}" remote get-url origin 2>/dev/null)" == "${GIT_REPO_URL%.git}"* ]] \
  || die "this clone's origin is not GIT_REPO_URL (${GIT_REPO_URL}): clone your fork and run from it"

install_operator openshift-operators openshift-pipelines-operator-rh global
install_operator openshift-operators openshift-gitops-operator global
wait_for 600 "TektonConfig ready" bash -c "[[ \"\$(oc --kubeconfig '${KUBE_FILE}' get tektonconfig config -o jsonpath='{.status.conditions[?(@.type==\"Ready\")].status}')\" == True ]]"
wait_for 600 "Argo CD ready" deploy_ready openshift-gitops openshift-gitops-server

# ---- signing key: generated once, kept in Secrets Manager only
if ! sm_field_set "${APP_NAME}/cicd/cosign" cosign.key; then
  log "cosign key pair (stored in Secrets Manager nimba/cicd/cosign, never on disk after this step)"
  tmp="$(mktemp -d)"
  trap 'rm -rf "${tmp}"' EXIT
  COSIGN_PASSWORD="$(openssl rand -hex 24)"
  export COSIGN_PASSWORD
  (cd "${tmp}" && cosign generate-key-pair >/dev/null 2>&1)
  sm_put "${APP_NAME}/cicd/cosign" "$(jq -n --rawfile k "${tmp}/cosign.key" --rawfile p "${tmp}/cosign.pub" --arg pw "${COSIGN_PASSWORD}" \
    '{"cosign.key":$k, "cosign.pub":$p, "cosign.password":$pw}')"
  rm -rf "${tmp}"
  unset COSIGN_PASSWORD
fi
sm_get "${APP_NAME}/cicd/cosign" | jq -r '."cosign.pub"' > "${GEN_DIR}/cosign.pub"
ok "public key: .generated/cosign.pub (the only part of the key pair outside AWS and openshift-pipelines)"

# ---- GitHub token, for the pipeline to commit image digests
if ! sm_field_set "${APP_NAME}/cicd/github" token; then
  token="${GITHUB_TOKEN:-}"
  if [[ -z "${token}" ]]; then
    echo "A GitHub token with write access to ${GIT_REPO_URL} (fine-grained: Contents read/write on that repository only)."
    read -r -s -p "GitHub token: " token; echo
  fi
  [[ -n "${token}" ]] || die "no GitHub token"
  sm_put "${APP_NAME}/cicd/github" "$(jq -n --arg u "${GITHUB_USER}" --arg t "${token}" '{username:$u, token:$t}')"
  ok "GitHub token stored in Secrets Manager nimba/cicd/github"
fi

log "Tekton Chains: in-toto provenance + signature, stored in ECR next to the image"
occ patch tektonconfig config --type merge --patch-file "${DEPLOY_DIR}/cicd/chains/tektonconfig-patch.json" >/dev/null
personalize_repo | sed 's/^/  changed: /'
occ apply -f "${DEPLOY_DIR}/cicd/chains/signing.yaml" >/dev/null
wait_for 180 "openshift-pipelines/signing-secrets synchronised" es_ready openshift-pipelines signing-secrets
occ -n openshift-pipelines rollout restart deploy/tekton-chains-controller >/dev/null 2>&1 || true

log "nimba-cicd: secrets, tasks, pipeline"
occ apply -f "${DEPLOY_DIR}/platform/namespaces.yaml" >/dev/null
occ apply -k "${DEPLOY_DIR}/cicd" >/dev/null
for es in github nimba-ecr-push; do wait_for 180 "ExternalSecret nimba-cicd/${es}" es_ready nimba-cicd "${es}"; done
wait_for 120 "service account pipeline created by OpenShift Pipelines" occ -n nimba-cicd get sa pipeline
occ -n nimba-cicd secrets link pipeline nimba-ecr-push --for=pull,mount

log "Argo CD: smaller footprint, rights on the nimba namespaces, project and dev application"
occ -n openshift-gitops patch argocd openshift-gitops --type merge --patch-file "${DEPLOY_DIR}/gitops/argocd-resources.json" >/dev/null
occ apply -f "${DEPLOY_DIR}/gitops/rbac.yaml" >/dev/null

# The repository Argo CD reads must contain your account, region and digests.
git_push_changes "personalize manifests for account ${ACCOUNT_ID} (${AWS_REGION})" deploy/app deploy/cicd
render "${DEPLOY_DIR}/gitops/appproject.yaml.tpl" GIT_REPO_URL | occ apply -f - >/dev/null
ENVIRONMENT=dev render "${DEPLOY_DIR}/gitops/application.yaml.tpl" GIT_REPO_URL GIT_BRANCH ENVIRONMENT | occ apply -f - >/dev/null
wait_for 600 "Argo CD application nimba-dev Synced/Healthy" argocd_synced nimba-dev

cat <<TXT

Next: build the five services in the cluster (one at a time, the cluster is small):
  scripts/42-build.sh all
Each build pushes nimba/<service>:<commit>, Chains signs it, and the pipeline
commits the new digest to deploy/app/overlays/dev: Argo CD deploys it.
Argo CD console: https://$(occ -n openshift-gitops get route openshift-gitops-server -o jsonpath='{.spec.host}')
TXT

#!/usr/bin/env bash
# Module 4. Promotion: copies the image digests of one environment to the next
# one in Git. Nothing is rebuilt: uat and prod run, bit for bit, what was tested
# before. In a team this is a pull request, reviewed and approved.
# Usage: 45-promote.sh dev uat | uat prod
source "$(dirname "$0")/lib.sh"
require oc git python3
load_env
check_oc
from="${1:-}"; to="${2:-}"
[[ "${from}/${to}" == "dev/uat" || "${from}/${to}" == "uat/prod" ]] || die "usage: $0 dev uat | uat prod"

git -C "${REPO_ROOT}" pull -q --rebase origin "${GIT_BRANCH}"
for s in "${SERVICES[@]}"; do
  d="$(overlay_digest "${from}" "${s}")"
  [[ "${d}" != sha256:000000* ]] || die "${from} has no image for ${s} yet"
  set_overlay_digest "${to}" "${s}" "${d}"
  printf '  %-9s %s\n' "${s}" "${d}"
done
git_push_changes "promote ${from} -> ${to}" "deploy/app/overlays/${to}/kustomization.yaml"

if ! occ -n openshift-gitops get applications.argoproj.io "nimba-${to}" >/dev/null 2>&1; then
  ENVIRONMENT="${to}" render "${DEPLOY_DIR}/gitops/application.yaml.tpl" GIT_REPO_URL GIT_BRANCH ENVIRONMENT | occ apply -f - >/dev/null
  ok "Argo CD application nimba-${to} created"
fi
occ -n openshift-gitops annotate applications.argoproj.io "nimba-${to}" argocd.argoproj.io/refresh=normal --overwrite >/dev/null
wait_for 900 "nimba-${to} Synced/Healthy" argocd_synced "nimba-${to}"
echo "URL: https://$(occ -n "nimba-${to}" get route frontend -o jsonpath='{.spec.host}')"

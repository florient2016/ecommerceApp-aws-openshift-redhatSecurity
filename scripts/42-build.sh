#!/usr/bin/env bash
# Module 4. Runs the nimba-build pipeline for one or more services, one after
# the other, and shows what Tekton Chains produced.
# Usage: 42-build.sh all | <service> [<service>...]
source "$(dirname "$0")/lib.sh"
require aws oc jq git
load_env
check_oc
targets=("$@")
[[ ${#targets[@]} -eq 0 ]] && die "usage: $0 all | frontend catalog cart orders payment"
[[ "${targets[0]}" == "all" ]] && targets=("${SERVICES[@]}")

ACS_CHECK=false
if occ -n nimba-cicd get secret acs-api >/dev/null 2>&1 && occ -n nimba-cicd get configmap acs-ca >/dev/null 2>&1; then
  ACS_CHECK=true
fi
export ACS_CHECK
log "ACS image check in the pipeline: ${ACS_CHECK}"
wait_for 120 "ECR push token ready" es_ready nimba-cicd nimba-ecr-push

pr_status() { occ -n nimba-cicd get pipelinerun "$1" -o jsonpath='{.status.conditions[?(@.type=="Succeeded")].status}' 2>/dev/null; }
pr_done() { local s; s="$(pr_status "$1")"; [[ "${s}" == "True" || "${s}" == "False" ]]; }

failed=0
for SERVICE in "${targets[@]}"; do
  [[ " ${SERVICES[*]} " == *" ${SERVICE} "* ]] || die "unknown service ${SERVICE}"
  export SERVICE
  pr="$(render "${DEPLOY_DIR}/cicd/pipelinerun.yaml.tpl" SERVICE GIT_REPO_URL GIT_BRANCH ECR_REGISTRY ACS_CHECK | occ create -f - -o jsonpath='{.metadata.name}')"
  log "${SERVICE}: PipelineRun ${pr} (follow it: tkn pr logs -f ${pr} -n nimba-cicd)"
  wait_for 1800 "${SERVICE}: pipeline finished" pr_done "${pr}"
  if [[ "$(pr_status "${pr}")" != "True" ]]; then
    warn "${SERVICE}: $(occ -n nimba-cicd get pipelinerun "${pr}" -o jsonpath='{.status.conditions[0].message}')"
    failed=1
    continue
  fi
  tr="$(occ -n nimba-cicd get taskrun -l "tekton.dev/pipelineRun=${pr},tekton.dev/pipelineTask=build" -o jsonpath='{.items[0].metadata.name}')"
  digest="$(occ -n nimba-cicd get taskrun "${tr}" -o jsonpath='{.status.results[?(@.name=="IMAGE_DIGEST")].value}')"
  signed() { [[ "$(occ -n nimba-cicd get taskrun "${tr}" -o jsonpath='{.metadata.annotations.chains\.tekton\.dev/signed}')" == "true" ]]; }
  wait_for 180 "${SERVICE}: signed by Tekton Chains" signed
  ok "${SERVICE}: ${ECR_REGISTRY}/nimba/${SERVICE}@${digest}"
  aws ecr describe-images --repository-name "nimba/${SERVICE}" --query "imageDetails[?contains(to_string(imageTags), '${digest/:/-}')].imageTags[]" --output text \
    | tr '\t' '\n' | sed 's/^/    in ECR next to the image: /'
done
git -C "${REPO_ROOT}" pull -q --rebase origin "${GIT_BRANCH}" && ok "local clone updated with the pipeline commits"
echo "Verify a signature yourself:  cosign verify --key .generated/cosign.pub --insecure-ignore-tlog ${ECR_REGISTRY}/nimba/catalog@<digest>"
[[ ${failed} -eq 0 ]] || die "at least one pipeline failed"

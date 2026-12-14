#!/usr/bin/env bash
# Module 9. The final exercise: what a hurried developer or an attacker would
# try, and which control stops it. Every attempt uses "--dry-run=server": the
# admission webhooks (Kyverno, ACS) and the SCC/Pod Security checks run for
# real, but nothing is created.
source "$(dirname "$0")/lib.sh"
require aws oc jq curl git
load_env
check_oc
pass=0; fail=0
result() { # result <expected blocked|allowed> <got blocked|allowed> <title> <detail>
  if [[ "$1" == "$2" ]]; then pass=$((pass + 1)); printf '  \033[1;32mPASS\033[0m %s\n       %s\n' "$3" "$4"
  else fail=$((fail + 1)); printf '  \033[1;31mFAIL\033[0m %s (expected %s, got %s)\n       %s\n' "$3" "$1" "$2" "$4"; fi
}
try_pod() { # try_pod <ns> <image> [privileged] -> prints "blocked|allowed<TAB>first line of the message"
  local out
  if out="$(drill_pod "$1" "drill-$(date +%s)" "$2" "${3:-}" | occ apply --dry-run=server -f - 2>&1)"; then
    printf 'allowed\t%s\n' "${out}"
  else
    printf 'blocked\t%s\n' "$(tr '\n' ' ' <<<"${out}" | cut -c1-220)"
  fi
}

prod_digest="$(occ -n nimba-prod get deploy catalog -o jsonpath='{.spec.template.spec.containers[0].image}')"
naive_tag="$(cat "${GEN_DIR}/naive-tag" 2>/dev/null || true)"
naive_digest=""
[[ -n "${naive_tag}" ]] && naive_digest="$(aws ecr describe-images --repository-name nimba/catalog --image-ids "imageTag=${naive_tag}" --query 'imageDetails[0].imageDigest' --output text 2>/dev/null || true)"

log "M4: an image built on a laptop (not signed by the pipeline) deployed to prod"
if [[ -n "${naive_digest}" && "${naive_digest}" != None ]]; then
  IFS=$'\t' read -r got msg < <(try_pod nimba-prod "${ECR_REGISTRY}/nimba/catalog@${naive_digest}")
  result blocked "${got}" "unsigned image refused in nimba-prod" "${msg}"
else
  warn "no module 2 image in ECR: drill skipped"
fi

log "M4 (control): the signed image that runs in prod is accepted"
IFS=$'\t' read -r got msg < <(try_pod nimba-prod "${prod_digest}")
result allowed "${got}" "signed image accepted in nimba-prod" "${prod_digest}"

log "M6: an image from Docker Hub"
IFS=$'\t' read -r got msg < <(try_pod nimba-dev docker.io/library/nginx:1.27)
result blocked "${got}" "image outside the nimba ECR repositories refused" "${msg}"

log "M7: a privileged root container"
IFS=$'\t' read -r got msg < <(try_pod nimba-dev "${prod_digest}" privileged)
result blocked "${got}" "privileged container refused" "${msg}"

log "M7: a NodePort service, a second door next to the router"
if out="$(occ -n nimba-dev create service nodeport drill --tcp=8080:8080 --dry-run=server 2>&1)"; then got=allowed; else got=blocked; fi
result blocked "${got}" "NodePort service refused" "$(tr '\n' ' ' <<<"${out}" | cut -c1-200)"

log "M5: an old image with critical CVEs, checked like the pipeline does"
if central_ready; then
  alerts="$(acs_api POST /v1/detect/build '{"imageName":"docker.io/library/nginx:1.14.0"}' | jq -r '[.alerts[]?.policy.name] | join(", ")')"
  [[ "${alerts}" == *"nimba - build: fixable critical CVE"* ]] && got=blocked || got=allowed
  result blocked "${got}" "build would fail on nginx:1.14.0" "policies violated: ${alerts:0:200}"
else
  warn "ACS not running: drill skipped"
fi

log "M1/M2: secrets in Git"
leaks="$(git -C "${REPO_ROOT}" grep -nIE '(AKIA[0-9A-Z]{16}|BEGIN (EC |RSA |ENCRYPTED )?PRIVATE KEY|DB_PASSWORD=[^$ ]|REDIS_PASSWORD=[^$ ]|ghp_[0-9A-Za-z]{30})' -- . ':!docs' ':!*.md' ':!scripts' || true)"
[[ -z "${leaks}" ]] && got=clean || got=leak
result clean "${got}" "no credential in the tracked files" "${leaks:-git grep: AWS keys, private keys, passwords, GitHub tokens: nothing}"
git -C "${REPO_ROOT}" check-ignore -q .generated && got=ignored || got=tracked
result ignored "${got}" ".generated/ (local outputs) is never committed" ".gitignore"

log "M9: shell in a production pod"
if central_ready; then
  if "${REPO_ROOT}/scripts/75-runtime-drill.sh" >/dev/null 2>&1; then got=blocked; else got=allowed; fi
  result blocked "${got}" "shell in nimba-prod: pod killed and alert raised" "scripts/75-runtime-drill.sh"
fi

echo
[[ ${fail} -eq 0 ]] && ok "${pass} drills, all stopped by the expected control" || die "${fail} drill(s) not stopped, ${pass} passed"

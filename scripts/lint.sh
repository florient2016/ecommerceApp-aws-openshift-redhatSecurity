#!/usr/bin/env bash
# Every check that needs no AWS account and no cluster. Run it before each push
# (the GitHub workflow .github/workflows/lint.yml runs the same script).
#   terraform fmt + validate, shellcheck, python syntax, JSON, yamllint,
#   templates rendered with fake values, kustomize build, kubeconform.
set -euo pipefail
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${REPO_ROOT}"
fail=0
step() { printf '\n\033[1;34m== %s\033[0m\n' "$*"; }
have() { command -v "$1" >/dev/null 2>&1; }

step "terraform fmt / validate"
terraform fmt -check -recursive terraform || fail=1
for d in terraform/*/; do
  terraform -chdir="$d" init -backend=false -input=false >/dev/null && terraform -chdir="$d" validate -no-color || fail=1
done

step "shellcheck"
shellcheck -x -P scripts -S warning scripts/*.sh || fail=1

step "python syntax"
python3 -m py_compile app/catalog/main.py app/cart/main.py app/orders/main.py app/payment/worker.py || fail=1

step "JSON"
for f in deploy/cicd/chains/*.json deploy/gitops/*.json; do python3 -m json.tool "$f" >/dev/null || { echo "bad JSON: $f"; fail=1; }; done

step "yamllint"
mapfile -t yamls < <(find deploy .github -name '*.yaml' -o -name '*.yml')
yamllint -s -d '{extends: default, rules: {line-length: {max: 200}, document-start: disable, truthy: {check-keys: false}, comments: {min-spaces-from-content: 1}, braces: {max-spaces-inside: 1}, brackets: {max-spaces-inside: 1}}}' \
  "${yamls[@]}" || fail=1

step "templates rendered with fake values, kustomize build, kubeconform"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
export CONFIG_SUFFIX=".example"
# shellcheck source=lib.sh
source scripts/lib.sh
load_config
export ACCOUNT_ID="123456789012" ECR_REGISTRY="123456789012.dkr.ecr.us-east-1.amazonaws.com" NAIVE_TAG="naive-test"
export OPERATOR_NS="openshift-compliance" OPERATOR_PKG="compliance-operator" OPERATOR_CHANNEL="stable" OPERATOR_TARGETS='["openshift-compliance"]'
export SERVICE="catalog" ACS_CHECK="true" ENVIRONMENT="dev" FAILURE_ACTION="Enforce"
export COSIGN_PUB_INDENTED="                      -----BEGIN PUBLIC KEY-----
                      MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEfakefakefakefakefakefakefakefake
                      -----END PUBLIC KEY-----"
export COSIGN_PUB_JSON="-----BEGIN PUBLIC KEY-----\nfake\n-----END PUBLIC KEY-----\n"
export SIGNATURE_INTEGRATION_ID="io.stackrox.signatureintegration.00000000-0000-0000-0000-000000000000"
render deploy/operator.yaml.tpl OPERATOR_NS OPERATOR_PKG OPERATOR_CHANNEL OPERATOR_TARGETS > "${work}/operator.yaml"
render deploy/subscription-global.yaml.tpl OPERATOR_PKG OPERATOR_CHANNEL > "${work}/subscription.yaml"
render deploy/naive/naive.yaml.tpl ECR_REGISTRY NAIVE_TAG > "${work}/naive.yaml"
render deploy/cicd/pipelinerun.yaml.tpl SERVICE GIT_REPO_URL GIT_BRANCH ECR_REGISTRY ACS_CHECK > "${work}/pipelinerun.yaml"
render deploy/gitops/appproject.yaml.tpl GIT_REPO_URL > "${work}/appproject.yaml"
render deploy/gitops/application.yaml.tpl GIT_REPO_URL GIT_BRANCH ENVIRONMENT > "${work}/application.yaml"
render deploy/acs/securedcluster.yaml.tpl CLUSTER_NAME > "${work}/securedcluster.yaml"
render deploy/kyverno/ecr-pull.yaml.tpl ACCOUNT_ID AWS_REGION > "${work}/kyverno-ecr.yaml"
for t in deploy/kyverno/policies/*.yaml.tpl; do
  render "$t" FAILURE_ACTION ECR_REGISTRY COSIGN_PUB_INDENTED > "${work}/kyverno-$(basename "$t" .yaml.tpl).yaml"
done
render deploy/acs/signature-integration.json.tpl COSIGN_PUB_JSON | python3 -m json.tool >/dev/null || fail=1
for t in deploy/acs/policies/*.json.tpl; do
  render "$t" SIGNATURE_INTEGRATION_ID | python3 -m json.tool >/dev/null || { echo "bad JSON: $t"; fail=1; }
done
kbuild() { if have kustomize; then kustomize build "$1"; else oc kustomize "$1"; fi; }
for e in dev uat prod; do kbuild "deploy/app/overlays/${e}" > "${work}/app-${e}.yaml" || fail=1; done
kbuild deploy/cicd > "${work}/cicd.yaml" || fail=1
cp deploy/platform/*.yaml deploy/gitops/rbac.yaml deploy/acs/central.yaml deploy/compliance/scan.yaml deploy/cicd/chains/signing.yaml "${work}/"
yamllint -s -d '{extends: relaxed, rules: {line-length: disable}}' "${work}" || fail=1
if have kubeconform; then
  kubeconform -strict -summary -ignore-missing-schemas \
    -schema-location default \
    -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json' \
    "${work}"/*.yaml || fail=1
else
  echo "(kubeconform not installed, schema check skipped)"
fi

[[ ${fail} -eq 0 ]] && printf '\n\033[1;32mall checks passed\033[0m\n' || { printf '\n\033[1;31msome checks failed\033[0m\n'; exit 1; }

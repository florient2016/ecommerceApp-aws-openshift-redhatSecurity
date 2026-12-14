#!/usr/bin/env bash
# Module 2. The "day one" deployment, deliberately insecure, in nimba-naive:
# images built on your laptop, passwords and an AWS access key in ConfigMaps,
# root containers, no NetworkPolicy. Then the script shows each problem.
source "$(dirname "$0")/lib.sh"
require aws oc jq "${CONTAINER_TOOL:-podman}"
load_env
check_oc
ns="${APP_NAME}-naive"
NAIVE_TAG="naive-$(date -u +%Y%m%d%H%M%S)"
export NAIVE_TAG

log "build and push the 5 images from this laptop (tag ${NAIVE_TAG})"
aws ecr get-login-password | "${CONTAINER_TOOL}" login --username AWS --password-stdin "${ECR_REGISTRY}" >/dev/null
for s in "${SERVICES[@]}"; do
  "${CONTAINER_TOOL}" build -q --platform linux/amd64 -t "${ECR_REGISTRY}/nimba/${s}:${NAIVE_TAG}" -f "${REPO_ROOT}/app/${s}/Containerfile" "${REPO_ROOT}/app/${s}" >/dev/null
  "${CONTAINER_TOOL}" push -q "${ECR_REGISTRY}/nimba/${s}:${NAIVE_TAG}" >/dev/null
  ok "pushed nimba/${s}:${NAIVE_TAG}"
done
echo "${NAIVE_TAG}" > "${GEN_DIR}/naive-tag"

# The anti-pattern this whole project removes: a long-lived access key.
log "IAM user ${APP_NAME}-naive with an access key (deleted by 30-secrets.sh)"
if ! aws iam get-user --user-name "${APP_NAME}-naive" >/dev/null 2>&1; then
  aws iam create-user --user-name "${APP_NAME}-naive" --tags Key=Application,Value=nimba Key=Component,Value=ecommerce-security >/dev/null
fi
aws iam put-user-policy --user-name "${APP_NAME}-naive" --policy-name sqs-dev --policy-document "$(jq -n \
  --arg q "arn:aws:sqs:${AWS_REGION}:${ACCOUNT_ID}:nimba-dev-orders" --arg k "$(infra '.kms_key_arn.value')" \
  '{Version:"2012-10-17", Statement:[{Effect:"Allow", Action:["sqs:*"], Resource:$q}, {Effect:"Allow", Action:["kms:GenerateDataKey","kms:Decrypt"], Resource:$k}]}')"
for k in $(aws iam list-access-keys --user-name "${APP_NAME}-naive" --query 'AccessKeyMetadata[].AccessKeyId' --output text); do
  aws iam delete-access-key --user-name "${APP_NAME}-naive" --access-key-id "${k}"
done
key="$(aws iam create-access-key --user-name "${APP_NAME}-naive" --query AccessKey --output json)"

log "namespace ${ns}: ConfigMaps full of secrets"
occ create namespace "${ns}" --dry-run=client -o yaml | occ apply -f - >/dev/null
occ -n "${ns}" create secret docker-registry ecr-manual --docker-server="${ECR_REGISTRY}" \
  --docker-username=AWS --docker-password="$(aws ecr get-login-password)" --dry-run=client -o yaml | occ apply -f - >/dev/null
# "It does not start as non-root, let's give it anyuid": the classic shortcut.
occ adm policy add-scc-to-user anyuid -z default -n "${ns}" >/dev/null
mkdir -p "${GEN_DIR}/naive"
umask 077
to_env() { jq -r 'to_entries[] | "\(.key)=\(.value)"'; }
aws_env="$(jq -r '"AWS_ACCESS_KEY_ID=\(.AccessKeyId)\nAWS_SECRET_ACCESS_KEY=\(.SecretAccessKey)"' <<<"${key}")"
queue="QUEUE_URL=$(infra '.queue_urls.value.dev')"
{ echo "ENVIRONMENT=naive"; } > "${GEN_DIR}/naive/frontend.env"
sm_get nimba/dev/catalog-db | to_env > "${GEN_DIR}/naive/catalog.env"
{ sm_get nimba/dev/redis | to_env; echo "KEY_PREFIX=naive"; } > "${GEN_DIR}/naive/cart.env"
{ sm_get nimba/dev/orders-db | to_env; sm_get nimba/dev/payment | to_env; echo "${queue}"; echo "AWS_REGION=${AWS_REGION}"; echo "${aws_env}"; } > "${GEN_DIR}/naive/orders.env"
{ sm_get nimba/dev/payment | to_env; echo "${queue}"; echo "AWS_REGION=${AWS_REGION}"; echo "${aws_env}"; } > "${GEN_DIR}/naive/payment.env"
for s in "${SERVICES[@]}"; do
  occ -n "${ns}" create configmap "${s}-config" --from-env-file="${GEN_DIR}/naive/${s}.env" --dry-run=client -o yaml | occ apply -f - >/dev/null
done
render "${DEPLOY_DIR}/naive/naive.yaml.tpl" ECR_REGISTRY NAIVE_TAG | occ -n "${ns}" apply -f - >/dev/null
for s in "${SERVICES[@]}"; do wait_for 300 "${s} running" deploy_ready "${ns}" "${s}"; done
host="$(occ -n "${ns}" get route frontend -o jsonpath='{.spec.host}')"
ok "Nimba Shop (naive) is up: http://${host}"

cat <<TXT

$(printf '\033[1;33m')What is wrong with it (each line is fixed by a later module)$(printf '\033[0m')
TXT
echo "  M1  anyone with 'view' on ${ns} reads the database password:"
occ -n "${ns}" get configmap catalog-config -o jsonpath='{.data.DB_PASSWORD}' | sed 's/^\(.\{6\}\).*/      DB_PASSWORD=\1... (in clear, in etcd, in .generated\/naive\/)/'; echo
echo "  M2  a long-lived AWS key sits in two ConfigMaps:"
occ -n "${ns}" get configmap orders-config -o jsonpath='{.data.AWS_ACCESS_KEY_ID}' | sed 's/^/      AWS_ACCESS_KEY_ID=/'; echo
echo "  M4  images by tag, built on a laptop, never signed: ${ECR_REGISTRY}/nimba/catalog:${NAIVE_TAG}"
echo "  M7  containers run as root:"
occ -n "${ns}" exec deploy/catalog -- id | sed 's/^/      /'
echo "  M8  the payment worker can reach the catalog, and the Internet:"
occ -n "${ns}" exec deploy/payment -- python3 -c "import socket; socket.create_connection(('catalog', 8080), 3); socket.create_connection(('1.1.1.1', 443), 3); print('      payment -> catalog: open, payment -> Internet: open')"
echo "  ..  the ECR pull secret expires in 12 hours: tomorrow, a restarted pod cannot pull its image"
echo "  ..  the route is plain HTTP: card numbers travel in clear"

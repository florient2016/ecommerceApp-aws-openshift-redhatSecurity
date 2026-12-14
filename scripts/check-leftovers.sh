#!/usr/bin/env bash
# What REALLY still exists after 99-destroy.sh: AWS resources tagged
# Application=nimba, secrets nimba/*, IAM roles and user, ECR repositories,
# the state bucket, and the project namespaces on the cluster.
source "$(dirname "$0")/lib.sh"
require aws jq
load_env
left=()
while read -r arn; do
  [[ -z "${arn}" || "${arn}" == None ]] && continue
  case "${arn}" in
    arn:aws:s3:::*) aws s3api head-bucket --bucket "${arn##*:}" >/dev/null 2>&1 || continue ;;
    arn:aws:kms:*) [[ "$(aws kms describe-key --key-id "${arn}" --query KeyMetadata.KeyState --output text 2>/dev/null)" == PendingDeletion ]] && continue ;;
  esac
  left+=("tagged ${arn}")
done < <(aws resourcegroupstaggingapi get-resources --tag-filters Key=Application,Values=nimba \
           --query 'ResourceTagMappingList[].ResourceARN' --output text | tr '\t' '\n')
for s in $(aws secretsmanager list-secrets --filters Key=name,Values=nimba/ --query 'SecretList[].Name' --output text); do
  left+=("secret ${s}")
done
for r in $(aws iam list-roles --query "Roles[?starts_with(RoleName, 'nimba-')].RoleName" --output text); do left+=("IAM role ${r}"); done
aws iam get-user --user-name nimba-naive >/dev/null 2>&1 && left+=("IAM user nimba-naive")
for r in $(aws ecr describe-repositories --query "repositories[?starts_with(repositoryName, 'nimba/')].repositoryName" --output text); do left+=("ECR ${r}"); done
aws s3api head-bucket --bucket "${STATE_BUCKET}" >/dev/null 2>&1 && left+=("S3 ${STATE_BUCKET} (Terraform state, kept unless 99-destroy.sh --with-state)")
if [[ -f "${KUBE_FILE}" ]] && occ whoami >/dev/null 2>&1; then
  for ns in nimba-dev nimba-uat nimba-prod nimba-cicd nimba-naive nimba-bootstrap stackrox rhacs-operator kyverno; do
    occ get namespace "${ns}" >/dev/null 2>&1 && left+=("namespace ${ns}")
  done
fi
if [[ ${#left[@]} -eq 0 ]]; then ok "nothing left of Nimba Shop"; exit 0; fi
printf '  %s\n' "${left[@]}"
warn "${#left[@]} item(s) still exist (re-run in a few minutes if a deletion is in progress)"
exit 1

#!/usr/bin/env bash
# Module 1. AWS services of the platform (Terraform): KMS key, RDS PostgreSQL,
# ElastiCache Redis, SQS queues, ECR repositories, Secrets Manager secrets and
# the IAM roles of the service accounts. Then one database and one user per
# environment and service, created by a short-lived Job inside the cluster.
source "$(dirname "$0")/lib.sh"
require aws rosa oc jq terraform python3
load_env
discover_cluster || die "cluster ${CLUSTER_NAME} not found"
check_oc

# Private subnets of the cluster: subnets that do not give public IPs.
all_subnets="$(jq -r '.aws.subnet_ids[]?' "${GEN_DIR}/cluster.json" | tr '\n' ' ')"
[[ -n "${all_subnets// /}" ]] || die "no subnet_ids in rosa describe cluster: is it a BYO-VPC HCP cluster?"
# shellcheck disable=SC2086
private="$(aws ec2 describe-subnets --subnet-ids ${all_subnets} \
  --query 'Subnets[?MapPublicIpOnLaunch==`false`].SubnetId' --output json)"
[[ "$(jq length <<<"${private}")" -gt 0 ]] || die "no private subnet found among ${all_subnets}"
ok "private subnets: $(jq -r 'join(", ")' <<<"${private}")"

jq -n --arg owner "${OWNER}" --arg region "${AWS_REGION}" --arg cluster "${CLUSTER_NAME}" \
  --arg oidc "$(oidc_endpoint)" --argjson subnets "${private}" --arg extra "${EXTRA_SUBNET_CIDR:-}" \
  '{owner:$owner, aws_region:$region, cluster_name:$cluster, oidc_endpoint:$oidc, private_subnet_ids:$subnets, extra_subnet_cidr:$extra}' \
  > "${GEN_DIR}/infra.tfvars.json"

tf_init 10-aws-services
log "terraform apply (RDS and ElastiCache take 10 to 15 minutes)"
terraform -chdir="${TF_DIR}/10-aws-services" apply -input=false -var-file="${GEN_DIR}/infra.tfvars.json"
terraform -chdir="${TF_DIR}/10-aws-services" output -json > "${GEN_DIR}/infra.json"
ok "outputs saved in .generated/infra.json"

# One database and one login per environment and service. The passwords come
# from the secrets Terraform just wrote: nothing is typed, nothing is printed.
sql="${GEN_DIR}/db-init.sql"
umask 077
: > "${sql}"
for e in "${ENVS[@]}"; do
  for s in catalog orders; do
    doc="$(sm_get "${APP_NAME}/${e}/${s}-db")"
    user="$(jq -r .DB_USER <<<"${doc}")"
    db="$(jq -r .DB_NAME <<<"${doc}")"
    pw="$(sql_quote "$(jq -r .DB_PASSWORD <<<"${doc}")")"
    cat >> "${sql}" <<SQL
DO \$\$ BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '${user}') THEN
    CREATE ROLE ${user} LOGIN PASSWORD ${pw};
  ELSE
    ALTER ROLE ${user} LOGIN PASSWORD ${pw};
  END IF;
END \$\$;
GRANT ${user} TO CURRENT_USER;
SELECT 'CREATE DATABASE ${db} OWNER ${user}' WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = '${db}')\gexec
REVOKE ALL ON DATABASE ${db} FROM PUBLIC;
SQL
  done
done
run_sql_job db-init "${sql}"
rm -f "${sql}"
ok "databases: catalog_{dev,uat,prod}, orders_{dev,uat,prod}, each with its own login"

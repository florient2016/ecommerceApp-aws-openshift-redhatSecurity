#!/usr/bin/env bash
# Module 3, threat M3. Rotates the password of one database user:
#   1. new random password, set on RDS (ALTER ROLE, from a Job in the cluster);
#   2. new version of the secret in Secrets Manager;
#   3. External Secrets Operator updates the Kubernetes Secret (forced now);
#   4. rolling restart: the pods read the new value, without downtime.
# Usage: 35-rotate-db-password.sh <dev|uat|prod> <catalog|orders>
source "$(dirname "$0")/lib.sh"
require aws oc jq openssl
load_env
check_oc
env="${1:-}"; svc="${2:-}"
[[ " ${ENVS[*]} " == *" ${env} "* && "${svc}" =~ ^(catalog|orders)$ ]] || die "usage: $0 <dev|uat|prod> <catalog|orders>"
name="${APP_NAME}/${env}/${svc}-db"
ns="${APP_NAME}-${env}"

before="$(occ -n "${ns}" get secret "${svc}-db" -o jsonpath='{.data.DB_PASSWORD}' | base64 -d | sha256sum | cut -c1-12)"
doc="$(sm_get "${name}")"
user="$(jq -r .DB_USER <<<"${doc}")"
new="$(openssl rand -hex 24)"

sql="${GEN_DIR}/rotate.sql"
umask 077
printf 'ALTER ROLE %s PASSWORD %s;\n' "${user}" "$(sql_quote "${new}")" > "${sql}"
run_sql_job "rotate-${svc}-${env}" "${sql}"
rm -f "${sql}"
sm_put "${name}" "$(jq --arg p "${new}" '.DB_PASSWORD = $p' <<<"${doc}")"
ok "Secrets Manager: new version of ${name}"

occ -n "${ns}" annotate externalsecret "${svc}-db" force-sync="$(date +%s)" --overwrite >/dev/null
changed() { [[ "$(occ -n "${ns}" get secret "${svc}-db" -o jsonpath='{.data.DB_PASSWORD}' | base64 -d | sha256sum | cut -c1-12)" != "${before}" ]]; }
wait_for 120 "Kubernetes Secret ${ns}/${svc}-db updated by External Secrets" changed
occ -n "${ns}" rollout restart "deploy/${svc}" >/dev/null
occ -n "${ns}" rollout status "deploy/${svc}" --timeout=180s >/dev/null
ok "${svc} restarted with the new password (fingerprint ${before} -> $(occ -n "${ns}" get secret "${svc}-db" -o jsonpath='{.data.DB_PASSWORD}' | base64 -d | sha256sum | cut -c1-12))"
echo "  In production: a rotation Lambda (or RDS-managed secrets) does steps 1-2 on a schedule,"
echo "  and a controller such as Reloader does step 4 when the Secret changes."

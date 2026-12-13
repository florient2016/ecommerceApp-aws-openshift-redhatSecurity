#!/usr/bin/env bash
# Module 0. Checks the tools, the AWS session, the cluster, and how much CPU and
# memory the cluster can still give (Kubernetes schedules on requests).
source "$(dirname "$0")/lib.sh"
require aws rosa oc jq terraform python3 git
load_env
discover_cluster || die "rosa describe cluster -c ${CLUSTER_NAME} failed (rosa login --use-auth-code?)"
check_oc
ok "AWS account ${ACCOUNT_ID}, region ${AWS_REGION}"
ok "cluster ${CLUSTER_NAME}: $(jq -r '.openshift_version' "${GEN_DIR}/cluster.json"), HCP=$(jq -r '.hypershift.enabled' "${GEN_DIR}/cluster.json"), OIDC $(oidc_endpoint)"
git -C "${REPO_ROOT}" remote get-url origin >/dev/null 2>&1 || warn "this directory is not a Git clone: modules 4+ need a clone of your fork"

occ get nodes -o json > "${GEN_DIR}/nodes.json"
occ get pods -A --field-selector=status.phase!=Succeeded,status.phase!=Failed -o json > "${GEN_DIR}/pods.json"
python3 - "${GEN_DIR}/nodes.json" "${GEN_DIR}/pods.json" <<'PY'
import json, sys
def cpu(v):
    return float(v[:-1]) / 1000 if v.endswith("m") else float(v)
def mem(v):
    units = {"Ki": 2**10, "Mi": 2**20, "Gi": 2**30, "Ti": 2**40, "K": 1e3, "M": 1e6, "G": 1e9}
    for u, f in units.items():
        if v.endswith(u):
            return float(v[: -len(u)]) * f / 2**30
    return float(v) / 2**30
nodes = [n for n in json.load(open(sys.argv[1]))["items"] if "node-role.kubernetes.io/worker" in n["metadata"]["labels"]]
names = {n["metadata"]["name"] for n in nodes}
alloc_c = sum(cpu(n["status"]["allocatable"]["cpu"]) for n in nodes)
alloc_m = sum(mem(n["status"]["allocatable"]["memory"]) for n in nodes)
req_c = req_m = 0.0
for p in json.load(open(sys.argv[2]))["items"]:
    if p["spec"].get("nodeName") not in names:
        continue
    for c in p["spec"]["containers"]:
        r = c.get("resources", {}).get("requests", {})
        req_c += cpu(r.get("cpu", "0"))
        req_m += mem(r.get("memory", "0"))
free_c, free_m = alloc_c - req_c, alloc_m - req_m
print(f"  workers: {len(nodes)}  allocatable {alloc_c:.1f} vCPU / {alloc_m:.1f} GiB")
print(f"  already requested:  {req_c:.1f} vCPU / {req_m:.1f} GiB")
print(f"  free for the project: {free_c:.1f} vCPU / {free_m:.1f} GiB")
need_c, need_m = 4.2, 13.0
print(f"  project budget (apps + CI/CD + Kyverno + ACS slim): about {need_c} vCPU / {need_m} GiB at the peak (module 5-7, dev and uat paused)")
if free_c < need_c or free_m < need_m:
    print("  [WARN] tight: pause dev and uat during the ACS modules (scripts/env-pause.sh dev uat)")
PY
ok "preflight done"

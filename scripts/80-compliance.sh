#!/usr/bin/env bash
# Module 8. Compliance Operator: CIS and PCI-DSS node profiles on the workers,
# then a Markdown report in .generated/compliance-report.md.
source "$(dirname "$0")/lib.sh"
require oc jq python3
load_config
check_oc
ns=openshift-compliance
install_operator "${ns}" compliance-operator own
profile_ready() { occ -n "${ns}" get profiles.compliance.openshift.io ocp4-cis-node ocp4-pci-dss-node >/dev/null 2>&1; }
wait_for 600 "profiles ocp4-cis-node and ocp4-pci-dss-node available" profile_ready

if occ -n "${ns}" get compliancesuite nimba-node-compliance >/dev/null 2>&1; then
  log "suite exists: rescan"
  for s in $(occ -n "${ns}" get compliancescan -l compliance.openshift.io/suite=nimba-node-compliance -o name); do
    occ -n "${ns}" annotate "${s}" compliance.openshift.io/rescan= --overwrite >/dev/null
  done
  sleep 15
else
  occ apply -f "${DEPLOY_DIR}/compliance/scan.yaml" >/dev/null
fi
suite_done() { [[ "$(occ -n "${ns}" get compliancesuite nimba-node-compliance -o jsonpath='{.status.phase}' 2>/dev/null)" == "DONE" ]]; }
wait_for 1800 "scans finished" suite_done

occ -n "${ns}" get compliancecheckresults.compliance.openshift.io -l compliance.openshift.io/suite=nimba-node-compliance -o json > "${GEN_DIR}/compliance-results.json"
python3 - "${GEN_DIR}/compliance-results.json" "${GEN_DIR}/compliance-report.md" <<'PY'
import collections, datetime, json, sys
items = json.load(open(sys.argv[1]))["items"]
by = collections.defaultdict(collections.Counter)
fails = []
for r in items:
    scan = r["metadata"]["labels"].get("compliance.openshift.io/scan-name", "?")
    by[scan][r["status"]] += 1
    if r["status"] == "FAIL":
        fails.append((r.get("severity", "unknown"), scan, r["metadata"]["name"], r.get("description", "").split("\n")[0]))
order = {"high": 0, "medium": 1, "low": 2, "unknown": 3}
fails.sort(key=lambda f: (order.get(f[0], 9), f[1], f[2]))
out = [f"# Node compliance report - {datetime.datetime.utcnow():%Y-%m-%d %H:%M} UTC", "",
       "Scope: worker nodes of the ROSA HCP cluster. The control plane is operated by Red Hat",
       "(shared responsibility): platform profiles do not apply on HCP.", "",
       "| Scan | PASS | FAIL | MANUAL | INFO | NOT-APPLICABLE |", "|---|---|---|---|---|---|"]
for scan, c in sorted(by.items()):
    out.append(f"| {scan} | {c['PASS']} | {c['FAIL']} | {c['MANUAL']} | {c['INFO']} | {c['NOT-APPLICABLE']} |")
out += ["", "## Failed checks", "", "| Severity | Scan | Check | Description |", "|---|---|---|---|"]
for sev, scan, name, desc in fails:
    out.append(f"| {sev} | {scan} | `{name}` | {desc.replace('|', '/')} |")
open(sys.argv[2], "w").write("\n".join(out) + "\n")
for scan, c in sorted(by.items()):
    print(f"  {scan:32} PASS {c['PASS']:4}  FAIL {c['FAIL']:4}  MANUAL {c['MANUAL']:4}")
PY
ok "report: .generated/compliance-report.md"
echo "Remediations are listed with: oc -n ${ns} get complianceremediations"
echo "On HCP they are MachineConfigs and cannot be applied as is: see the article, section 11."

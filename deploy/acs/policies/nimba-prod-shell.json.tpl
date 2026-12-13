{
  "name": "nimba - prod: interactive shell in a pod",
  "description": "A shell process was started in a production container.",
  "rationale": "Nobody needs a shell in a production pod of this application: it is either an attacker or an operator bypassing the change process (threat M9).",
  "remediation": "Investigate who ran it (OpenShift audit log, oc exec / oc rsh). Use the logs and metrics instead of a shell.",
  "categories": ["Anomalous Activity"],
  "lifecycleStages": ["RUNTIME"],
  "eventSource": "DEPLOYMENT_EVENT",
  "severity": "HIGH_SEVERITY",
  "disabled": false,
  "scope": [{ "namespace": "nimba-prod" }],
  "enforcementActions": ["KILL_POD_ENFORCEMENT"],
  "policySections": [{
    "sectionName": "shell",
    "policyGroups": [{
      "fieldName": "Process Name",
      "booleanOperator": "OR",
      "negate": false,
      "values": [{ "value": "^(bash|sh|dash|zsh|ash)$" }]
    }]
  }]
}


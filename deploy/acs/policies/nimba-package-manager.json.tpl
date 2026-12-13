{
  "name": "nimba - package manager run in a running container",
  "description": "dnf, microdnf, yum, rpm or pip was executed in a running container of the project.",
  "rationale": "Containers are immutable: installing software at runtime is drift, or an attacker bringing tools.",
  "remediation": "Add the package to the Containerfile and rebuild through the pipeline.",
  "categories": ["Package Management"],
  "lifecycleStages": ["RUNTIME"],
  "eventSource": "DEPLOYMENT_EVENT",
  "severity": "MEDIUM_SEVERITY",
  "disabled": false,
  "scope": [{ "namespace": "nimba-dev" }, { "namespace": "nimba-uat" }, { "namespace": "nimba-prod" }],
  "enforcementActions": [],
  "policySections": [{
    "sectionName": "package manager",
    "policyGroups": [{
      "fieldName": "Process Name",
      "booleanOperator": "OR",
      "negate": false,
      "values": [{ "value": "^(dnf|microdnf|yum|rpm|pip|pip3)$" }]
    }]
  }]
}


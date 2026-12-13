{
  "name": "nimba - build: fixable critical CVE",
  "description": "Checked by roxctl image check in the pipeline: the build fails if the image has a fixable critical CVE.",
  "rationale": "A fixable critical CVE means the image is simply out of date (threat M5).",
  "remediation": "Rebuild the image on an up-to-date base image (registry.access.redhat.com/ubi9) and update the dependencies.",
  "categories": [
    "Vulnerability Management"
  ],
  "lifecycleStages": [
    "BUILD"
  ],
  "eventSource": "NOT_APPLICABLE",
  "severity": "HIGH_SEVERITY",
  "disabled": false,
  "scope": [],
  "enforcementActions": [
    "FAIL_BUILD_ENFORCEMENT"
  ],
  "policySections": [
    {
      "sectionName": "fixable critical",
      "policyGroups": [
        {
          "fieldName": "Fixable",
          "booleanOperator": "OR",
          "negate": false,
          "values": [
            {
              "value": "true"
            }
          ]
        },
        {
          "fieldName": "Severity",
          "booleanOperator": "OR",
          "negate": false,
          "values": [
            {
              "value": ">=CRITICAL"
            }
          ]
        }
      ]
    }
  ]
}

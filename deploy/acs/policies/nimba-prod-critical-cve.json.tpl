{
  "name": "nimba - prod: fixable critical CVE",
  "description": "The admission controller refuses, in nimba-prod, an image with a fixable critical CVE (for example an old image promoted by mistake).",
  "rationale": "A fixable critical CVE means the image is simply out of date (threat M5).",
  "remediation": "Rebuild the image on an up-to-date base image (registry.access.redhat.com/ubi9) and update the dependencies.",
  "categories": [
    "Vulnerability Management"
  ],
  "lifecycleStages": [
    "DEPLOY"
  ],
  "eventSource": "NOT_APPLICABLE",
  "severity": "HIGH_SEVERITY",
  "disabled": false,
  "scope": [
    {
      "namespace": "nimba-prod"
    }
  ],
  "enforcementActions": [
    "SCALE_TO_ZERO_ENFORCEMENT"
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

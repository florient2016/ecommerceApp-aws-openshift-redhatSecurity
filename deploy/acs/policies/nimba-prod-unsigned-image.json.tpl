{
  "name": "nimba - prod: image not signed by the pipeline",
  "description": "Every image deployed in nimba-prod must carry a cosign signature made by Tekton Chains with the nimba key.",
  "rationale": "An unsigned image was not built by our pipeline, or was modified after the build (threat M4).",
  "remediation": "Build the image with the nimba-build pipeline and promote its digest with scripts/45-promote.sh.",
  "categories": ["Supply Chain Security"],
  "lifecycleStages": ["DEPLOY"],
  "eventSource": "NOT_APPLICABLE",
  "severity": "CRITICAL_SEVERITY",
  "disabled": false,
  "scope": [{ "namespace": "nimba-prod" }],
  "enforcementActions": ["SCALE_TO_ZERO_ENFORCEMENT"],
  "policySections": [{
    "sectionName": "signature",
    "policyGroups": [{
      "fieldName": "Image Signature Verified By",
      "booleanOperator": "OR",
      "negate": false,
      "values": [{ "value": "${SIGNATURE_INTEGRATION_ID}" }]
    }]
  }]
}


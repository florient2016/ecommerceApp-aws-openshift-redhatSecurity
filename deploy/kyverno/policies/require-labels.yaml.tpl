# Inventory: every workload says what it is and what it belongs to. Always in
# Audit mode: a missing label is a report entry, not an outage.
apiVersion: kyverno.io/v1
kind: ClusterPolicy
metadata:
  name: nimba-require-labels
  annotations:
    policies.kyverno.io/title: Standard labels
    policies.kyverno.io/category: nimba
spec:
  background: true
  rules:
    - name: labels
      match:
        any:
          - resources:
              kinds: ["Deployment"]
              namespaceSelector:
                matchExpressions:
                  - key: nimba.io/env
                    operator: In
                    values: ["dev", "uat", "prod"]
      validate:
        failureAction: Audit
        message: "Label app.kubernetes.io/name and app.kubernetes.io/part-of on every Deployment."
        pattern:
          metadata:
            labels:
              app.kubernetes.io/name: "?*"
              app.kubernetes.io/part-of: "?*"

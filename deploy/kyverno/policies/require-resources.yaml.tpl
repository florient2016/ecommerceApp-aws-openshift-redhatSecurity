# Every container declares what it needs (requests) and its ceiling (memory
# limit): on a 2-node cluster one greedy pod is an outage for everybody.
apiVersion: kyverno.io/v1
kind: ClusterPolicy
metadata:
  name: nimba-require-resources
  annotations:
    policies.kyverno.io/title: Requests and memory limit required
    policies.kyverno.io/category: nimba
spec:
  background: true
  rules:
    - name: requests-and-memory-limit
      match:
        any:
          - resources:
              kinds: ["Pod"]
              namespaceSelector:
                matchExpressions:
                  - key: nimba.io/env
                    operator: In
                    values: ["dev", "uat", "prod"]
      validate:
        failureAction: ${FAILURE_ACTION}
        message: "Every container needs resources.requests.cpu, resources.requests.memory and resources.limits.memory."
        pattern:
          spec:
            containers:
              - resources:
                  requests:
                    cpu: "?*"
                    memory: "?*"
                  limits:
                    memory: "?*"

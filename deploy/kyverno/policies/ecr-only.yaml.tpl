# Threat M6. Images come from the project repositories in our ECR, and from
# nowhere else (no Docker Hub, no "quick test" image from a personal registry).
apiVersion: kyverno.io/v1
kind: ClusterPolicy
metadata:
  name: nimba-ecr-only
  annotations:
    policies.kyverno.io/title: Images from the nimba ECR repositories only
    policies.kyverno.io/category: nimba
spec:
  background: true
  rules:
    - name: ecr-only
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
        message: "Images must come from ${ECR_REGISTRY}/nimba/."
        pattern:
          spec:
            =(initContainers):
              - image: "${ECR_REGISTRY}/nimba/*"
            containers:
              - image: "${ECR_REGISTRY}/nimba/*"

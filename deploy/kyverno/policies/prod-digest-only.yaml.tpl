# In prod an image is referenced by its digest: what was tested in uat is,
# bit for bit, what runs in prod. A tag can move; a digest cannot.
apiVersion: kyverno.io/v1
kind: ClusterPolicy
metadata:
  name: nimba-prod-digest-only
  annotations:
    policies.kyverno.io/title: Image digests in prod
    policies.kyverno.io/category: nimba
spec:
  background: true
  rules:
    - name: digest
      match:
        any:
          - resources:
              kinds: ["Pod"]
              namespaceSelector:
                matchLabels:
                  nimba.io/env: prod
      validate:
        failureAction: ${FAILURE_ACTION}
        message: "In nimba-prod, images are referenced by digest (image@sha256:...)."
        pattern:
          spec:
            containers:
              - image: "*@sha256:*"

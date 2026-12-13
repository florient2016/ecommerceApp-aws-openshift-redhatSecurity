# Threat M4. Kyverno verifies, before the pod exists, the cosign signature that
# Tekton Chains attached to the image in ECR. The public key is the only thing
# Kyverno needs; the private key never leaves Secrets Manager and the
# openshift-pipelines namespace.
apiVersion: kyverno.io/v1
kind: ClusterPolicy
metadata:
  name: nimba-prod-verify-signature
  annotations:
    policies.kyverno.io/title: Images signed by the nimba pipeline in prod
    policies.kyverno.io/category: nimba
spec:
  webhookTimeoutSeconds: 15
  background: false
  rules:
    - name: cosign-key
      match:
        any:
          - resources:
              kinds: ["Pod"]
              namespaceSelector:
                matchLabels:
                  nimba.io/env: prod
      verifyImages:
        - imageReferences:
            - "${ECR_REGISTRY}/nimba/*"
          failureAction: ${FAILURE_ACTION}
          mutateDigest: false
          verifyDigest: true
          required: true
          imageRegistryCredentials:
            secrets: ["nimba-ecr-pull"]
          attestors:
            - entries:
                - keys:
                    publicKeys: |-
${COSIGN_PUB_INDENTED}
                    rekor:
                      ignoreTlog: true
                    ctlog:
                      ignoreSCT: true

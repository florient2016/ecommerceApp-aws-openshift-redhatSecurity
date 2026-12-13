# Threat M7. The Kubernetes "restricted" Pod Security Standard: non-root, no
# privilege escalation, all capabilities dropped, seccomp RuntimeDefault, no
# host namespaces. OpenShift SCCs already enforce most of it at the pod level;
# Kyverno checks it on the Deployment, so the error appears at "oc apply" or in
# Argo CD, not later as a ReplicaSet that silently creates no pod.
apiVersion: kyverno.io/v1
kind: ClusterPolicy
metadata:
  name: nimba-pod-security-restricted
  annotations:
    policies.kyverno.io/title: Restricted pod security
    policies.kyverno.io/category: nimba
spec:
  background: true
  rules:
    - name: restricted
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
        podSecurity:
          level: restricted
          version: latest

# Traffic enters through the OpenShift router (TLS, HSTS) and nowhere else:
# no NodePort, no LoadBalancer opening a second, unprotected door.
apiVersion: kyverno.io/v1
kind: ClusterPolicy
metadata:
  name: nimba-clusterip-services-only
  annotations:
    policies.kyverno.io/title: ClusterIP services only
    policies.kyverno.io/category: nimba
spec:
  background: true
  rules:
    - name: clusterip
      match:
        any:
          - resources:
              kinds: ["Service"]
              namespaceSelector:
                matchExpressions:
                  - key: nimba.io/env
                    operator: In
                    values: ["dev", "uat", "prod"]
      validate:
        failureAction: ${FAILURE_ACTION}
        message: "Services are ClusterIP; expose an application with a Route."
        pattern:
          spec:
            =(type): ClusterIP

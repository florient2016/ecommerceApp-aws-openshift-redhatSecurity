# Kyverno must read the signature of an image in ECR to verify it: same
# mechanism as the application namespaces, an ECR token minted every 8 hours
# with the read-only role nimba-ecr-pull.
apiVersion: v1
kind: ServiceAccount
metadata:
  name: ecr-token
  namespace: kyverno
  annotations:
    eks.amazonaws.com/role-arn: "arn:aws:iam::${ACCOUNT_ID}:role/nimba-ecr-pull"
---
apiVersion: generators.external-secrets.io/v1alpha1
kind: ECRAuthorizationToken
metadata:
  name: ecr-pull
  namespace: kyverno
spec:
  region: "${AWS_REGION}"
  auth:
    jwt:
      serviceAccountRef:
        name: ecr-token
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: nimba-ecr-pull
  namespace: kyverno
spec:
  refreshInterval: 8h
  target:
    name: nimba-ecr-pull
    creationPolicy: Owner
    template:
      type: kubernetes.io/dockerconfigjson
      data:
        .dockerconfigjson: |
          {"auths":{"{{ .proxy_endpoint | replace "https://" "" }}":{"username":"{{ .username }}","password":"{{ .password }}","auth":"{{ printf "%s:%s" .username .password | b64enc }}"}}}
  dataFrom:
    - sourceRef:
        generatorRef:
          apiVersion: generators.external-secrets.io/v1alpha1
          kind: ECRAuthorizationToken
          name: ecr-pull

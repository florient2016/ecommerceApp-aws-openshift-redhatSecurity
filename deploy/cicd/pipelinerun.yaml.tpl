# Rendered by scripts/42-build.sh, one run per service.
apiVersion: tekton.dev/v1
kind: PipelineRun
metadata:
  generateName: "nimba-build-${SERVICE}-"
  namespace: nimba-cicd
  labels:
    nimba.io/service: "${SERVICE}"
spec:
  pipelineRef:
    name: nimba-build
  params:
    - { name: GIT_URL, value: "${GIT_REPO_URL}" }
    - { name: GIT_REVISION, value: "${GIT_BRANCH}" }
    - { name: SERVICE, value: "${SERVICE}" }
    - { name: ECR_REGISTRY, value: "${ECR_REGISTRY}" }
    - { name: ACS_CHECK, value: "${ACS_CHECK}" }
  taskRunTemplate:
    serviceAccountName: pipeline
  taskRunSpecs:
    - pipelineTaskName: build
      computeResources:
        requests: { cpu: 500m, memory: 1Gi }
        limits: { cpu: "1", memory: 2Gi }
  timeouts:
    pipeline: 30m
  workspaces:
    - name: ecr
      secret:
        secretName: nimba-ecr-push
    - name: source
      volumeClaimTemplate:
        spec:
          accessModes: ["ReadWriteOnce"]
          resources:
            requests:
              storage: 1Gi

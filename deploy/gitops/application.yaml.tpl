# Rendered by scripts/40-cicd.sh (dev) and scripts/45-promote.sh (uat, prod, on
# their first promotion). Argo CD keeps the namespace equal to Git: a manual
# change is reverted (selfHeal), an object removed from Git is deleted (prune).
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: nimba-${ENVIRONMENT}
  namespace: openshift-gitops
spec:
  project: nimba
  source:
    repoURL: "${GIT_REPO_URL}"
    targetRevision: "${GIT_BRANCH}"
    path: deploy/app/overlays/${ENVIRONMENT}
  destination:
    server: https://kubernetes.default.svc
    namespace: nimba-${ENVIRONMENT}
  syncPolicy:
    automated: { prune: true, selfHeal: true }

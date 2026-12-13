# Rendered by scripts/40-cicd.sh. An AppProject that can only deploy this
# repository, and only into the three nimba namespaces.
apiVersion: argoproj.io/v1alpha1
kind: AppProject
metadata:
  name: nimba
  namespace: openshift-gitops
spec:
  description: Nimba Shop, dev / uat / prod
  sourceRepos:
    - "${GIT_REPO_URL}"
  destinations:
    - { server: https://kubernetes.default.svc, namespace: nimba-dev }
    - { server: https://kubernetes.default.svc, namespace: nimba-uat }
    - { server: https://kubernetes.default.svc, namespace: nimba-prod }
  # No cluster-scoped object can come from Git: a commit cannot create a
  # ClusterRole or a webhook, whatever it contains.
  clusterResourceWhitelist: []

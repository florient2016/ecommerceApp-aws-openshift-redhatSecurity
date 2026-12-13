# Rendered by scripts/lib.sh (install_operator ... global): operators that live in
# openshift-operators (OpenShift GitOps, OpenShift Pipelines). The namespace and
# its global OperatorGroup already exist on every cluster.
apiVersion: operators.coreos.com/v1alpha1
kind: Subscription
metadata:
  name: "${OPERATOR_PKG}"
  namespace: openshift-operators
spec:
  name: "${OPERATOR_PKG}"
  channel: "${OPERATOR_CHANNEL}"
  source: redhat-operators
  sourceNamespace: openshift-marketplace
  installPlanApproval: Automatic

# Rendered by scripts/lib.sh (install_operator). Namespace, OperatorGroup and
# Subscription of one Red Hat operator, on the default channel of the catalog.
# OPERATOR_TARGETS is "[]" for an operator watching all namespaces, or
# '["<ns>"]' for an operator that only watches its own namespace.
apiVersion: v1
kind: Namespace
metadata:
  name: "${OPERATOR_NS}"
  labels:
    openshift.io/cluster-monitoring: "true"
---
apiVersion: operators.coreos.com/v1
kind: OperatorGroup
metadata:
  name: "${OPERATOR_NS}"
  namespace: "${OPERATOR_NS}"
spec:
  targetNamespaces: ${OPERATOR_TARGETS}
---
apiVersion: operators.coreos.com/v1alpha1
kind: Subscription
metadata:
  name: "${OPERATOR_PKG}"
  namespace: "${OPERATOR_NS}"
spec:
  name: "${OPERATOR_PKG}"
  channel: "${OPERATOR_CHANNEL}"
  source: redhat-operators
  sourceNamespace: openshift-marketplace
  installPlanApproval: Automatic

# Secured cluster services: Sensor (talks to Central), the admission controller
# (blocks deployments that violate an enforced deploy-time policy) and Collector
# (one pod per node, eBPF: processes and network connections for runtime policies).
apiVersion: platform.stackrox.io/v1alpha1
kind: SecuredCluster
metadata:
  name: stackrox-secured-cluster-services
  namespace: stackrox
spec:
  clusterName: "${CLUSTER_NAME}"
  centralEndpoint: central.stackrox.svc:443
  sensor:
    resources:
      requests: { cpu: 200m, memory: 512Mi }
      limits: { cpu: "1", memory: 2Gi }
  admissionControl:
    # ACS >= 4.9 uses "enforcement"; older versions read the listenOn* fields.
    enforcement: Enabled
    listenOnCreates: true
    listenOnUpdates: true
    # A deployment can be forced through with the annotation
    # admission.stackrox.io/break-glass: "<reason>", and that is itself an alert.
    bypass: BreakGlassAnnotation
    # Ignore: if ACS is down, deployments are not blocked (Kyverno still is).
    # A stricter production would choose Fail.
    failurePolicy: Ignore
    replicas: 1
    resources:
      requests: { cpu: 50m, memory: 100Mi }
      limits: { cpu: 500m, memory: 500Mi }
  perNode:
    collector:
      collection: CORE_BPF
      resources:
        requests: { cpu: 50m, memory: 256Mi }
        limits: { cpu: 500m, memory: 1Gi }
    compliance:
      resources:
        requests: { cpu: 10m, memory: 32Mi }
        limits: { cpu: 200m, memory: 512Mi }
    nodeInventory:
      resources:
        requests: { cpu: 10m, memory: 32Mi }
        limits: { cpu: 200m, memory: 256Mi }

# MODULE 2 ONLY - DELIBERATELY INSECURE. Do not copy this file anywhere.
# Rendered by scripts/20-naive.sh into the namespace nimba-naive. Everything a
# hurried team does on day one is here, so that each later module can fix one
# problem and prove it:
#   - every password and an AWS access key in a ConfigMap (readable by anyone
#     with "view" on the namespace, stored unencrypted, often committed to Git);
#   - images by mutable tag, never verified, pulled with a 12 h token pasted by hand;
#   - pods as root (SCC anyuid), no resource limits, writable file system;
#   - no NetworkPolicy: every pod can reach every pod, and the whole Internet;
#   - plain HTTP route.
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: frontend
  labels:
    app: frontend
spec:
  replicas: 1
  selector:
    matchLabels:
      app: frontend
  template:
    metadata:
      labels:
        app: frontend
    spec:
      serviceAccountName: default
      imagePullSecrets:
        - name: ecr-manual
      containers:
        - name: frontend
          image: "${ECR_REGISTRY}/nimba/frontend:${NAIVE_TAG}"
          securityContext:
            runAsUser: 0
          envFrom:
            - configMapRef:
                name: frontend-config
---
apiVersion: v1
kind: Service
metadata:
  name: frontend
spec:
  selector:
    app: frontend
  ports:
    - port: 8080
      targetPort: 8080
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: catalog
  labels:
    app: catalog
spec:
  replicas: 1
  selector:
    matchLabels:
      app: catalog
  template:
    metadata:
      labels:
        app: catalog
    spec:
      serviceAccountName: default
      imagePullSecrets:
        - name: ecr-manual
      containers:
        - name: catalog
          image: "${ECR_REGISTRY}/nimba/catalog:${NAIVE_TAG}"
          securityContext:
            runAsUser: 0
          envFrom:
            - configMapRef:
                name: catalog-config
---
apiVersion: v1
kind: Service
metadata:
  name: catalog
spec:
  selector:
    app: catalog
  ports:
    - port: 8080
      targetPort: 8080
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: cart
  labels:
    app: cart
spec:
  replicas: 1
  selector:
    matchLabels:
      app: cart
  template:
    metadata:
      labels:
        app: cart
    spec:
      serviceAccountName: default
      imagePullSecrets:
        - name: ecr-manual
      containers:
        - name: cart
          image: "${ECR_REGISTRY}/nimba/cart:${NAIVE_TAG}"
          securityContext:
            runAsUser: 0
          envFrom:
            - configMapRef:
                name: cart-config
---
apiVersion: v1
kind: Service
metadata:
  name: cart
spec:
  selector:
    app: cart
  ports:
    - port: 8080
      targetPort: 8080
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: orders
  labels:
    app: orders
spec:
  replicas: 1
  selector:
    matchLabels:
      app: orders
  template:
    metadata:
      labels:
        app: orders
    spec:
      serviceAccountName: default
      imagePullSecrets:
        - name: ecr-manual
      containers:
        - name: orders
          image: "${ECR_REGISTRY}/nimba/orders:${NAIVE_TAG}"
          securityContext:
            runAsUser: 0
          envFrom:
            - configMapRef:
                name: orders-config
---
apiVersion: v1
kind: Service
metadata:
  name: orders
spec:
  selector:
    app: orders
  ports:
    - port: 8080
      targetPort: 8080
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: payment
  labels:
    app: payment
spec:
  replicas: 1
  selector:
    matchLabels:
      app: payment
  template:
    metadata:
      labels:
        app: payment
    spec:
      serviceAccountName: default
      imagePullSecrets:
        - name: ecr-manual
      containers:
        - name: payment
          image: "${ECR_REGISTRY}/nimba/payment:${NAIVE_TAG}"
          securityContext:
            runAsUser: 0
          envFrom:
            - configMapRef:
                name: payment-config
---
apiVersion: route.openshift.io/v1
kind: Route
metadata:
  name: frontend
spec:
  to:
    kind: Service
    name: frontend

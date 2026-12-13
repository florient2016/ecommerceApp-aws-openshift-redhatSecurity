---
title: "ROSA in production: a secure and compliant e-commerce platform with External Secrets, signed images, ACS, Kyverno and the Compliance Operator"
date: 2026-12-13
tags: [rosa, openshift, aws, security, compliance, devsecops, external-secrets, tekton-chains, cosign, argocd, acs, stackrox, kyverno, compliance-operator, pci-dss]
summary: "Building a microservices shop on a 2-node ROSA HCP cluster, then closing ten real threats one by one: secrets from AWS Secrets Manager without any AWS key, images signed in the pipeline and verified at admission, vulnerability gates with ACS, Kyverno policies, zero-trust networking, runtime detection and CIS / PCI-DSS node scans, with a drill that proves every control."
cover: ""
author: ""
---

# ROSA in production: a secure and compliant e-commerce platform

*How to take a microservices application from "it works" to "an auditor can check it" on ROSA HCP: secrets
without keys, a signed supply chain, admission policies, network isolation, runtime detection and
compliance scans, all on a cluster of two m5.xlarge workers.*

The company in this article is **Nimba Shop**, a small online shop. It sells products, keeps a cart per
customer, records orders and asks a payment provider to charge the card. Because it handles card payments,
its security officer asks a simple question: *"If a developer pushes a vulnerable image, or if a password
leaks, does it reach production? And how do we prove it to the auditor?"*

We answer it the way a production team should: by listing the threats first, by deploying the application
the way a hurried team does on day one so that every weakness is visible, and then by closing them one at a
time, each with a control we can demonstrate. The last module attacks the platform and checks that every
attack is stopped by the control we expect.

> Command outputs in this article illustrate the format. Identifiers, digests, counts and durations depend
> on your account and cluster.

Everything is in the companion repository: Terraform, manifests, five small services and numbered scripts
(`00` to `99`). Operating procedures are in `docs/runbook.md`.

### Before you start

- An existing **ROSA HCP** cluster in STS mode, with **2 x m5.xlarge** workers. We do not grow it: section 3
  shows how everything fits.
- `aws`, `rosa`, `oc`, `terraform` ≥ 1.10, `helm`, `cosign`, `jq`, `git`, `python3`, and `podman` or docker
  for module 2. From Linux or WSL2.
- A **fork of the repository** on your GitHub account and a fine-grained token limited to *Contents: read and
  write* on that fork. Argo CD deploys from the fork and the pipeline commits image digests to it.
- Budget: the platform adds about **0.05 USD per hour** to the cluster (about 1 USD per hour for 2 x m5.xlarge
  on HCP). Run `99-destroy.sh` at the end.

## Table of contents

1. [What we build](#1-what-we-build)
2. [Threats first](#2-threats-first)
3. [Fitting it on two m5.xlarge](#3-fitting-it-on-two-m5xlarge)
4. [Naming and configuration](#4-naming-and-configuration)
5. [Module 1: AWS foundations with Terraform](#5-module-1-aws-foundations-with-terraform)
6. [Module 2: the day-one deployment](#6-module-2-the-day-one-deployment)
7. [Module 3: secrets without keys](#7-module-3-secrets-without-keys)
8. [Module 4: a signed supply chain and GitOps](#8-module-4-a-signed-supply-chain-and-gitops)
9. [Module 5: ACS, vulnerabilities and admission](#9-module-5-acs-vulnerabilities-and-admission)
10. [Module 6: Kyverno policies, audit then enforce](#10-module-6-kyverno-policies-audit-then-enforce)
11. [Module 7: zero-trust network and runtime detection](#11-module-7-zero-trust-network-and-runtime-detection)
12. [Module 8: Compliance Operator on HCP](#12-module-8-compliance-operator-on-hcp)
13. [Module 9: attack drills and evidence](#13-module-9-attack-drills-and-evidence)
14. [From lab to production](#14-from-lab-to-production)
15. [Teardown](#15-teardown)
16. [What to remember](#16-what-to-remember)

## 1. What we build

```
                         Route (TLS edge, HSTS)
                                |
                         +-------------+
   customer  ----------> |  frontend   |  nginx: static pages + proxy of /api
                         +------+------+
                                |
          +---------------------+---------------------+
          |                     |                     |
   +------+------+       +------+------+       +------+------+
   |   catalog   |       |    cart     |       |   orders    |
   +------+------+       +------+------+       +--+-------+--+
          |                     |                 |       |  "order created"
          v                     v                 v       v
   RDS PostgreSQL         ElastiCache Redis   RDS       SQS nimba-<env>-orders (+ DLQ)
   (catalog_<env>)        (TLS, AUTH)         (orders_<env>)       |
                                                                   v
                                                            +-------------+
                                                            |   payment   |  simulated provider,
                                                            +-------------+  calls orders /internal
```

- **frontend**: nginx on UBI 9, serves the shop and proxies `/api/products`, `/api/cart` and `/api/orders`.
  It never proxies `/internal`.
- **catalog**: FastAPI, products in PostgreSQL.
- **cart**: FastAPI, one hash per session in Redis, over TLS with an AUTH token.
- **orders**: FastAPI. It checks the card number (Luhn), keeps only the **last four digits** and an HMAC
  fingerprint, and sends a message to SQS. The card number is never stored, logged or queued: in PCI-DSS
  terms, it stays in memory for the time of one request.
- **payment**: a worker that reads SQS and decides like a real provider's sandbox (a card ending in `0002` is
  declined, an amount above 1,000.00 is refused as fraud), then reports the result to `orders` on
  `/internal/orders/<id>/status` with a shared token.

Three environments, `nimba-dev`, `nimba-uat` and `nimba-prod`, live on the same cluster, plus `nimba-cicd`
for the builds. One small RDS instance holds one database and one login per environment and service, and
one Redis node serves the three environments with a key prefix: that is a lab economy, discussed in
section 14.

## 2. Threats first

Security work that starts from tools ends up with tools. We start from what can go wrong for this shop, and
each line gets a control and a proof.

| # | Threat | Control | Proof |
|---|--------|---------|-------|
| M1 | A database password in Git, in a manifest or in a ConfigMap | External Secrets Operator + AWS Secrets Manager, KMS | `30-secrets.sh`, `git grep` |
| M2 | An AWS access key stolen from a pod | No key: an IAM role per service account (STS web identity) | `95-verify.sh` |
| M3 | A password that never changes | Rotation, resynchronised by the operator | `35-rotate-db-password.sh` |
| M4 | An image modified between the build and production | Tekton Chains signature, verified at admission by Kyverno and ACS | `90-attack-drills.sh` |
| M5 | A known critical vulnerability in production | `roxctl image check` in the pipeline, ACS admission in prod | `90-attack-drills.sh` |
| M6 | An image from an unknown registry | Kyverno: only the nimba ECR repositories | `90-attack-drills.sh` |
| M7 | A root, privileged or unbounded container | SCC, Pod Security Admission, Kyverno | `90-attack-drills.sh` |
| M8 | A compromised pod attacks its neighbours or exfiltrates data | NetworkPolicies, EgressFirewall | `70-network-check.sh` |
| M9 | Someone opens a shell in a production pod | ACS runtime policy: pod killed, alert raised | `75-runtime-drill.sh` |
| M10 | "Show me the nodes follow a benchmark" | Compliance Operator, CIS and PCI-DSS node profiles | `80-compliance.sh` |

### Who does what: SCC, Kyverno or ACS?

The three overlap a little, and the difference is a classic interview question.

- **Security Context Constraints** are native to OpenShift. They decide what a pod may do *on the node*:
  user ID, Linux capabilities, volumes, host access. By default a pod gets `restricted-v2`: a random
  non-root UID and no capability.
- **Kyverno** is a general admission controller. It checks the *shape* of objects before they are stored:
  registry, digest, labels, resources, Pod Security level, and the cosign signature of an image.
- **ACS** (Red Hat Advanced Cluster Security, formerly StackRox) knows the *content* of images (packages and
  their CVEs) and watches *behaviour* at runtime (processes, network connections) with an eBPF probe on each
  node.

SCC for rights on the node, Kyverno for configuration rules, ACS for vulnerabilities and runtime. The
signature is checked twice, by Kyverno and by ACS, on purpose: two independent controls for the threat that
matters most in a supply chain.

## 3. Fitting it on two m5.xlarge

This is the real constraint of the project, and a good production exercise: budgets are fixed in companies
too.

An m5.xlarge has 4 vCPU and 16 GiB. After the system reservations about **3.5 vCPU and 13 to 14 GiB are
allocatable** per node, and OpenShift's own components (monitoring, ingress, DNS, registry) already request a
part of it. `00-preflight.sh` computes what is really free:

```
$ ./scripts/00-preflight.sh
[ OK ] AWS account 123456789012, region us-east-1
[ OK ] cluster nimba-hcp: 4.20.x, HCP=true, OIDC oidc.op1.openshiftapps.com/2n4...
  workers: 2  allocatable 7.0 vCPU / 27.1 GiB
  already requested:  2.4 vCPU / 9.8 GiB
  free for the project: 4.6 vCPU / 17.3 GiB
  project budget (apps + CI/CD + Kyverno + ACS slim): about 4.2 vCPU / 13.0 GiB at the peak (module 5-7, dev and uat paused)
```

The scheduler places pods according to their **requests**, not their real consumption: a pod that requests
1 vCPU blocks 1 vCPU even when it uses 5 %. So the whole project is a budget of requests:

| Block | Setting | CPU requests | Memory requests |
|-------|---------|-------------:|----------------:|
| Application, 5 services x 3 environments, 1 replica | 20-30m / 32-96 Mi each | 0.4 | 1.3 GiB |
| Argo CD (OpenShift GitOps), patched | controller, repo, server, redis | 0.3 | 0.9 GiB |
| Tekton controllers + Chains | operator defaults | 0.3 | 0.5 GiB |
| One build at a time | `taskRunSpecs` | 0.5 (temporary) | 1 GiB |
| External Secrets, Kyverno, Compliance | one replica each | 0.3 | 0.6 GiB |
| **ACS, default settings** | Central, DB, Scanner V4 x 5 replicas | **more than 13** | **more than 25 GiB** |
| **ACS, this project** | one replica each, lower requests | **1.4** | **6.9 GiB** |

ACS is the only block that does not fit as installed by default. Three options were possible: ACS Cloud
Service (Red Hat hosts Central, only the secured cluster part runs on our nodes), a slimmed-down self-hosted
ACS, or no ACS at all (Trivy in the pipeline and Kyverno only). We keep **self-hosted ACS, slimmed down**, so
the whole platform lives in one place we control, and we accept three rules for the whole series:

1. **One replica** everywhere, and explicit requests and limits on every container (enforced by Kyverno from
   module 6 and by a `ResourceQuota` per namespace).
2. **One build at a time**: `42-build.sh` runs the pipelines sequentially.
3. **Heavy components run only when needed**: dev and uat are paused (Argo CD auto-sync off, replicas at 0)
   while ACS runs, with `env-pause.sh` and `env-resume.sh`.

Limits stay above requests: a scan may burst to 1 vCPU when the node has room, but it never reserves it.

## 4. Naming and configuration

Everything is prefixed `nimba`: namespaces `nimba-<env>`, AWS resources `nimba-<env>-<service>`, secrets
`nimba/<env>/<service>`, IAM roles `nimba-<env>-<function>`, policies `nimba - ...` in ACS and `nimba-...` in
Kyverno. AWS resources carry `Application=nimba`, `Component=ecommerce-security`, `Owner` and `ManagedBy`, and
`check-leftovers.sh` uses these tags to prove the teardown.

There is one file to edit, `config/common.env`, and it contains no secret:

```bash
export OWNER="<your-name>"
export CLUSTER_NAME="nimba-hcp"
export AWS_REGION="us-east-1"
export KUBE_FILE="${HOME}/.kube/nimba"        # a dedicated kubeconfig: no command hits another cluster
export GIT_REPO_URL="https://github.com/<you>/rosa-ecommerce-security.git"
export GIT_BRANCH="main"
export GITHUB_USER="<you>"
export KYVERNO_CHART_VERSION="3.8.2"
export EXTRA_SUBNET_CIDR=""                   # single-AZ clusters only, see section 5
```

AWS credentials come from your profile or SSO, OpenShift access from `oc login`, and the GitHub token is
typed once by `40-cicd.sh` and stored in Secrets Manager. Scripts write their outputs (Terraform outputs,
rendered manifests, reports) to `.generated/`, which Git ignores.

## 5. Module 1: AWS foundations with Terraform

```bash
./scripts/10-infra.sh
```

The script reads the cluster with `rosa describe cluster` (OIDC issuer, subnets), keeps the subnets that do not
assign public IPs, and applies `terraform/10-aws-services`. The state is in an encrypted, versioned, private
S3 bucket created by `terraform/00-bootstrap`.

### One key for everything sensitive

```hcl
resource "aws_kms_key" "main" {
  description         = "nimba: secrets, RDS, Redis, SQS and ECR of the e-commerce platform"
  enable_key_rotation = true
}
```

Secrets Manager, RDS storage, Redis at rest, SQS messages and ECR images are all encrypted with this
customer managed key. Its value is not the encryption itself (AWS-managed keys encrypt too) but the
*control*: who may decrypt is an IAM decision we write, and every use is a CloudTrail event.

### RDS: the master password Terraform never sees

```hcl
resource "aws_db_instance" "main" {
  engine                        = "postgres"
  instance_class                = "db.t4g.micro"
  storage_encrypted             = true
  kms_key_id                    = aws_kms_key.main.arn
  username                      = "nimba_admin"
  manage_master_user_password   = true
  master_user_secret_kms_key_id = aws_kms_key.main.key_id
  publicly_accessible           = false
  parameter_group_name          = aws_db_parameter_group.main.name   # rds.force_ssl = 1
}
```

With `manage_master_user_password`, RDS generates the master password, stores it in Secrets Manager and can
rotate it. It is not in the Terraform state, where it would otherwise sit in clear. The parameter group
refuses any connection without TLS.

The application passwords, on the other hand, are generated by Terraform (`random_password`) and written to
Secrets Manager. They *are* in the state: that is why the state bucket is encrypted, private and versioned,
and why the cosign private key and the API tokens are **not** created by Terraform but by the scripts.

> **Single-AZ cluster?** An RDS subnet group needs two Availability Zones even for a single-AZ instance. If
> your cluster's subnets are all in one AZ, set `EXTRA_SUBNET_CIDR` to a free /28 of the VPC: Terraform adds a
> small subnet in another AZ that only carries the subnet group.

### Redis, SQS and ECR

- **ElastiCache Redis**: TLS in transit, KMS at rest and an AUTH token, so a pod that reaches port 6379 still
  needs a secret it does not have.
- **SQS**: one queue per environment, KMS encrypted, with a dead-letter queue after 5 failed processings.
- **ECR**: one repository per service, **immutable tags** (a tag cannot be overwritten by another image),
  scan on push, KMS, and a lifecycle policy that keeps 20 images.

### IAM roles for service accounts

This is the foundation of everything that follows, so it deserves a precise picture. A ROSA cluster in STS
mode has a public **OIDC issuer**. Each pod can receive a short-lived token signed by that issuer, whose
`sub` claim is `system:serviceaccount:<namespace>:<name>`. AWS STS trusts the issuer and exchanges the token
for temporary credentials of a role, **only** if the `sub` is the one the role trusts:

```hcl
data "aws_iam_policy_document" "trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [local.oidc_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "${var.oidc_endpoint}:sub"
      values   = ["system:serviceaccount:nimba-prod:orders"]
    }
  }
}
```

The project creates eleven roles, each with the least privilege for one job:

| Role | Trusted service account | Can |
|---|---|---|
| `nimba-<env>-eso` | `nimba-<env>:eso-reader` | read `nimba/<env>/*` in Secrets Manager |
| `nimba-<env>-orders` | `nimba-<env>:orders` | send to `nimba-<env>-orders` |
| `nimba-<env>-payment` | `nimba-<env>:payment` | receive and delete on `nimba-<env>-orders` |
| `nimba-ecr-pull` | `nimba-<env>:ecr-token`, `kyverno:ecr-token` | pull `nimba/*` images |
| `nimba-cicd-ecr-push` | `nimba-cicd:ecr-token` | push `nimba/*` images |
| `nimba-cicd-eso` | `nimba-cicd:eso-reader`, `openshift-pipelines:eso-reader` | read `nimba/cicd/*` |

The prod reader cannot read a dev secret, the payment worker cannot send a message, and nothing can read the
CI/CD secrets except the CI/CD namespaces.

### Databases and logins

RDS is private, so the script creates the databases from **inside** the cluster: a Job in a temporary
namespace runs `psql` with the master password (read from the RDS-managed secret, put in a Kubernetes Secret
for the duration of the Job) and creates `catalog_dev`, `orders_dev` ... `orders_prod`, each owned by its own
login and closed to `PUBLIC`. The namespace and its Secret are deleted when the Job ends.

```
[ OK ] SQL job db-init done (namespace nimba-bootstrap and its secret deleted)
[ OK ] databases: catalog_{dev,uat,prod}, orders_{dev,uat,prod}, each with its own login
```

## 6. Module 2: the day-one deployment

```bash
./scripts/20-naive.sh
```

Before fixing anything, we deploy the shop the way a team in a hurry does, in a namespace `nimba-naive`, so
that each weakness is visible and each later module can show its effect. The manifest
`deploy/naive/naive.yaml.tpl` is labelled *deliberately insecure*, and the script:

- builds the five images **on your laptop** and pushes them with a tag (`naive-20261213...`);
- creates an **IAM user with an access key** for the SQS queue, because "the pod needs AWS access";
- puts every password and that key in **ConfigMaps**;
- gives the default service account the **anyuid** SCC and runs the containers **as root**;
- pastes a **12-hour ECR token** as pull secret;
- exposes the shop on a **plain HTTP** route, and creates no NetworkPolicy.

The shop works. Then the script shows what is wrong:

```
What is wrong with it (each line is fixed by a later module)
  M1  anyone with 'view' on nimba-naive reads the database password:
      DB_PASSWORD=Xk3f9a... (in clear, in etcd, in .generated/naive/)
  M2  a long-lived AWS key sits in two ConfigMaps:
      AWS_ACCESS_KEY_ID=AKIA...
  M4  images by tag, built on a laptop, never signed: 1234....dkr.ecr.us-east-1.amazonaws.com/nimba/catalog:naive-2026...
  M7  containers run as root:
      uid=0(root) gid=0(root) groups=0(root)
  M8  the payment worker can reach the catalog, and the Internet:
      payment -> catalog: open, payment -> Internet: open
  ..  the ECR pull secret expires in 12 hours: tomorrow, a restarted pod cannot pull its image
  ..  the route is plain HTTP: card numbers travel in clear
```

None of this is exotic. Each line is something seen in real clusters, usually with a good reason at the time
("just to test", "it would not start otherwise").

## 7. Module 3: secrets without keys

```bash
./scripts/30-secrets.sh
./scripts/35-rotate-db-password.sh dev catalog
```

### External Secrets Operator

The **External Secrets Operator for Red Hat OpenShift** is installed from OperatorHub
(`openshift-external-secrets-operator`, namespace `external-secrets-operator`) and its operand is created
with an `ExternalSecretsConfig` named `cluster`. The operator protects its controller with a deny-all
NetworkPolicy, so we allow its egress to AWS:

```yaml
apiVersion: operator.openshift.io/v1alpha1
kind: ExternalSecretsConfig
metadata:
  name: cluster
spec:
  controllerConfig:
    networkPolicies:
      - name: allow-external-secrets-egress
        componentName: ExternalSecretsCoreController
        egress:
          - {}
```

In each application namespace a `SecretStore` says where the secrets come from, and with which identity:

```yaml
apiVersion: external-secrets.io/v1
kind: SecretStore
metadata:
  name: aws-secrets-manager
spec:
  provider:
    aws:
      service: SecretsManager
      region: us-east-1
      auth:
        jwt:
          serviceAccountRef:
            name: eso-reader     # annotated with the role nimba-<env>-eso
```

And an `ExternalSecret` per secret. The JSON documents in Secrets Manager already use the variable names the
services read, so `extract` is enough:

```yaml
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: catalog-db
spec:
  refreshInterval: 1m
  secretStoreRef: { name: aws-secrets-manager, kind: SecretStore }
  target: { name: catalog-db, creationPolicy: Owner }
  dataFrom:
    - extract:
        key: nimba/ENV/catalog-db      # "ENV" is replaced by each overlay
```

The Kubernetes Secret still exists (the pod reads environment variables), but it is now a **cache** owned by
the operator: its source of truth is Secrets Manager, encrypted with our key, audited by CloudTrail, and
nothing in Git contains a value. The application code did not change at all: it reads `DB_PASSWORD` like
before and does not know where it comes from.

### No more AWS key

`orders` and `payment` run with their own service accounts, annotated with their role:

```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: orders
  annotations:
    eks.amazonaws.com/role-arn: "arn:aws:iam::123456789012:role/nimba-prod-orders"
```

The pod identity webhook of ROSA mounts a projected token and sets `AWS_ROLE_ARN` and
`AWS_WEB_IDENTITY_TOKEN_FILE`; boto3 does the exchange with STS by itself. The script then **deletes the IAM
user of module 2 and its access key**: the best protection for a long-lived key is not to have one.

### The ECR pull secret, renewed by the operator

An ECR token lives 12 hours. Instead of a CronJob or a worker-node role that can pull every repository of the
account, External Secrets has a **generator** that mints a token with the role of a service account:

```yaml
apiVersion: generators.external-secrets.io/v1alpha1
kind: ECRAuthorizationToken
metadata:
  name: ecr-pull
spec:
  region: us-east-1
  auth:
    jwt:
      serviceAccountRef: { name: ecr-token }   # role nimba-ecr-pull: nimba/* only
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: nimba-ecr-pull
spec:
  refreshInterval: 8h
  target:
    name: nimba-ecr-pull
    template:
      type: kubernetes.io/dockerconfigjson
      data:
        .dockerconfigjson: |
          {"auths":{"{{ .proxy_endpoint | replace "https://" "" }}":{"username":"{{ .username }}","password":"{{ .password }}", ...}}}
  dataFrom:
    - sourceRef:
        generatorRef: { apiVersion: generators.external-secrets.io/v1alpha1, kind: ECRAuthorizationToken, name: ecr-pull }
```

Every application service account lists `nimba-ecr-pull` in `imagePullSecrets`. The same mechanism feeds
Tekton (push) and Kyverno (signature reading) later.

```
What changed
  - Git contains no password: 0 match for DB_PASSWORD= / AWS_SECRET_ACCESS_KEY= in deploy/ and app/
  - the secret in the cluster is owned by an ExternalSecret:
      ExternalSecret/catalog-db
  - orders gets temporary AWS credentials from its role, no key:
      arn:aws:iam::123456789012:role/nimba-dev-orders
  - the ECR pull secret is renewed every 8 hours by the operator:
      refreshed 2026-12-13T10:42:07Z
```

### Rotation (M3)

`35-rotate-db-password.sh dev catalog` shows the full cycle: a new random password is set on RDS
(`ALTER ROLE` from a Job), written as a new version in Secrets Manager, the operator updates the Kubernetes
Secret (we force the refresh instead of waiting for the minute), and a rolling restart makes the pods read
it. Between `ALTER ROLE` and the end of the restart, the old pods cannot open new connections: in production
the rotation uses two alternating users (the "alternating users" strategy of Secrets Manager rotation
functions) and a controller such as Reloader restarts the pods when the Secret changes.

## 8. Module 4: a signed supply chain and GitOps

```bash
./scripts/40-cicd.sh
./scripts/42-build.sh all
./scripts/45-promote.sh dev uat
./scripts/45-promote.sh uat prod
```

The images of module 2 came from a laptop. Nobody can say what is inside, what source it came from, or
whether it changed since. Module 4 replaces them with images built **in the cluster**, from a **commit**,
**signed** with a key nobody holds, and deployed **from Git**.

### The pipeline

`deploy/cicd/pipeline.yaml` has four tasks. `git-clone` and `buildah` come from OpenShift Pipelines through
the cluster resolver; the two others are ours:

```
clone (git-clone) -> build (buildah) -> acs-check (from module 5) -> deploy-dev (update-gitops)
```

- The image tag is the **commit SHA**: immutable in ECR and traceable to the source.
- buildah pushes with the token of the `nimba-ecr-push` ExternalSecret (role `nimba-cicd-ecr-push`).
- `deploy-dev` writes the new **digest** (`sha256:...`, the hash of the image manifest) into
  `deploy/app/overlays/dev/kustomization.yaml` and pushes the commit with the GitHub token from
  `nimba/cicd/github`.

### Tekton Chains: signature and provenance

Chains watches every TaskRun. When a TaskRun produces an image (results `IMAGE_URL` and `IMAGE_DIGEST`), it
signs the image and an **in-toto attestation** of how it was built (SLSA provenance: source, commit, task,
parameters) and pushes both to ECR, next to the image:

```json
{ "spec": { "chain": {
  "artifacts.taskrun.format": "in-toto",
  "artifacts.taskrun.storage": "oci",
  "artifacts.oci.storage": "oci",
  "transparency.enabled": "false"
} } }
```

The key pair is generated once by `40-cicd.sh` with `cosign generate-key-pair`, stored in Secrets Manager
(`nimba/cicd/cosign`) and synchronised by External Secrets into the secret `signing-secrets` of
`openshift-pipelines`, where Chains expects it. The private key exists in two places, both protected by IAM
and RBAC, and never in Git or on a laptop. Only the public key is copied to `.generated/cosign.pub`: it is
what Kyverno and ACS need to verify.

> `transparency.enabled: false` keeps the signatures private (no entry in the public Rekor log, which would
> publish your image names). Verifiers are therefore told to ignore the transparency log. A company running
> its own Rekor instance would enable it.

```
$ ./scripts/42-build.sh catalog
[10:51:02] catalog: PipelineRun nimba-build-catalog-x7k2p (follow it: tkn pr logs -f ...)
[ OK ] catalog: pipeline finished (212s)
[ OK ] catalog: signed by Tekton Chains (4s)
[ OK ] catalog: 1234....dkr.ecr.us-east-1.amazonaws.com/nimba/catalog@sha256:9f1c...
    in ECR next to the image: sha256-9f1c....sig
    in ECR next to the image: sha256-9f1c....att
$ cosign verify --key .generated/cosign.pub --insecure-ignore-tlog 1234....amazonaws.com/nimba/catalog@sha256:9f1c...
Verification for ... -- The following checks were performed on each of these signatures:
  - The cosign claims were validated
  - The signatures were verified against the specified public key
```

### GitOps with Argo CD

OpenShift GitOps deploys `deploy/app/overlays/<env>` into `nimba-<env>`. The Argo CD **AppProject** limits the
blast radius of a bad commit: one source repository, three destination namespaces, and **no cluster-scoped
object** (`clusterResourceWhitelist: []`), so no commit can create a ClusterRole or a webhook.

The overlays differ only in what must differ: the namespace, an `ENVIRONMENT` value propagated by Kustomize
`replacements` into the Secrets Manager keys and the IAM role ARNs, and the **image digests**:

```yaml
images:
  - name: catalog
    newName: 123456789012.dkr.ecr.us-east-1.amazonaws.com/nimba/catalog
    digest: sha256:9f1c...
```

**Promotion never rebuilds.** `45-promote.sh dev uat` copies the digests of dev into uat and commits;
`45-promote.sh uat prod` does the same for prod. What runs in prod is, bit for bit, the image that was tested
in uat, with the signature created at build time. In a team, this commit is a pull request with a required
review: the Git history of `overlays/prod` becomes the change log of production.

The manifests themselves carry the hardening that the next modules will enforce: one service account per
service, `runAsNonRoot`, `allowPrivilegeEscalation: false`, all capabilities dropped, `seccompProfile:
RuntimeDefault`, a **read-only root filesystem** with small `emptyDir` volumes where a process must write
(`/tmp`, nginx's temp and log directories), probes, requests and limits, a `ResourceQuota` and a `LimitRange`
per namespace, and an edge-TLS route with HTTP redirected and HSTS.

## 9. Module 5: ACS, vulnerabilities and admission

```bash
./scripts/50-acs.sh
./scripts/55-acs-policies.sh
./scripts/42-build.sh all
```

### A slim Central

`50-acs.sh` first pauses dev and uat, then installs the RHACS operator, a `Central` and a `SecuredCluster`
in `stackrox`. The `Central` is reduced to fit (section 3):

```yaml
spec:
  central:
    resources: { requests: { cpu: 250m, memory: 1Gi }, limits: { cpu: "1", memory: 3Gi } }
    db:
      resources: { requests: { cpu: 250m, memory: 1Gi }, limits: { cpu: "1", memory: 2Gi } }
      persistence: { persistentVolumeClaim: { claimName: central-db, size: 20Gi } }
  scanner:
    scannerComponent: Disabled          # replaced by Scanner V4
  scannerV4:
    scannerComponent: Enabled
    indexer: { scaling: { autoScaling: Disabled, replicas: 1 }, resources: { requests: { cpu: 200m, memory: 1Gi } } }
    matcher: { scaling: { autoScaling: Disabled, replicas: 1 }, resources: { requests: { cpu: 200m, memory: 1536Mi } } }
```

The first start takes 5 to 15 minutes, mostly for Scanner V4 to load its vulnerability data. The script then
creates an **init bundle** (the certificates the secured cluster uses to talk to Central), applies the
`SecuredCluster` (Sensor, one admission controller replica, Collector in `CORE_BPF` mode on each node), waits
until the cluster is *HEALTHY* in Central, and creates an **API token** with the role *Continuous
Integration*, stored in `nimba/cicd/acs` and synchronised into `nimba-cicd`.

How does ACS read images in a private ECR? Sensor sees the `nimba-ecr-pull` pull secrets of the namespaces and
creates registry integrations from them automatically: the credentials renewed by External Secrets are also
the ones ACS uses.

### Policies as code

`55-acs-policies.sh` creates a **signature integration** with the cosign public key, then five policies
from `deploy/acs/policies/*.json.tpl` (updated in place on each run):

| Policy | Stage | Scope | Enforcement |
|---|---|---|---|
| `nimba - build: fixable critical CVE` | build | any image checked by `roxctl` | fail the build |
| `nimba - prod: fixable critical CVE` | deploy | `nimba-prod` | admission refuses (scale to zero) |
| `nimba - prod: image not signed by the pipeline` | deploy | `nimba-prod` | admission refuses |
| `nimba - prod: interactive shell in a pod` | runtime | `nimba-prod` | kill the pod |
| `nimba - package manager run in a running container` | runtime | three environments | alert |

A policy is a small JSON document. The signature rule, for instance:

```json
{
  "name": "nimba - prod: image not signed by the pipeline",
  "lifecycleStages": ["DEPLOY"],
  "scope": [{ "namespace": "nimba-prod" }],
  "enforcementActions": ["SCALE_TO_ZERO_ENFORCEMENT"],
  "policySections": [{ "policyGroups": [{
    "fieldName": "Image Signature Verified By",
    "values": [{ "value": "io.stackrox.signatureintegration.4b1f..." }]
  }] }]
}
```

Why "fixable" critical CVEs only? A critical CVE *with* a fix means the image is simply out of date: the build
should fail and the team rebuilds. A CVE *without* a fix cannot be solved by the team; blocking on it stops
every delivery without improving anything. It is tracked in ACS and accepted, deferred or mitigated with a
reason and an expiry date.

### The check in the pipeline

The task `acs-image-check` downloads `roxctl` from Central itself (always the server's version), and runs:

```bash
roxctl image scan  --image "${IMAGE}" --output table --severity CRITICAL,IMPORTANT
roxctl image sbom  --image "${IMAGE}" > sbom-<service>.spdx.json
roxctl image check --image "${IMAGE}" --output table     # fails on a "fail build" policy
```

With `42-build.sh all` the images go through it before being committed to dev. A failing check stops the
pipeline: the digest never reaches Git, so Argo CD never deploys it.

## 10. Module 6: Kyverno policies, audit then enforce

```bash
./scripts/60-kyverno.sh audit
./scripts/60-kyverno.sh enforce
```

Kyverno 1.18 is installed with Helm (chart 3.8.2), one replica per controller. Seven `ClusterPolicy` objects
match the namespaces labelled `nimba.io/env`:

| Policy | Applies to | Rule |
|---|---|---|
| `nimba-ecr-only` | dev, uat, prod | images from `<account>.dkr.ecr.<region>.amazonaws.com/nimba/*` only (M6) |
| `nimba-prod-digest-only` | prod | `image@sha256:...`, never a tag |
| `nimba-prod-verify-signature` | prod | cosign signature by the pipeline key (M4) |
| `nimba-pod-security-restricted` | dev, uat, prod | Pod Security Standard *restricted* (M7) |
| `nimba-require-resources` | dev, uat, prod | CPU and memory requests, memory limit |
| `nimba-clusterip-services-only` | dev, uat, prod | no NodePort, no LoadBalancer |
| `nimba-require-labels` | dev, uat, prod | standard labels (always Audit) |

The signature rule needs only the public key and read access to ECR, through the same ECR generator in the
`kyverno` namespace:

```yaml
verifyImages:
  - imageReferences: ["123456789012.dkr.ecr.us-east-1.amazonaws.com/nimba/*"]
    failureAction: Enforce
    mutateDigest: false
    verifyDigest: true
    required: true
    imageRegistryCredentials:
      secrets: ["nimba-ecr-pull"]
    attestors:
      - entries:
          - keys:
              publicKeys: |-
                -----BEGIN PUBLIC KEY-----
                ...
              rekor: { ignoreTlog: true }
              ctlog: { ignoreSCT: true }
```

`mutateDigest: false` matters with GitOps: if Kyverno rewrote tags into digests, the live object would differ
from Git and Argo CD would fight it forever. Our manifests already use digests, so Kyverno only verifies.

**Audit first, always.** In `audit` mode the policies only write `PolicyReports`. The script prints the
failures per namespace; once prod shows none, `enforce` switches the rules to blocking. Kyverno checks the
Deployment (thanks to its automatic rule generation for pod controllers), so a refused change fails at
`oc apply` or in Argo CD, instead of creating a ReplicaSet that silently has no pod.

On top of Kyverno, the namespaces carry the Kubernetes **Pod Security Admission** labels
(`pod-security.kubernetes.io/enforce: restricted`): a second, built-in line for M7 that does not depend on any
add-on being healthy.

## 11. Module 7: zero-trust network and runtime detection

```bash
./scripts/70-network-check.sh prod
./scripts/75-runtime-drill.sh
```

### NetworkPolicies

Each namespace starts with `default-deny-all` (ingress and egress), then each flow of the architecture is
opened explicitly on both ends: DNS to `openshift-dns`; the router to `frontend`; `frontend` to catalog, cart
and orders; `orders` to catalog and cart; `payment` to orders; catalog and orders to PostgreSQL, cart to
Redis (by VPC CIDR and port); orders and payment to HTTPS for the AWS APIs.

In prod, an OVN-Kubernetes **EgressFirewall** narrows "HTTPS anywhere" to the AWS endpoints by DNS name:

```yaml
apiVersion: k8s.ovn.org/v1
kind: EgressFirewall
metadata:
  name: default
spec:
  egress:
    - { type: Allow, to: { cidrSelector: 10.0.0.0/16 } }
    - { type: Allow, to: { dnsName: sqs.us-east-1.amazonaws.com } }
    - { type: Allow, to: { dnsName: sts.us-east-1.amazonaws.com } }
    - { type: Deny,  to: { cidrSelector: 0.0.0.0/0 } }
```

`70-network-check.sh` tests every flow from inside the pods, with Python sockets (and `curl` in the nginx
pod), never with a shell, for a reason that will be clear in a minute:

```
[11:20:13] nimba-prod: allowed flows
  PASS   frontend  -> catalog:8080        open   frontend calls the catalog
  PASS   orders    -> catalog:8080        open   orders reads prices
  PASS   payment   -> orders:8080         open   payment reports the result
  PASS   cart      -> nimba-redis...:6379 open   cart -> Redis
  PASS   orders    -> sqs.us-east-1.amazonaws.com:443 open orders -> SQS
[11:20:41] nimba-prod: denied flows
  PASS   payment   -> catalog:8080        closed payment only talks to orders
  PASS   cart      -> nimba-db...:5432    closed cart has no database
  PASS   catalog   -> 1.1.1.1:443         closed catalog has no Internet access
  PASS   orders    -> example.com:443     closed prod EgressFirewall: only AWS endpoints
[ OK ] network: all checks passed in nimba-prod
```

Note the two independent barriers around `/internal` of the orders service: the frontend never proxies it,
and only the payment pods may open a connection to orders besides the frontend. The shared token is a third.

### Runtime: a shell in production

Collector watches the processes of every container with eBPF. `75-runtime-drill.sh` does what an attacker
with a stolen kubeconfig would do, `oc exec ... -- sh`, in a prod pod:

```
[11:24:02] shell in nimba-prod/catalog-7d9f8c6b5-q2m4x
uid=1000680000(1000680000) gid=0(root) groups=0(root),1000680000
command terminated with exit code 137
[ OK ] pod catalog-7d9f8c6b5-q2m4x killed by ACS (12s)
[ OK ] Deployment replaced it (31s)
  alert 6b0e...: nimba - prod: interactive shell in a pod, deployment catalog, 2026-12-13T11:24:05Z
[ OK ] the attacker lost the pod; the on-call engineer has an alert with the process, user and time
```

The service does not suffer: the Deployment recreates the pod from the same signed image, without the
attacker's session. The runbook (section 3) says what the on-call engineer does with the alert.

## 12. Module 8: Compliance Operator on HCP

```bash
./scripts/80-compliance.sh
```

On ROSA HCP the control plane (API server, etcd) runs in Red Hat's account, outside yours. The Compliance
Operator can therefore check **node profiles only**, which is Red Hat's documented position for HCP: the
*platform* profiles target components you neither access nor operate. This is the shared responsibility
model in practice, and the report says so explicitly.

```yaml
apiVersion: compliance.openshift.io/v1alpha1
kind: ScanSetting
metadata:
  name: nimba-weekly
roles: [worker]
schedule: "0 3 * * 0"
autoApplyRemediations: false
---
apiVersion: compliance.openshift.io/v1alpha1
kind: ScanSettingBinding
metadata:
  name: nimba-node-compliance
profiles:
  - { apiGroup: compliance.openshift.io/v1alpha1, kind: Profile, name: ocp4-cis-node }
  - { apiGroup: compliance.openshift.io/v1alpha1, kind: Profile, name: ocp4-pci-dss-node }
settingsRef: { apiGroup: compliance.openshift.io/v1alpha1, kind: ScanSetting, name: nimba-weekly }
```

The script waits for the scans and writes `.generated/compliance-report.md`: a summary per scan and the list of
failed checks sorted by severity.

```
  ocp4-cis-node-worker             PASS  ...  FAIL ...  MANUAL ...
  ocp4-pci-dss-node-worker         PASS  ...  FAIL ...  MANUAL ...
[ OK ] report: .generated/compliance-report.md
```

**Remediations are never applied automatically.** On self-managed OpenShift they are MachineConfigs; on HCP
node configuration belongs to the node pool and is reconciled by the service, so a MachineConfig cannot be
applied as is. Each failure is triaged: fixed through a machine pool setting (kubelet configuration, tuning),
documented as Red Hat's side of the responsibility, or accepted with a reason, an owner and a review date
(a `TailoredProfile` can disable a rule that does not apply, with its rationale).

## 13. Module 9: attack drills and evidence

```bash
./scripts/90-attack-drills.sh
./scripts/95-verify.sh
```

The drills use `oc apply --dry-run=server`: the admission chain (SCC, Pod Security, Kyverno, ACS) runs for real,
but nothing is created.

```
[11:40:02] M4: an image built on a laptop (not signed by the pipeline) deployed to prod
  PASS unsigned image refused in nimba-prod
       admission webhook "mutate.kyverno.svc-fail" denied the request: ... nimba-prod-verify-signature ... no signatures found
[11:40:09] M4 (control): the signed image that runs in prod is accepted
  PASS signed image accepted in nimba-prod
[11:40:11] M6: an image from Docker Hub
  PASS image outside the nimba ECR repositories refused
       ... nimba-ecr-only ... Images must come from 1234....dkr.ecr.us-east-1.amazonaws.com/nimba/.
[11:40:12] M7: a privileged root container
  PASS privileged container refused
       ... violates PodSecurity "restricted:latest": privileged ...
[11:40:13] M7: a NodePort service, a second door next to the router
  PASS NodePort service refused
[11:40:15] M5: an old image with critical CVEs, checked like the pipeline does
  PASS build would fail on nginx:1.14.0
       policies violated: nimba - build: fixable critical CVE, ...
[11:40:16] M1/M2: secrets in Git
  PASS no credential in the tracked files
  PASS .generated/ (local outputs) is never committed
[11:40:17] M9: shell in a production pod
  PASS shell in nimba-prod: pod killed and alert raised
[ OK ] 9 drills, all stopped by the expected control
```

The "control" drill matters as much as the others: a policy that refuses everything also passes the attack
tests. Proving that the legitimate path still works is part of the evidence.

`95-verify.sh` is what you hand to the auditor (with the compliance report and the Git history of
`overlays/prod`): one line per threat, measured now.

```
Threat control                                                         state
M1   secrets synchronised from Secrets Manager (all ExternalSecrets Ready) OK
M2   no AWS access key in any nimba pod (found: 0)                        OK
M2   IAM user nimba-naive deleted                                         OK
M3   prod orders-db password last changed 2026-12-13                      OK
M4   prod images with a Chains signature in ECR (missing: 0)              OK
M4   Kyverno verifies signatures in prod (Enforce)                        OK
M5   ACS nimba policies enabled (5/5)                                     OK
M5   active deploy-time violations in prod: 0                             OK
M9   ACS runtime policy 'shell in prod pod' kills the pod                 OK
M6   Kyverno rules in Enforce: 6 (registry, digest, signature, ...)       OK
M7   Kyverno report: failed checks in prod: 0                             OK
M8   default-deny NetworkPolicy in 3/3 environments                       OK
M8   EgressFirewall in prod                                               OK
M10  Compliance Operator: failed node checks ... (details: ...)           REPORTED
```

## 14. From lab to production

The lab takes shortcuts to fit the budget. Each one is deliberate, and each has a production answer.

| Lab | Production |
|---|---|
| dev, uat and prod on one cluster | prod on its own cluster (or at least its own node pool), so that a dev mistake cannot starve prod |
| one RDS instance and one Redis node for all environments | one Multi-AZ RDS and one Redis replication group for prod, smaller shared ones for non-prod |
| ACS Central on the same small cluster, one replica | one Central for the fleet (ACS Cloud Service or a dedicated cluster), default sizing |
| ACS admission `failurePolicy: Ignore` | `Fail`, with 3 admission controller replicas |
| Kyverno 1 replica | 3 admission controller replicas, PodDisruptionBudget |
| promotion by a script | promotion by pull request, required review, branch protection on `main` |
| pipeline started by a script | webhook trigger (Pipelines as Code) on push and pull request |
| rotation by a script | Secrets Manager rotation function on a schedule, alternating users, Reloader |
| cosign key pair | keyless signing with a private Fulcio/Rekor (Red Hat Trusted Artifact Signer), or a KMS-backed key |
| ClusterPolicy (Kyverno v1 API) | Kyverno is moving to `ValidatingPolicy` and `ImageValidatingPolicy`; plan the migration |
| HTTPS egress to public AWS endpoints | VPC endpoints for SQS, STS, Secrets Manager and ECR: traffic never leaves the VPC |
| node scans only | plus ROSA's compliance attestations (PCI-DSS, SOC) for the managed part |

## 15. Teardown

```bash
./scripts/99-destroy.sh
./scripts/check-leftovers.sh
```

`99-destroy.sh` deletes the Argo CD applications and the `nimba-*` namespaces, ACS, Kyverno, the scans and the
Chains signing secret, the IAM user of module 2 if it still exists, and the Terraform stack: RDS, Redis, SQS,
ECR (with the images, signatures and attestations), the secrets (immediately, without recovery window) and the
IAM roles. The KMS key is scheduled for deletion in 7 days. The cluster is never touched; the OpenShift
GitOps, Pipelines and External Secrets operators stay (`--operators` removes External Secrets and the
Compliance Operator, `--with-state` the state bucket). `check-leftovers.sh` lists anything tagged
`Application=nimba`, any `nimba/*` secret, `nimba-*` role or `nimba/*` repository still present, and exits
with an error if the list is not empty.

## 16. What to remember

- **Start from threats, not tools.** Ten lines, each with a control and a proof, are what an auditor and an
  on-call engineer both understand.
- **Show the weakness before the fix.** The day-one deployment makes every later control concrete.
- **No secret in Git, no key in the cluster.** Secrets Manager is the source of truth, External Secrets the
  delivery, IAM roles for service accounts the identity. The application code does not change.
- **Sign at build, verify at admission, promote by digest.** The image in prod is the image that was built and
  tested, and two independent controllers check it.
- **Fail the build on what the team can fix.** Fixable critical CVEs break the pipeline; the rest is tracked
  with a reason and a date.
- **Audit, then enforce.** A policy that blocks on day one blocks the wrong things.
- **Deny by default on the network.** Open only the flows of the architecture, and test them both ways.
- **Detect what admission cannot prevent.** A shell in prod is not a configuration problem; runtime detection
  catches it and the platform heals itself.
- **Know your side of the shared responsibility.** On ROSA HCP you prove the nodes; Red Hat proves the control
  plane.
- **Size with requests.** On a small cluster, the architecture follows the budget: one replica, one build at a
  time, heavy components only when needed.

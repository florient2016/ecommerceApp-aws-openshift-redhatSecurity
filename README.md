# ROSA: a secure and compliant e-commerce platform

**Nimba Shop** is a small online shop built as microservices: a frontend, a product catalog, a shopping
cart, orders, and a simulated payment provider. It takes card payments, so it must show an auditor that
its secrets are protected, that only reviewed and signed images reach production, that its pods are
isolated and that its nodes follow a recognised benchmark.

This repository builds it on an **existing ROSA HCP cluster** (Red Hat OpenShift Service on AWS with Hosted
Control Planes) of only **2 x m5.xlarge workers**, with the security and compliance tooling a production
platform uses:

- **External Secrets Operator** + **AWS Secrets Manager**, with an IAM role per service account (STS web
  identity): no password in Git, no AWS key in the cluster, password rotation;
- **OpenShift Pipelines** (Tekton) + **Tekton Chains**: images built in the cluster, signed with cosign, with a
  SLSA provenance attestation;
- **OpenShift GitOps** (Argo CD): dev, uat and prod deployed from Git, promotion by image digest;
- **Red Hat Advanced Cluster Security** (ACS), self-hosted and slimmed down: vulnerability scanning in the
  pipeline, admission control in prod, runtime detection;
- **Kyverno**: admission policies (trusted registry, digests, signatures, pod security, resources);
- **NetworkPolicies** in zero trust and an **EgressFirewall** in prod;
- **Compliance Operator**: CIS and PCI-DSS node profiles and a report.

Full step-by-step article, with explanations: [docs/article.md](docs/article.md).
Operating procedures (what to do when a control fires): [docs/runbook.md](docs/runbook.md).

## Threats and controls

| # | Threat | Control | Script |
|---|--------|---------|--------|
| M1 | Database password in clear in Git or in a manifest | External Secrets + Secrets Manager (KMS) | `30-secrets.sh` |
| M2 | AWS access key stolen from a pod | No key: IAM role per service account (STS) | `30-secrets.sh` |
| M3 | Password that never changes | Rotation, resynchronised by the operator | `35-rotate-db-password.sh` |
| M4 | Image modified between build and prod | Tekton Chains signature, verified by Kyverno and ACS | `40-cicd.sh`, `60-kyverno.sh` |
| M5 | Image with a critical CVE in prod | `roxctl image check` in the pipeline, ACS admission in prod | `55-acs-policies.sh` |
| M6 | Image from an unknown registry | Kyverno: nimba ECR repositories only | `60-kyverno.sh` |
| M7 | Root, privileged or unbounded container | SCC + Pod Security + Kyverno | `60-kyverno.sh` |
| M8 | A compromised pod attacks the others | NetworkPolicies, EgressFirewall | `70-network-check.sh` |
| M9 | Shell opened in a production pod | ACS runtime policy: pod killed, alert | `75-runtime-drill.sh` |
| M10 | "Prove the nodes are compliant" | Compliance Operator, CIS + PCI-DSS node profiles | `80-compliance.sh` |

`90-attack-drills.sh` tries each attack; `95-verify.sh` prints the state of every control.

## Architecture

```mermaid
flowchart LR
  U((customer)) -- "HTTPS, HSTS" --> R[OpenShift router]
  subgraph C["ROSA HCP cluster, namespaces nimba-dev / uat / prod"]
    R --> F[frontend<br/>nginx]
    F --> CA[catalog]
    F --> CT[cart]
    F --> O[orders]
    O --> CA
    O --> CT
    P[payment<br/>worker] -- /internal --> O
    ESO[External Secrets<br/>Operator]
    K[Kyverno]
    ACS[ACS Central, Sensor,<br/>admission, Collector]
  end
  subgraph AWS
    RDS[(RDS PostgreSQL<br/>TLS, KMS)]
    RED[(ElastiCache Redis<br/>TLS, AUTH)]
    Q[[SQS orders<br/>+ DLQ, KMS]]
    SM[Secrets Manager<br/>nimba/env/*]
    ECR[(ECR nimba/*<br/>immutable, signed)]
  end
  CA --> RDS
  O --> RDS
  CT --> RED
  O -- "IAM role (STS)" --> Q
  Q --> P
  ESO -- "IAM role per namespace" --> SM
  K -. "verify signature" .-> ECR
```

Supply chain: `git push` → Tekton (`git-clone`, `buildah`, `acs-image-check`, `update-gitops`) → ECR
(`<commit>` tag, Chains adds `sha256-<digest>.sig` and `.att`) → commit of the digest in
`deploy/app/overlays/dev` → Argo CD → `45-promote.sh dev uat` → `45-promote.sh uat prod`.

## Naming: `nimba` everywhere

| Resource | Name |
|---|---|
| Namespaces | `nimba-dev`, `nimba-uat`, `nimba-prod` (labelled `nimba.io/env`), `nimba-cicd` |
| Module 2 namespace (deleted in module 3) | `nimba-naive` |
| ECR repositories | `nimba/frontend`, `nimba/catalog`, `nimba/cart`, `nimba/orders`, `nimba/payment` |
| RDS | instance `nimba-db`, databases and users `catalog_<env>`, `orders_<env>` |
| Redis / SQS | `nimba-redis` / `nimba-<env>-orders` + `nimba-<env>-orders-dlq` |
| Secrets Manager | `nimba/<env>/{catalog-db,orders-db,redis,payment}`, `nimba/cicd/{github,cosign,acs}` |
| IAM roles | `nimba-<env>-{eso,orders,payment}`, `nimba-ecr-pull`, `nimba-cicd-{eso,ecr-push}` |
| KMS key | `alias/nimba-ecommerce` |
| Argo CD | project `nimba`, applications `nimba-dev`, `nimba-uat`, `nimba-prod` |
| ACS / Kyverno | policies `nimba - ...` / `nimba-...` |
| Terraform state | `nimba-tfstate-<account>-<region>` |

AWS tags on everything: `Application=nimba`, `Component=ecommerce-security`, `Owner`, `ManagedBy`.

## Prerequisites

- An existing **ROSA HCP cluster in STS mode**, `ready`. 2 x m5.xlarge workers are enough (dev and uat are
  paused while ACS runs, see the article, section 3). Cluster-admin access.
- `aws` (v2), `rosa` (`rosa login --use-auth-code`), `oc`, `terraform` ≥ 1.10, `helm`, `cosign`, `jq`,
  `git`, `python3`, `openssl`, and `podman` (or docker) for module 2 only. `./scripts/install-prereqs.sh`
  installs terraform, helm and cosign (Linux or WSL2).
- **Your own fork of this repository** on GitHub, cloned locally, and a fine-grained token with
  *Contents: read and write* on that fork only. Argo CD reads the fork; the pipeline commits image digests to it.
- One kubeconfig for the project:
  ```bash
  KUBECONFIG=~/.kube/nimba oc login <api-url> -u <admin-user>
  ```

## Run it, module by module

```bash
cp config/common.env.example config/common.env   # edit: cluster, region, fork URL, GitHub user
./scripts/00-preflight.sh                         # tools, cluster, free CPU and memory
./scripts/10-infra.sh                             # module 1: AWS services (15 min)
./scripts/20-naive.sh                             # module 2: the insecure "day one" version
./scripts/30-secrets.sh                           # module 3: External Secrets, IAM roles, no more keys
./scripts/35-rotate-db-password.sh dev catalog    #           password rotation
./scripts/40-cicd.sh                              # module 4: Pipelines, Chains, Argo CD
./scripts/42-build.sh all                         #           build, sign, deploy to dev
./scripts/45-promote.sh dev uat                   #           promotion by digest
./scripts/45-promote.sh uat prod
./scripts/50-acs.sh                               # module 5: ACS (pauses dev and uat)
./scripts/55-acs-policies.sh                      #           signature integration and policies
./scripts/42-build.sh all                         #           rebuild, now with the ACS check
./scripts/60-kyverno.sh audit                     # module 6: Kyverno, reports only
./scripts/60-kyverno.sh enforce                   #           then blocking
./scripts/70-network-check.sh prod                # module 7: network flows
./scripts/75-runtime-drill.sh                     #           shell in prod: pod killed
./scripts/80-compliance.sh                        # module 8: CIS and PCI-DSS node scans
./scripts/90-attack-drills.sh                     # module 9: every attack, every control
./scripts/95-verify.sh                            #           the evidence table
./scripts/env-resume.sh dev uat                   # when ACS is gone or the cluster has room
./scripts/99-destroy.sh && ./scripts/check-leftovers.sh
```

`./scripts/lint.sh` runs every check that needs no AWS account and no cluster (also in GitHub Actions).

## Cost

The cluster is not created here. The platform adds about **0.05 USD per hour** (RDS db.t4g.micro,
ElastiCache cache.t4g.micro, 15 secrets, one KMS key, a few images), about 1 USD per day left running. The
2 x m5.xlarge ROSA HCP cluster itself costs about 1 USD per hour. `99-destroy.sh` removes everything the
project created; `check-leftovers.sh` proves it.

## Repository layout

```
app/                     five microservices (Python FastAPI, nginx), UBI 9 based Containerfiles
terraform/00-bootstrap   S3 bucket of the Terraform state
terraform/10-aws-services KMS, RDS, Redis, SQS, ECR, Secrets Manager, IAM roles for service accounts
deploy/naive             module 2 only, deliberately insecure
deploy/platform          namespaces, External Secrets operand
deploy/app               Kustomize base + overlays dev / uat / prod (what Argo CD deploys)
deploy/cicd              Tekton tasks, pipeline, secrets, Chains signing key
deploy/gitops            Argo CD project, applications, RBAC
deploy/acs               Central and SecuredCluster (slim), signature integration, policies
deploy/kyverno           Helm values, ECR credentials, policies
deploy/compliance        ScanSetting and ScanSettingBinding
scripts/                 numbered scripts, 00 to 99
docs/                    article and runbook
```

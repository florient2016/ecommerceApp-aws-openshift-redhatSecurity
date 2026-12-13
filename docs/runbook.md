# Runbook: Nimba Shop security controls on ROSA

Operating procedures for the people who run the platform. Each section starts from a symptom, gives the
commands to understand it, the decision to take, and how to check that it is solved.

Conventions: commands use `oc` on the project kubeconfig (`export KUBECONFIG=~/.kube/nimba`) and the AWS CLI
in the account and region of `config/common.env`. Namespaces: `nimba-dev`, `nimba-uat`, `nimba-prod`,
`nimba-cicd`. Every control is described in [article.md](article.md).

| # | Symptom | Section |
|---|---------|---------|
| 1 | A deployment to prod is refused (Argo CD "SyncError", pods not created) | [1](#1-a-deployment-to-prod-is-refused) |
| 2 | The pipeline fails at `acs-check` | [2](#2-the-pipeline-fails-at-acs-check) |
| 3 | ACS killed a prod pod / "interactive shell" alert | [3](#3-acs-killed-a-production-pod) |
| 4 | A secret may have leaked | [4](#4-a-secret-may-have-leaked) |
| 5 | `ExternalSecret` not Ready, pods in `CreateContainerConfigError` | [5](#5-externalsecret-not-ready) |
| 6 | `ImagePullBackOff` on a nimba image | [6](#6-imagepullbackoff-on-a-nimba-image) |
| 7 | The cosign signing key may be compromised | [7](#7-signing-key-compromised) |
| 8 | Nothing can be created in the nimba namespaces, webhook timeouts | [8](#8-admission-webhook-down) |
| 9 | Compliance scan shows new FAIL results | [9](#9-new-compliance-failures) |
| 10 | Cluster full: pods `Pending` | [10](#10-cluster-full) |
| 11 | Routine: daily, weekly, before an audit | [11](#11-routine-checks) |
| 12 | End of the lab: teardown | [12](#12-teardown) |

---

## 1. A deployment to prod is refused

**Symptoms.** Argo CD shows `nimba-prod` *OutOfSync* or *Degraded*, a ReplicaSet has 0 pods, or `oc apply`
answers `admission webhook ... denied the request`.

**Find who refused and why.**

```bash
oc -n nimba-prod get events --sort-by=.lastTimestamp | tail -20
oc -n nimba-prod describe rs -l app.kubernetes.io/name=<service> | grep -A3 -i 'denied\|forbidden'
oc -n openshift-gitops get applications.argoproj.io nimba-prod -o jsonpath='{.status.operationState.message}'; echo
```

| Message contains | Control | Meaning |
|---|---|---|
| `validate.kyverno.svc` + `nimba-prod-verify-signature` | Kyverno | image not signed by the pipeline key, or signature not readable |
| `nimba-ecr-only` | Kyverno | image outside `<account>.dkr.ecr.<region>.amazonaws.com/nimba/` |
| `nimba-prod-digest-only` | Kyverno | image referenced by tag in prod |
| `nimba-pod-security-restricted`, `violates PodSecurity` | Kyverno / Pod Security | root, privileged, missing `securityContext` |
| `nimba-require-resources` | Kyverno | container without requests or memory limit |
| `policy.stackrox.io` / `Red Hat Advanced Cluster Security` | ACS admission | `nimba - prod: image not signed` or `nimba - prod: fixable critical CVE` |
| `unable to validate against any security context constraint` | OpenShift SCC | the pod asks for rights `restricted-v2` does not give |

**Decide.**

- *The image is legitimate but was not built by the pipeline* (manual build, hotfix from a laptop): it does not
  go to prod. Rebuild it: `scripts/42-build.sh <service>`, then promote `45-promote.sh dev uat` and
  `45-promote.sh uat prod`.
- *The image is signed but Kyverno cannot read the signature*: check the registry credentials of Kyverno
  (`oc -n kyverno get externalsecret nimba-ecr-pull`, section 6) and that the signature exists:
  ```bash
  cosign verify --key .generated/cosign.pub --insecure-ignore-tlog <registry>/nimba/<service>@<digest>
  aws ecr describe-images --repository-name nimba/<service> --image-ids imageTag=sha256-<hex>.sig
  ```
- *A fixable critical CVE*: rebuild on an up-to-date base image (section 2). Do not weaken the policy.
- *A real emergency* (prod is down, the fix is ready but cannot pass a control in time): see
  [Emergency bypass](#emergency-bypass). It is recorded and reviewed.

**Check.** `oc -n openshift-gitops get applications.argoproj.io nimba-prod` shows *Synced / Healthy*, and
`scripts/95-verify.sh` shows M4 and M5 OK.

### Emergency bypass

Only with the approval of the service owner and the security on-call, written in the incident ticket.

- ACS: annotate the Deployment `admission.stackrox.io/break-glass: "<ticket>"`. ACS lets it through and
  raises an alert "Emergency Deployment Annotation": the bypass is itself visible.
- Kyverno: create a `PolicyException` limited to the namespace, the Deployment name and the rule, with an
  expiry date in its description, in Git. Never switch a whole policy to `Audit` in prod.
- Within 24 hours: rebuild through the pipeline, remove the annotation or the exception, check
  `95-verify.sh`.

## 2. The pipeline fails at `acs-check`

```bash
tkn pr list -n nimba-cicd | head -5
tkn pr logs <pipelinerun> -n nimba-cicd -t acs-check
```

- `nimba - build: fixable critical CVE`: the table lists the component, the CVE and the fixed version.
  Update the base image (`registry.access.redhat.com/ubi9/...`, a rebuild pulls the latest) or the Python
  dependency in `requirements.txt`, commit, rebuild.
- `401` / `403` from Central: the API token expired or was revoked. Recreate it: delete the value
  (`aws secretsmanager put-secret-value --secret-id nimba/cicd/acs --secret-string '{}'`), then
  `scripts/50-acs.sh` writes a new one; the ExternalSecret `acs-api` picks it up within 10 minutes.
- `connection refused` / TLS error: Central is down (`oc -n stackrox get pods`) or the CA changed
  (`scripts/50-acs.sh` recreates the `acs-ca` ConfigMap).

A CVE without fix (`Fixable: false`) does not fail the build by design: it is tracked in ACS
(*Vulnerability Management*) and accepted or deferred there, with a reason and an expiry.

## 3. ACS killed a production pod

**Symptoms.** Alert `nimba - prod: interactive shell in a pod`; a pod of `nimba-prod` restarted.

Treat it as a security incident until proven otherwise.

1. **Who.** ACS console → *Violations* → the alert: process, arguments, container, time. Then the
   OpenShift audit log for the `exec` (ROSA forwards it to CloudWatch when audit log forwarding is enabled):
   ```bash
   aws logs filter-log-events --log-group-name <audit-log-group> \
     --filter-pattern '{ $.objectRef.subresource = "exec" && $.objectRef.namespace = "nimba-prod" }' \
     --start-time $(( ($(date +%s) - 3600) * 1000 )) --query 'events[].message' --output text | head
   ```
2. **Known operator?** The change process was bypassed: remind the rule (logs and metrics, never a shell
   in prod), close the alert in ACS with the explanation.
3. **Unknown or stolen identity?** Revoke the user's sessions (`oc delete oauthaccesstokens -l ...` or in
   the identity provider), rotate the secrets the pod could read (section 4), look for other activity of
   that identity in the audit log, escalate.

The pod was replaced by its Deployment from the same signed image: the service is not degraded.

## 4. A secret may have leaked

Any secret seen outside its place (Git, a ticket, a chat, a log, a laptop) is considered leaked.

| Secret | Rotation |
|---|---|
| Database password `nimba/<env>/{catalog,orders}-db` | `scripts/35-rotate-db-password.sh <env> <catalog\|orders>` |
| RDS master password | `aws rds modify-db-instance --db-instance-identifier nimba-db --rotate-master-user-password --apply-immediately` |
| Redis AUTH token | `aws elasticache modify-replication-group --replication-group-id nimba-redis --auth-token <new> --auth-token-update-strategy ROTATE --apply-immediately`, then the new value in `nimba/<env>/redis` for every env, then `oc rollout restart deploy/cart` |
| `nimba/<env>/payment` (HMAC key, internal token) | new values in Secrets Manager, then restart `orders` and `payment` together |
| GitHub token `nimba/cicd/github` | revoke it on GitHub, create a new fine-grained token, `put-secret-value` |
| Cosign key `nimba/cicd/cosign` | section 7 |
| ACS API token `nimba/cicd/acs` | revoke in ACS (*Platform Configuration → Integrations → API Token*), section 2 |

After a rotation: `oc -n nimba-<env> get externalsecrets` all `Ready`, `scripts/95-verify.sh` M1 OK, and
search the leak source (`git log -S '<first chars>'`) to remove it from history if needed.

An AWS access key found anywhere: there should be none (M2). Deactivate it immediately
(`aws iam update-access-key --status Inactive`), find its user, delete it, and check CloudTrail for its use.

## 5. ExternalSecret not Ready

```bash
oc -n nimba-<env> get externalsecrets
oc -n nimba-<env> describe externalsecret <name> | tail -15
oc -n external-secrets logs deploy/external-secrets --since=15m | grep -i error | tail
```

| Error | Cause | Fix |
|---|---|---|
| `AccessDenied ... AssumeRoleWithWebIdentity` | trust policy does not match the service account, or wrong role ARN annotation | `oc -n nimba-<env> get sa eso-reader -o yaml`; the role `nimba-<env>-eso` must trust `system:serviceaccount:nimba-<env>:eso-reader` |
| `AccessDeniedException ... GetSecretValue` | the role reads `nimba/<env>/*` only | the key of the ExternalSecret must start with `nimba/<env>/` |
| `ResourceNotFoundException` | the secret does not exist or has no value | `aws secretsmanager describe-secret --secret-id <key>`; CI/CD secrets get their value from scripts 40 and 50 |
| `KMS ... AccessDenied` | role cannot decrypt | the role policy needs `kms:Decrypt` on `alias/nimba-ecommerce` |
| timeouts to `sts` / `secretsmanager` | operator egress blocked | `oc get externalsecretsconfig cluster -o yaml`: egress must be allowed |

Pods keep running with the last synchronised value while the ExternalSecret is in error; only new pods
fail. Force a refresh after the fix: `oc annotate externalsecret <name> force-sync=$(date +%s) --overwrite`.

## 6. ImagePullBackOff on a nimba image

```bash
oc -n nimba-<env> describe pod <pod> | grep -A5 Events
oc -n nimba-<env> get externalsecret nimba-ecr-pull -o jsonpath='{.status.refreshTime}{"\n"}'
```

- `no basic auth credentials` / `authorization token has expired`: the ECR token was not renewed. Check the
  ExternalSecret `nimba-ecr-pull` (section 5, role `nimba-ecr-pull`), force a refresh, delete the pod.
- `manifest unknown`: the digest in Git does not exist in ECR (lifecycle policy keeps 20 images per
  repository). Rebuild and promote.
- `denied ... kms`: the role `nimba-ecr-pull` needs `kms:Decrypt` (ECR images are KMS-encrypted).

## 7. Signing key compromised

A stolen private key lets an attacker sign images that Kyverno and ACS will accept. Act immediately.

1. Generate a new key pair and replace it in Secrets Manager:
   ```bash
   aws secretsmanager put-secret-value --secret-id nimba/cicd/cosign --secret-string '{}'   # invalidates
   ./scripts/40-cicd.sh      # sees no key, generates and stores a new pair, restarts Chains
   ```
2. Distribute the new public key: `./scripts/55-acs-policies.sh` (ACS signature integration) and
   `./scripts/60-kyverno.sh enforce` (Kyverno policy). From now on, images signed with the old key are refused.
3. Rebuild everything (`42-build.sh all`) and promote to uat and prod: the running prod pods keep running,
   but a restart would be refused until the new signed digests are deployed. Do it in a planned window.
4. Investigate how the key left `openshift-pipelines` / Secrets Manager (CloudTrail `GetSecretValue` on
   `nimba/cicd/cosign`, RBAC on `openshift-pipelines`).

## 8. Admission webhook down

**Symptoms.** `oc apply` in a nimba namespace hangs then fails with `failed calling webhook
"validate.kyverno.svc-fail"` or `context deadline exceeded`.

```bash
oc -n kyverno get pods
oc get validatingwebhookconfigurations | grep -i -E 'kyverno|stackrox'
```

- Kyverno pods not ready (OOM, node full): `oc -n kyverno describe pod`; raise the memory limit in
  `deploy/kyverno/values.yaml` and re-run `scripts/60-kyverno.sh enforce`. Kyverno webhooks fail *closed*
  for Enforce policies: that is intended, a broken controller must not let everything through.
- Kyverno cannot be fixed quickly and prod must be deployed: `helm -n kyverno upgrade ... --reuse-values
  --set admissionController.replicas=1` after freeing room, or, as a last resort and with approval, delete
  the `nimba-*` ClusterPolicies (they are in Git and in `.generated/kyverno-policies.yaml`) and re-apply
  them as soon as Kyverno is healthy.
- ACS admission is configured `failurePolicy: Ignore`: when ACS is down, deployments are not blocked by it,
  and Kyverno's signature check still applies.

## 9. New compliance failures

```bash
./scripts/80-compliance.sh               # rescans and rewrites .generated/compliance-report.md
oc -n openshift-compliance get compliancecheckresults -l compliance.openshift.io/check-status=FAIL
oc -n openshift-compliance get complianceremediations
```

For each FAIL: read the rule (`oc -n openshift-compliance get rule <rule> -o yaml`), then classify it:

- **Fixable by us** on ROSA HCP: through the machine pool (`rosa edit machinepool`, kubelet config, node
  tuning) or a cluster setting we own. Never `oc apply` a MachineConfig remediation: on HCP node
  configuration belongs to the node pool and is reconciled by the service.
- **Red Hat's responsibility** (managed components): reference the ROSA responsibility matrix in the report.
- **Accepted risk**: write down the reason, the owner and a review date. A `TailoredProfile` can disable a
  rule that does not apply, with a rationale, so that the report stays meaningful.

## 10. Cluster full

The cluster has 2 x m5.xlarge workers. Kubernetes schedules on *requests*.

```bash
oc describe nodes | grep -A7 'Allocated resources'
oc get pods -A --field-selector=status.phase=Pending
./scripts/00-preflight.sh
```

Order of relief: pause dev and uat (`scripts/env-pause.sh dev uat`); delete finished PipelineRuns
(`tkn pr delete -n nimba-cicd --keep 3 -f`); stop the Compliance scans (they run weekly); as a last resort
scale ACS Scanner V4 matcher to 0 outside working hours (no new scans, admission and runtime still work).
Resume with `scripts/env-resume.sh dev uat`.

## 11. Routine checks

| When | What | How |
|---|---|---|
| Every day | prod controls all OK | `scripts/95-verify.sh` |
| Every day | new ACS violations in prod | ACS → Violations, filter `Namespace:nimba-prod` |
| Every week | fixable CVEs in running images | ACS → Vulnerability Management; rebuild affected services |
| Every week | Kyverno reports | `oc get policyreports -A \| grep nimba` |
| Every week | compliance scan | automatic (Sunday 03:00 UTC), read `.generated/compliance-report.md` after `80-compliance.sh` |
| Every 90 days | rotate database passwords and the GitHub token | section 4 |
| Before an audit | evidence pack | `95-verify.sh` output, compliance report, ACS *Compliance* reports, Git history of `deploy/app/overlays/prod`, Argo CD history, CloudTrail for `nimba/*` secrets |

## 12. Teardown

```bash
./scripts/99-destroy.sh            # cluster objects + AWS resources of the project
./scripts/99-destroy.sh --operators --with-state   # also External Secrets, Compliance and the state bucket
./scripts/check-leftovers.sh       # must print "nothing left of Nimba Shop"
```

The KMS key stays in *PendingDeletion* for 7 days (it can still be cancelled with
`aws kms cancel-key-deletion`); it costs nothing in that state. The cluster itself is never deleted by
these scripts.

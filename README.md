# orderflow-gitops

The desired state of the **orderflow platform**: a local Kubernetes cluster
that builds, deploys, observes and protects a small order service, with Git
as the only way to change what is running.

- Application code and CI: [orderflow-app](https://github.com/lvtchuai/orderflow-app)
- This repository: Helm chart, Argo CD applications, platform components, runbooks

> Status: **work in progress.** Phases 1 to 3 are complete. The roadmap below
> is the plan, and each box is ticked only when the "done when" check has been
> demonstrated.

## Goal

Show the full loop a platform team owns, on one laptop:

```
commit ─▶ CI (test, scan, sign) ─▶ image ─▶ Git (this repo) ─▶ Argo CD ─▶ cluster
                                                                            │
             automatic rollback ◀── analysis ◀── metrics, logs, traces ◀────┘
```

A release that makes users see errors should be caught by measurements and
rolled back without anyone touching `kubectl`.

## Roadmap

| Phase | Theme | Status |
|---|---|---|
| 1 | Application and CI | Done |
| 2 | Cluster and GitOps delivery | Done |
| 3 | Metrics and alerting | Done |
| 4 | Logs and traces | Next |
| 5 | Progressive delivery and scaling | Planned |
| 6 | Supply chain security and preview environments | Planned |
| 7 | Chaos, game days and documentation | Planned |

### Phase 1: Application and CI

- [x] Order API and worker with a Redis queue
- [x] Prometheus metrics, JSON logs, liveness and readiness endpoints
- [x] Fault injection (`ERROR_RATE`, `LATENCY_MS`) to simulate a bad release
- [x] Multi-stage image running as a non-root user
- [x] CI: lint, unit tests, image smoke test, Trivy scan
- [x] Multi-arch image published to GHCR, tagged with the commit SHA
- [x] `main` protected: changes go through pull requests with passing checks

**Done when:** a merge to `main` publishes a scanned image with no manual step.
Demonstrated in [orderflow-app#1](https://github.com/lvtchuai/orderflow-app/pull/1).

### Phase 2: Cluster and GitOps delivery

- [x] kind cluster with 3 nodes, created from a config file in this repository (`cluster/`)
- [x] Helm chart for the API, worker and Redis (probes, resource requests and limits, non-root security context) ([#1](https://github.com/lvtchuai/orderflow-gitops/pull/1))
- [x] Argo CD installed and managing itself through an app-of-apps ([#2](https://github.com/lvtchuai/orderflow-gitops/pull/2), `apps/argocd.yaml`)
- [x] `dev` and `prod` environments with separate values ([#7](https://github.com/lvtchuai/orderflow-gitops/pull/7))
- [x] Sealed Secrets, so no secret is stored in Git as plain text ([#5](https://github.com/lvtchuai/orderflow-gitops/pull/5), [#6](https://github.com/lvtchuai/orderflow-gitops/pull/6))
- [x] CI in `orderflow-app` updates the image tag in this repository after publishing ([orderflow-app#2](https://github.com/lvtchuai/orderflow-app/pull/2))

**Done when:** merging a change in `orderflow-app` results in the new version
running in `dev`, and reverting the commit here rolls it back.

**Demonstrated** on a 3-node kind cluster on a laptop. Each number is a single
measurement, not an average.

| What | How | Result |
|---|---|---|
| Deploy | Merge in `orderflow-app` ([#2](https://github.com/lvtchuai/orderflow-app/pull/2)), nobody runs `kubectl` | New version serving in `dev` after 393 s (pipeline 151 s, the rest is Argo CD polling Git) |
| Rollback | `git revert` of the deploy commit ([#8](https://github.com/lvtchuai/orderflow-gitops/pull/8)) | Previous version serving again after 150 s |
| Self-heal | `kubectl scale` the API by hand; delete a Service by hand | Reverted in 0.6 s; recreated in 1.8 s |
| Prune | Remove a resource from Git ([#4](https://github.com/lvtchuai/orderflow-gitops/pull/4)) | Deleted from the cluster on the next sync |
| Rebuild from nothing | `./cluster/bootstrap.sh` on a new cluster, sealing key restored from backup | `dev` and `prod` healthy, secrets decrypted, after 176 s |

The rebuild was later needed for real: the local Docker data, and the cluster
with it, was lost in a machine migration. With the full platform in Git (seven
applications by then, including monitoring and alerting), everything was
Synced and Healthy 212 s after the script started, with all four sealed
secrets decrypted by the restored key. That run also found two bugs in the
script, which only showed up on a machine in an unexpected state: it depended
on the machine's own Helm repository cache, and it could not be run a second
time once the sealing key was in place. Both are fixed.

The `dev` environment as Argo CD sees it: every resource comes from this
repository, and the `redis-auth` Secret is produced in the cluster from the
SealedSecret stored here.

![Argo CD resource tree of orderflow-dev: Services, Deployments, ReplicaSets and Pods, all Synced and Healthy, plus the SealedSecret that produces the redis-auth Secret](docs/img/argocd-orderflow-dev.jpg)

### Phase 3: Metrics and alerting

- [x] kube-prometheus-stack deployed by Argo CD ([#12](https://github.com/lvtchuai/orderflow-gitops/pull/12))
- [x] ServiceMonitors for the API and the worker (`charts/orderflow/templates/servicemonitors.yaml`)
- [x] Grafana dashboards stored as code (request rate, errors, latency, queue depth) (`platform/monitoring/manifests/dashboards/`)
- [x] SLOs for availability and latency, with burn-rate alerts generated by Sloth ([#19](https://github.com/lvtchuai/orderflow-gitops/pull/19), `charts/orderflow/templates/slo.yaml`)
- [x] Alertmanager routing alerts to chat (Telegram; token and chat id stored as a SealedSecret)
- [x] Every alert links to a runbook ([`docs/runbooks/`](docs/runbooks/))

**Done when:** turning on `ERROR_RATE` in `dev` produces a chat alert within
minutes, and the alert points to the runbook that explains what to do.

**Demonstrated** by simulating a bad release in `dev`
([#23](https://github.com/lvtchuai/orderflow-gitops/pull/23): half of the
`/orders` requests fail while the pods stay healthy) and responding to it by
the runbook. Each number is a single measurement.

| What | Result |
|---|---|
| Detection | The SLO alert fired in Prometheus 65 s after the bad version started serving |
| Notification | The Telegram message arrived 74 s after the bad version started serving |
| Response | The runbook's first cause matched; a `git revert` pull request ([#24](https://github.com/lvtchuai/orderflow-gitops/pull/24)) was merged 42 s after the message |
| Recovery | The fixed version was serving 174 s after the message; users saw errors for 248 s in total |

The test also found a real bug. Alerts fired for `prod`, which had no traffic:
both environments shared one SLO identity, so the prod alert read dev's data.
Every earlier test had applied one environment at a time. Fixed in
[#25](https://github.com/lvtchuai/orderflow-gitops/pull/25).

The alert from that test as it arrived in Telegram, at both severities, each
with a link to its runbook:

![Telegram chat showing two FIRING OrderflowApiErrorBudgetBurn messages for dev, one with severity page and one with severity ticket, each with a summary and a runbook link](docs/img/telegram-alert-delivery.jpg)

The application dashboard is a JSON file in this repository
(`platform/monitoring/manifests/dashboards/orderflow.json`); here it shows `dev`
under the steady traffic of its load generator:

![The orderflow dashboard in Grafana for dev: 4 requests per second, 0% errors, latency, queue depth and pod counts, with request rate by route and by status](docs/img/grafana-orderflow-dashboard.jpg)

The `prod` namespace in one of the dashboards that ship with the stack, with
CPU and memory measured against the requests and limits set in the chart:

![Grafana dashboard for the prod namespace: CPU and memory utilisation against requests and limits, and CPU usage per pod for the API, worker and Redis](docs/img/grafana-prod-compute-resources.jpg)

### Phase 4: Logs and traces

- [ ] Loki with a log collector
- [ ] OpenTelemetry instrumentation in the app, with the trace carried from the API through Redis to the worker
- [ ] Tempo for traces
- [ ] Grafana correlation between metrics, traces and logs

**Done when:** starting from an alert, one can reach the failing trace and the
exact log line without searching by hand.

### Phase 5: Progressive delivery and scaling

- [ ] Argo Rollouts canary for the API
- [ ] Analysis based on the Prometheus error rate, with automatic rollback
- [ ] A small demo page that shows each request by version and result
- [ ] k6 load test scripts
- [ ] KEDA scaling the worker on queue depth

**Done when:** a release with `ERROR_RATE` set is rolled back automatically,
and a load test shows workers scaling up and back down.

### Phase 6: Supply chain security and preview environments

- [ ] SBOM generated in CI
- [ ] Images signed with Cosign (keyless, using the GitHub Actions identity)
- [ ] Kyverno policy that admits only images signed by this project's pipeline
- [ ] A preview environment for every pull request (Argo CD ApplicationSet), removed when the pull request closes

**Done when:** deploying an unsigned image is rejected by the cluster, and
opening a pull request creates its own namespace.

### Phase 7: Chaos, game days and documentation

- [ ] Chaos Mesh experiments stored as code: pod kill, node failure, Redis outage
- [ ] Three game days, each with a timeline of what was detected and when
- [ ] Blameless postmortems in `docs/postmortems/`
- [ ] Runbooks in `docs/runbooks/`
- [ ] Architecture diagram
- [ ] Screenshots of each demonstrated behaviour
- [ ] Write-up of what was learned

**Done when:** someone new can read this README and understand the system,
its failure modes and how it recovers.

## How a change reaches the cluster

```
orderflow-app: merge -> test -> build and scan -> publish image
                                                     |
                                                     v
orderflow-gitops: CI commits the new tag to envs/dev/values.yaml
                                                     |
                                                     v
cluster: Argo CD notices the commit and rolls dev to the new image
```

- **dev** follows `main` of the application automatically.
- **prod** changes only when a person opens a pull request here that copies a
  tag from dev into `envs/prod/values.yaml`.
- **Rolling back** either environment is a `git revert` in this repository.

## Run it yourself

Requires Docker, [kind](https://kind.sigs.k8s.io/), kubectl and Helm.

```bash
./cluster/bootstrap.sh
```

The script creates the cluster, installs Argo CD and applies one root
application. Argo CD then pulls everything else from this repository. It
prints how to open the Argo CD UI when it finishes.

The SealedSecrets here are encrypted for one specific cluster key. Without a
backup of that key the applications start but stay not ready, until the
secrets are sealed again for the new cluster:

```bash
kubectl create secret generic redis-auth -n dev \
  --from-literal=password="$(openssl rand -hex 16)" --dry-run=client -o yaml \
  | kubeseal --format yaml > envs/dev/manifests/redis-auth.sealedsecret.yaml
```

## Repository layout

```
cluster/     kind configuration, bootstrap script, root application
apps/        Argo CD applications (app-of-apps): one file per deployed thing
charts/      Helm chart for orderflow, shared by every environment
envs/        per environment: values.yaml and manifests/ (sealed secrets)
platform/    configuration of cluster components (Argo CD)
docs/        runbooks, postmortems, diagrams (from Phase 7)
```

## Out of scope

Left out on purpose, to go deeper on the items above:

- Service mesh
- A secrets manager such as Vault
- Multiple clusters or regions
- A managed cloud cluster; cloud infrastructure is covered in a separate project

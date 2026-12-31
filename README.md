# orderflow-gitops

The desired state of the **orderflow platform**: a local Kubernetes cluster
that builds, deploys, observes and protects a small order service, with Git
as the only way to change what is running.

- Application code and CI: [orderflow-app](https://github.com/lvtchuai/orderflow-app)
- This repository: Helm chart, Argo CD applications, platform components, runbooks

> Status: **work in progress.** Phases 1 to 4 are complete. The roadmap below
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
| 4 | Logs and traces | Done |
| 5 | Progressive delivery and scaling | Next |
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

- [x] Loki with a log collector (Loki [#29](https://github.com/lvtchuai/orderflow-gitops/pull/29), Alloy [#30](https://github.com/lvtchuai/orderflow-gitops/pull/30), Loki data source in Grafana [#31](https://github.com/lvtchuai/orderflow-gitops/pull/31))
- [x] OpenTelemetry instrumentation in the app, with the trace carried from the API through Redis to the worker ([app #5](https://github.com/lvtchuai/orderflow-app/pull/5), [app #6](https://github.com/lvtchuai/orderflow-app/pull/6), [app #7](https://github.com/lvtchuai/orderflow-app/pull/7); switched on per environment by `tracing.endpoint` in the chart, [#33](https://github.com/lvtchuai/orderflow-gitops/pull/33))
- [x] Tempo for traces ([#32](https://github.com/lvtchuai/orderflow-gitops/pull/32))
- [x] Grafana correlation between metrics, traces and logs ([#34](https://github.com/lvtchuai/orderflow-gitops/pull/34): a log panel on the `orderflow` dashboard, **View trace** on every log line that has a trace id, **Related logs** on every trace)

**Done when:** starting from an alert, one can reach the failing trace and the
exact log line without searching by hand.

**Demonstrated** by repeating the Phase 3 fault in `dev` ([#35](https://github.com/lvtchuai/orderflow-gitops/pull/35): half of the
`/orders` requests fail) and following the alert to its cause through Grafana
only, without `kubectl`. Each number is a single measurement.

| What | Result |
|---|---|
| Detection | The SLO alert fired 152 s after the bad version started serving, and the Telegram message arrived within the next minute. With half of the requests failing, the one-hour window needs about 104 s to pass its 1.44% threshold |
| From alert to cause | Under 7 minutes from the Telegram message to the failing trace on screen, by this path: dashboard, log panel, **View trace**. This is an upper bound read from the timestamps of the message and of the screenshot below, not a stopwatch time |
| What the logs showed | 1,234 `request` lines with status 500 during the fault: 831 for `POST /orders` and 403 for `GET /orders/{order_id}` |
| What the trace showed | One span, `POST /orders` with status 500, and no Redis span. A healthy trace has six spans from two services. So the request failed inside the API before it reached Redis, and neither Redis nor the worker was involved |
| Recovery | Reverted by pull request ([#36](https://github.com/lvtchuai/orderflow-gitops/pull/36)); the fixed version was serving 72 s after the merge. The fault ran for 13 min 34 s while it was investigated, about 16% of the monthly error budget at steady traffic |
| Alert after the fix | The `page` alert stopped firing 30 minutes after the fixed version started serving, at the moment the fault left the alert's 30-minute window. The `ticket` alert was still firing then; its expression keeps it firing until the fault leaves the 6-hour window |

The test changed the runbook ([#37](https://github.com/lvtchuai/orderflow-gitops/pull/37)): its first checks now go through the
log panel and the trace, and it no longer says a `ticket` alert clears within
2 hours of the fix. The alert's second pair of windows ends with a 6-hour
window, so the correct figure is up to 6 hours.

A healthy order in Tempo. The API answers in 4 ms; the worker picks the order
up from Redis and its 202 ms of work belong to the same trace:

![A trace in Grafana for POST /orders with 2 services and 6 spans: the API span and its Redis command, then the worker's "process order" span with three Redis commands](docs/img/tempo-trace-api-and-worker.jpg)

A log line of the API in Loki. Grafana finds the `trace_id` field and offers
**View trace**, which opens that trace in Tempo:

![A JSON log line in Grafana Explore with method, route, status, duration, trace_id and span_id, and a View trace button above it](docs/img/loki-log-line-view-trace.jpg)

The failing request from the test, reached from its log line:

![A trace in Grafana marked "Error: 500" for POST /orders, with 1 service and 1 span](docs/img/tempo-failing-trace.jpg)

Two things the new signals found on their own:

- **A logging bug, in the first hour of having Loki.** Counting lines by
  logger showed the API writing every request twice, plus a line for every
  probe and scrape: 262 lines a minute from Uvicorn's access logger next to
  240 from the application's own. Fixed in [app #4](https://github.com/lvtchuai/orderflow-app/pull/4).
- **Version skew during a rolling update.** Right after tracing was switched
  on in `dev`, Tempo held 21 traces that started at the worker instead of the
  API, all within 8 seconds of the new pods starting. Old API pods were still
  creating orders without trace context while new workers processed them. The
  worker handles such orders normally, which is the case its unit tests cover.

**First promotion to `prod`** ([#38](https://github.com/lvtchuai/orderflow-gitops/pull/38)): `ea280e2` to `fa4dc86`, the tag that
had passed the test above in `dev`, with tracing switched on. Argo CD applied
it 32 s after the merge and all five new pods were ready 50 s after the merge.
The three API pods were replaced one at a time, with no restarts. A request to
`prod` then produced a six-span trace tagged `deployment.environment.name=prod`.
The promotion also carried the logging fix: the `prod` API wrote 330 lines in
the 5 minutes before it, every one a probe or a scrape, and 1 line in a
5-minute window after it, for the one real request.

Decisions, and what each one costs:

| Decision | Why | Cost |
|---|---|---|
| Loki as one process on a local disk, with the caches switched off | The cluster is a laptop. The chart's default chunk cache alone requests 9,830 Mi of memory | No redundancy; logs are kept for 48 hours and are lost when the cluster is rebuilt |
| Alloy as one Deployment that reads logs through the Kubernetes API | No host directories mounted and no privileged container | Every log line passes through the API server. A large cluster would use a DaemonSet that reads the node's log files |
| Four Loki labels only: namespace, pod, container, component | Each combination of label values is a separate stream. A trace id is unique per request, so as a label it would create one stream per request | Level, route, status and trace id stay in the JSON line, so filtering on them parses JSON at query time |
| The worker's polling loop creates no traces | It asks Redis for work all day; without a rule, every poll would be a trace. A sampler drops Redis spans that have no parent, and the worker continues the trace stored with the order | An order created without trace context starts a new, shorter trace at the worker |
| OTLP over gRPC to Tempo, port 4317 | It is the default of the OpenTelemetry exporter. Tempo also accepts OTLP over HTTP on 4318, used here only to send a test span with `curl` | None found at this size |
| Tempo without a volume, traces kept for 24 hours | Traces are for looking at recent requests, not for history | Traces are lost when the pod restarts |
| Tracing is off unless `tracing.endpoint` is set | The same image runs everywhere; the chart still installs on a cluster without Tempo, and `prod` got tracing only by promotion | One more value per environment |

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
platform/    configuration of cluster components (Argo CD, monitoring, Sloth, Loki, Alloy, Tempo)
docs/        runbooks, postmortems, diagrams (from Phase 7)
```

## Out of scope

Left out on purpose, to go deeper on the items above:

- Service mesh
- A secrets manager such as Vault
- Multiple clusters or regions
- A managed cloud cluster; cloud infrastructure is covered in a separate project

# Runbook: OrderflowApiLatencyBudgetBurn

## What this alert means

Too many requests to the order API are slow. The objective is 99% of requests
answered within 250 ms over 30 days, which leaves a budget of 1% of requests.
The alert fires when that budget is being used up too fast; `page` means act
now, `ticket` means look at it today.

The message says which environment (`Environment:`) it is about. The commands
below use `dev`; replace it with the environment in the message.

## Impact

Users wait longer for the API to answer. Requests still succeed unless the
error-budget alert is firing as well.

## First checks

1. **How slow, and since when.** Open the `orderflow` dashboard in Grafana,
   pick the environment and look at "Latency" (p50, p95, p99).

   ```bash
   kubectl --context kind-orderflow -n monitoring port-forward svc/monitoring-grafana 3000:80
   ```

   If only p99 moved, a small share of requests is affected. If p50 moved,
   every request is.

2. **Did something just deploy?**

   ```bash
   git log --oneline -5 -- envs/dev/values.yaml charts/
   ```

3. **Is latency injection switched on?** It must be `0` outside of a test.

   ```bash
   kubectl --context kind-orderflow -n dev get deploy orderflow-api \
     -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="LATENCY_MS")].value}{"\n"}'
   ```

4. **Is the API short of CPU?** In Grafana, open
   "Kubernetes / Compute Resources / Namespace (Pods)" for the environment.
   CPU usage close to the limit means the pods are being throttled.

5. **Is Redis slow?** Every request talks to Redis. Check its CPU on the same
   dashboard and that its pod is Ready.

## Common causes and what to do

| Cause | How to tell | Fix |
|---|---|---|
| A bad release | Latency rose right after a commit to `envs/<env>/values.yaml` | Roll back with `git revert <commit>` in this repository, through a pull request. |
| Latency injection left on | `LATENCY_MS` is not `0` | Set `api.latencyMs` back to `"0"` through a pull request. |
| More traffic than the pods can handle | Request rate is up; API CPU is at its limit | Raise `api.replicas` in `envs/<env>/values.yaml` through a pull request. |
| Redis is the bottleneck | Redis CPU is at its limit | Raise `redis.resources` in the environment's values. |

## How to know it is over

- p95 and p99 on the dashboard are back under 250 ms.
- The alert resolves later than the latency recovers, because it looks back
  over a time window: usually 5 to 30 minutes for `page`, up to 2 hours for
  `ticket`.

## Escalate

If the cause is not clear within 15 minutes, roll back to the last version
that worked first, and investigate afterwards.

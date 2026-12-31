# Runbook: OrderflowApiErrorBudgetBurn

## What this alert means

The order API is answering requests with server errors (5xx) fast enough to
use up its error budget. The objective is 99.9% of requests without a server
error over 30 days, which leaves a budget of 0.1%.

| Severity | Fires when the error ratio is above | Meaning |
|---|---|---|
| `page` | 1.44% over both the last 5 minutes and the last hour, or 0.6% over both the last 30 minutes and the last 6 hours | The budget is burning fast. Act now. |
| `ticket` | 0.3% over both the last 2 hours and the last day, or 0.1% over both the last 6 hours and the last 3 days | A slow leak. Look at it today. |

The message says which environment (`Environment:`) it is about. The commands
below use `dev`; replace it with the environment in the message.

## Impact

Users creating or reading orders get errors. Orders that were accepted keep
being processed by the workers.

## First checks

1. **How bad, and which route.** Open the `orderflow` dashboard in Grafana and
   pick the environment. Look at "Error ratio" and "Requests per second, by status".

   ```bash
   kubectl --context kind-orderflow -n monitoring port-forward svc/monitoring-grafana 3000:80
   ```

2. **Read the failing requests.** On the same dashboard, open the row "Logs".
   The panel "Failed requests, warnings and errors" lists every `request` line
   with a 5xx status, with its route and duration. No `kubectl` is needed.

3. **Open the trace of one failing request.** Expand a log line and click
   **View trace**. Compare it with a healthy `POST /orders` trace, which has
   six spans from two services:

   ```
   orderflow-api     POST /orders
   orderflow-api       HSET EXPIRE LPUSH      (Redis)
   orderflow-worker    process order
   orderflow-worker      EXISTS, HSET, HSET   (Redis)
   ```

   The first span that is missing or marked as an error says where to look.
   Example from the test on 2027-01-01: the failing trace had one span,
   `POST /orders` with status 500, and no Redis span. So the request failed
   inside the API before it reached Redis, and neither Redis nor the worker
   was involved.

   From a trace, **Related logs** shows every log line of that request, from
   the API and the worker. It runs `{namespace="dev"} |= "<trace id>"`.

   Traces exist only in environments where `tracing.endpoint` is set in
   `envs/<env>/values.yaml`. Without it, use the logs panel and step 6.

4. **Did something just deploy?** Most incidents follow a change.

   ```bash
   git log --oneline -5 -- envs/dev/values.yaml charts/
   ```

   The "Version per pod" table on the dashboard shows what is running now.

5. **Is fault injection switched on?** It must be `0` outside of a test.

   ```bash
   kubectl --context kind-orderflow -n dev get deploy orderflow-api \
     -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="ERROR_RATE")].value}{"\n"}'
   ```

6. **Are the pods and Redis healthy?**

   ```bash
   kubectl --context kind-orderflow -n dev get pods
   kubectl --context kind-orderflow -n dev logs deploy/orderflow-api --tail=50
   ```

   A response of 503 with "datastore unavailable" in the logs points at Redis,
   not at the API.

## Common causes and what to do

| Cause | How to tell | Fix |
|---|---|---|
| A bad release | Errors started right after a commit to `envs/<env>/values.yaml` | Roll back: `git revert <commit>` in this repository, open a pull request, merge. Argo CD applies it within about 3 minutes. Investigate after users are fine. |
| Fault injection left on | `ERROR_RATE` is not `0` | Set `api.errorRate` back to `"0"` in `envs/<env>/values.yaml` through a pull request. |
| Redis is down or unreachable | API pods are not Ready; responses are 503 | Check the Redis pod and the `redis-auth` Secret: `kubectl -n <env> get pods,secret,sealedsecret`. |

Change the cluster through Git, not with `kubectl edit`: Argo CD undoes manual
changes, and Git keeps the record of what was done during the incident.

## How to know it is over

- "Error ratio" on the dashboard is back to about 0%.
- The alert resolves **later than the errors stop**, because it looks back over
  a time window, and the longer the errors lasted, the longer it takes. Each
  alert has two pairs of windows and stays firing while either pair is above
  its threshold. What ends a pair is its short window: 5 or 30 minutes for
  `page`, 2 or 6 hours for `ticket`. So a `page` alert resolves 5 to 30 minutes
  after the fix, and a `ticket` alert can stay firing for up to 6 hours. That
  is expected.

## Escalate

If the cause is not clear within 15 minutes, roll back to the last version
that worked first, and investigate afterwards.

## After the incident

Write a short postmortem in `docs/postmortems/`: timeline, cause, what went
well, what did not, and what will change.

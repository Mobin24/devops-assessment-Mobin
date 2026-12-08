# DevOps Assessment: Build, Ship, Deploy and Monitor a Web Service

A small FastAPI service taken from source code to a production-ready, secure and observable state:
Docker, GitHub Actions (OIDC to AWS), Terraform on AWS EC2, Kubernetes on kind, and a full
Prometheus / Grafana / Loki / Alloy / Node Exporter / cAdvisor stack.

<!-- TODO(Phase 7): remove this status table before submission. -->
## Implementation status (temporary)

| Phase | Scope | Status |
|---|---|---|
| 0A | Repository foundation | Done |
| 1 | Application, tests, Docker, Compose | Done |
| 0B | Terraform bootstrap (state, ECR, OIDC, IAM) | Code and plan ready; apply waits for AWS access |
| 2 | Observability and monitoring | Done |
| 3 | Health script, systemd timer, PR CI | Not started |
| 4 | AWS infrastructure with Terraform | Not started |
| 5 | CD, deployment, smoke test, rollback | Not started |
| 6 | Kubernetes (kind) | Not started |
| 7 | Final documentation and cleanup | Not started |

## Table of contents

1. [Overview](#1-overview)
2. [Architecture](#2-architecture)
3. [Repository layout](#3-repository-layout)
4. [Prerequisites and running locally](#4-prerequisites-and-running-locally)
5. [Observability stack](#5-observability-stack)
6. [Running the tests](#6-running-the-tests)
7. [System health script](#7-system-health-script)
8. [CI/CD pipeline](#8-cicd-pipeline)
9. [Required secrets and variables](#9-required-secrets-and-variables)
10. [Kubernetes deployment](#10-kubernetes-deployment)
11. [Design decisions](#11-design-decisions)
12. [Security considerations](#12-security-considerations)
13. [Infrastructure as code (Terraform)](#13-infrastructure-as-code-terraform)
14. [Deployment and rollback strategy](#14-deployment-and-rollback-strategy)
15. [Monthly AWS cost estimate](#15-monthly-aws-cost-estimate)
16. [What I would improve with more time](#16-what-i-would-improve-with-more-time)
17. [AI usage note](#17-ai-usage-note)

## 1. Overview

<!-- TODO(Phase 7): final summary of what was built and links to evidence. -->

## 2. Architecture

<!-- TODO(Phase 7): diagram covering Code Commit -> CI (lint, test, scan) -> Registry -> EC2,
     the Kubernetes deployment flow, and metrics/log flow into Grafana. -->

## 3. Repository layout

<!-- TODO(Phase 7): annotated directory tree. -->

## 4. Prerequisites and running locally

### Prerequisites

| Tool | Version used | Needed for |
|---|---|---|
| Docker Engine with Compose v2 | 29.x / Compose v5 | Running the app and the observability stack |
| Python | 3.11 (same minor version as the image) | Running tests outside Docker |
| [uv](https://docs.astral.sh/uv/) (optional) | 0.13 | Creating a Python 3.11 virtualenv when the system Python is different |
| git, curl, jq | any recent | Cloning, calling endpoints, reading JSON |

<!-- TODO(Phase 0B-6): terraform, aws cli, kind, kubectl, shellcheck. -->

### Run the app with Docker Compose

```bash
git clone https://github.com/Mobin24/devops-assessment-Mobin.git
cd devops-assessment-Mobin
cp .env.example .env            # local values; .env is gitignored
docker compose up -d --build
docker compose ps               # STATUS shows "(healthy)" after about 10 s
```

```bash
$ curl -s localhost:8080/
{"message":"Hello from DevOps Task!","status":"running","version":"1.0.0"}

$ curl -s localhost:8080/health
{"status":"ok"}

$ curl -s localhost:8080/metrics | grep '^http_requests_total'
http_requests_total{method="GET",route="/",status="200"} 1.0
http_requests_total{method="GET",route="/health",status="200"} 1.0
```

Stop with `docker compose down`. The container gets SIGTERM, finishes in-flight requests and
exits with code 0 (see [`p1-sigterm-shutdown.txt`](docs/evidence/p1-sigterm-shutdown.txt)).

### Configuration

All configuration comes from environment variables. `app/config.py` is the only module
that reads them, and invalid values stop the app at startup with a clear error.

| Variable | Default | Description |
|---|---|---|
| `PORT` | `8080` | Listen port inside the container |
| `LOG_LEVEL` | `INFO` | `DEBUG`, `INFO`, `WARNING`, `ERROR` or `CRITICAL` |
| `ENVIRONMENT` | unset | Environment name (`local`, `staging`, `production`) |
| `APP_VERSION` | `0.0.0-dev` | Returned by `GET /`; baked into the image from `VERSION` |
| `FAULT_INJECTION_ENABLED` | `false` | Local alerting demo only (see below) |

### Endpoints, metrics and logs

| Endpoint | Purpose |
|---|---|
| `GET /` | Service info and version |
| `GET /health` | Liveness and readiness. The service has no dependencies, so "can answer HTTP" means both. |
| `GET /metrics` | Prometheus text format |

| Metric | Type | Labels |
|---|---|---|
| `http_requests_total` | counter | `method`, `route`, `status` |
| `http_request_errors_total` | counter (5xx only) | `method`, `route`, `status` |
| `http_request_duration_seconds` | histogram | `method`, `route` |
| `app_info` | info | `version`, `environment` |

Label cardinality is bounded: `route` is the route template, never the raw URL. All unknown
paths share the label `unmatched`, and HTTP methods outside a fixed list become `OTHER`. An
"error" means a 5xx response; 4xx responses are client mistakes and are visible only in
`http_requests_total`.

Each request writes one JSON line to stdout:

```json
{"timestamp": "2026-12-08T06:43:21.630Z", "level": "info", "logger": "app.request", "message": "request", "method": "GET", "path": "/", "route": "/", "status": 200, "latency_ms": 1.3}
```

Successful `/health` and `/metrics` requests are logged at `DEBUG`, so health checks and
Prometheus scrapes do not flood the logs. They are still counted in the metrics.

### Fault injection (local alerting demo only)

To demonstrate the error-rate alert, `GET /` can return a deliberate HTTP 500. All three
conditions must be true:

1. `ENVIRONMENT` is exactly `local`
2. `FAULT_INJECTION_ENABLED` is exactly `true` (not `TRUE`, `1` or `yes`)
3. The request is `GET /` with the header `X-Test-Fault: 500`

`/health` and `/metrics` are never affected. In any other environment the flag is ignored
and one warning is logged at startup. Terraform, the deploy script and the Kubernetes
ConfigMap never set it. The code is still present in every image (the same image runs
everywhere), so this is listed under Security considerations.

### Docker image

| Property | Value |
|---|---|
| Final image size | **107 MB** on disk, **25.5 MB** compressed (the distroless base is 80.3 MB; dependencies and app add about 20.4 MB) |
| Base | `gcr.io/distroless/python3-debian12:nonroot`, pinned by multi-arch digest |
| Builder | `python:3.11-slim-bookworm`, pinned by digest (same Python 3.11 and glibc 2.36 as the runtime) |
| User | `65532:65532` (numeric, so Kubernetes `runAsNonRoot` can verify it) |
| Shell | none |
| HEALTHCHECK | `["/usr/bin/python3.11", "-m", "app.healthcheck"]`, a stdlib-only probe, because there is no curl in the image |
| Entrypoint | exec form; Python is PID 1 and receives SIGTERM |
| Labels | `org.opencontainers.image.{title,description,version,revision,source,base.name}` |

`.dockerignore` is an allow-list: only `app/` and `requirements.txt` enter the build
context, so `.env`, `.git`, tests and infrastructure code can never be copied into the
image by accident.

Build and inspect the image manually:

```bash
docker build --build-arg APP_VERSION=$(cat VERSION) --build-arg VCS_REF=$(git rev-parse HEAD) \
  -t devops-assessment:$(cat VERSION) .
docker images devops-assessment
```

The Compose service also runs with a read-only root filesystem, `cap_drop: [ALL]`,
`no-new-privileges`, a 256 MB / 0.5 CPU limit, `restart: unless-stopped` and Docker log
rotation (3 x 10 MB). It receives only its own variables, not the whole `.env`, so the
Grafana password added later never reaches the app container.

## 5. Observability stack

All six components run from the same `docker-compose.yml` under the `monitoring` profile.
Everything (data sources, dashboards, alert rules) is provisioned from files in this repository;
nothing is configured by hand in the UI.

```bash
cp .env.example .env                      # set GRAFANA_ADMIN_PASSWORD to something real
docker compose --profile monitoring up -d --build
docker compose --profile monitoring ps    # 7 containers, app/prometheus/grafana/cadvisor "healthy"
```

Open **http://localhost:3000** and log in with `GRAFANA_ADMIN_USER` / `GRAFANA_ADMIN_PASSWORD` from
`.env`. The dashboards are under **Dashboards → DevOps Assessment**: *Application*, *Host* and
*Containers*. Alert rules are under **Alerting → Alert rules** (data source-managed, from Prometheus).

### Data flow

```mermaid
flowchart LR
  subgraph host["Docker host"]
    app["app :8080<br/>/metrics + JSON logs"]
    ne["Node Exporter<br/>host network, 172.30.89.1:9100"]
    cad["cAdvisor :8080"]
    dock[("Docker daemon<br/>container logs")]
    subgraph net["monitoring network (no published ports)"]
      prom["Prometheus :9090<br/>15s scrape, 15d / 2GB, rules"]
      loki["Loki :3100<br/>7d retention"]
      alloy["Alloy<br/>docker discovery + JSON parse"]
    end
    graf["Grafana :3000<br/>(only published UI)"]
  end
  prom -- scrape --> app
  prom -- scrape --> ne
  prom -- scrape --> cad
  alloy -- "docker.sock (read logs)" --> dock
  alloy -- push --> loki
  graf -- PromQL --> prom
  graf -- LogQL --> loki
  user(["Browser"]) -- "http://localhost:3000" --> graf
```

Metrics are **pulled** (Prometheus scrapes three targets every 15 s). Logs are **pushed** (Alloy
tails every container through the Docker API and pushes to Loki).

| Component | Image (pinned) | Retention / key setting |
|---|---|---|
| Prometheus | `prom/prometheus:v3.16.0` | `--storage.tsdb.retention.time=15d` and `--storage.tsdb.retention.size=2GB` (whichever comes first) |
| Loki | `grafana/loki:3.7.2` | `retention_period: 168h` (7 days), deleted by the compactor |
| Grafana Alloy | `grafana/alloy:v1.22.0` | Docker service discovery, refresh every 15 s |
| Grafana | `grafana/grafana:13.3.2` | Anonymous access and sign-up disabled, admin from `.env` |
| Node Exporter | `prom/node-exporter:v1.13.1` | Host network, bound to the monitoring gateway only |
| cAdvisor | `ghcr.io/google/cadvisor:v0.61.1` | Only `cpu,memory,network,oom_event` metric groups |

### Network exposure

Only **Grafana (3000)** and the **app (8080)** publish ports. Prometheus, Loki, Alloy and
cAdvisor sit on the private bridge network `devops-assessment-monitoring` with no `ports:`
entry. The network is a normal bridge rather than `internal: true` because Docker cannot
publish ports (Grafana, app) from an internal-only network.

Node Exporter is the exception that needs explaining. In a bridge network it would report the
*container's* network interface, not the host's, so the "Host network" panel would be wrong.
It therefore runs with `network_mode: host`, but listens only on `172.30.89.1:9100`, the
gateway address of the monitoring network. Containers on that network can reach it, while
other machines on the LAN cannot (verified: a request from the LAN IP is refused). If
`172.30.89.0/24` clashes with a local network, change it in `docker-compose.yml` and
`monitoring/prometheus/prometheus.yml`.

### Mounts and privileges

No container runs `privileged`. Every container has `no-new-privileges` and drops every Linux
capability; the only one added back is `SYSLOG` for cAdvisor.

| Container | Mount / setting | Why |
|---|---|---|
| Node Exporter | `/:/host:ro,rslave` + `--path.rootfs=/host` | Read host `/proc`, `/sys` and filesystem sizes. Read-only; `rslave` picks up disks mounted later. |
| Node Exporter | `network_mode: host` | Real host interface counters (see above) |
| Node Exporter | `pid: host` | Host process and load view |
| cAdvisor | `/:/rootfs:ro` | Read container root filesystems |
| cAdvisor | `/var/run:/var/run:ro` | Docker socket, to map cgroups to container names |
| cAdvisor | `/sys:/sys:ro` | cgroup v2 hierarchy (CPU, memory, limits) |
| cAdvisor | `/var/lib/docker:ro` | Container metadata and layer storage |
| cAdvisor | `/dev/disk:ro`, device `/dev/kmsg` | Disk identities; kernel log for OOM-kill events |
| cAdvisor | `cap_drop: [ALL]`, `cap_add: [SYSLOG]` | Tested: every metric works with no capabilities. Reading `/dev/kmsg` for OOM-kill events needs `CAP_SYSLOG` when `kernel.dmesg_restrict=1` (Ubuntu's default); without it cAdvisor logs "disabling OOM events". |
| Alloy | `/var/run/docker.sock:ro` | Container discovery and log reading |

**Docker socket trade-off.** `:ro` only stops the socket file being replaced. Anything that can
talk to the Docker API is effectively root on the host. Alloy and cAdvisor are the only
containers that get it, both are pinned official images, and neither is reachable from
outside the host. In production I would read logs from files (`/var/lib/docker/containers`)
or use a socket proxy that allows only the read endpoints.

### Log parsing and label cardinality

Alloy discovers every container and attaches three **index labels**:

| Label | Values | Why it is a label |
|---|---|---|
| `container` | one per container (7) | Pick a container's stream |
| `service` | compose service name (7) | Stable across container re-creation |
| `level` | `debug`, `info`, `warning`, `error`, `critical` (app only) | The first filter during an incident |

Loki also adds `service_name` by itself (a copy of `service`); nothing else becomes a label.

For the app's JSON lines Alloy also extracts **`route`** and **`status`** as *structured
metadata*. They can be filtered in Grafana (`{service="app"} | route="/" | status="500"`)
but are not index labels, so a new route or status code never creates a new stream. All
other fields (`path`, `method`, `latency_ms`, `message`) stay in the line and are parsed at
query time with `| json`. Raw `path` is deliberately **not** a label: any URL a client sends
would create a new stream (unbounded cardinality). The same rule applies to metrics, where
`route` is the route template and unknown paths become `unmatched`.

Total: 7 services × at most 5 levels, so a few dozen streams however much traffic arrives.

### Dashboards

| Dashboard | Panels | Screenshot |
|---|---|---|
| **Application** | Up, version, request rate, 5xx %, p95 · 5xx % over time · p50/p95/p99 latency · **Loki logs panel next to the error and latency graphs** (filter by Level and Route) · rate by route · responses by status · log lines per minute by level | [`p2-dashboard-application.png`](docs/screenshots/p2-dashboard-application.png) |
| **Host** | CPU busy, memory, root disk, load per core, cores, uptime · CPU by mode · memory · disk used % per mount · disk I/O · network rx/tx · load averages | [`p2-dashboard-host.png`](docs/screenshots/p2-dashboard-host.png) |
| **Containers** | Memory usage **relative to the configured limit** · CPU relative to limit · CPU cores · memory working set · memory % of limit over time · network | [`p2-dashboard-containers.png`](docs/screenshots/p2-dashboard-containers.png) |

User-facing panels (rate, error %, latency) exclude `/health` and `/metrics`, so health checks
and scrapes do not hide real traffic. Every container in the stack has a memory limit, so the
"relative to limit" panels have a value for each service.

![Application dashboard](docs/screenshots/p2-dashboard-application.png)
![Host dashboard](docs/screenshots/p2-dashboard-host.png)
![Containers dashboard](docs/screenshots/p2-dashboard-containers.png)

### Alert rules

Defined in [`monitoring/prometheus/rules/alerts.yml`](monitoring/prometheus/rules/alerts.yml)
and visible in Grafana under Alerting. Thresholds are reasoned starting points; with real
traffic history I would tune them against observed baselines.

| Alert | Condition | `for` | Reasoning |
|---|---|---|---|
| **AppDown** (critical) | `up{job="app"} == 0` | 1m | A failed scrape is the most direct "service is gone" signal. 1m = 4 missed scrapes: ignores one slow scrape or a fast restart, but still pages within about a minute. |
| **HighErrorRate** (warning) | 5xx / all user requests > **5%** over 5m, and traffic > 0.1 req/s | 5m | 5% is far above normal noise for a service that should return no 5xx. Sustained for 5m, so a single failed deploy step or blip does not page. The traffic floor stops one failed request at night from being "100% errors". |
| **HostDiskUsageHigh** (warning) | filesystem used > **80%** | 10m | Disks fill slowly, so 10m ignores short spikes (log rotation, temp files) and 80% leaves time to act. Pseudo filesystems and the small EFI/boot partitions are excluded: on the test machine `/boot/efi` sits at 85% by design and would fire forever. |
| **ContainerMemoryNearLimit** (warning) | working set / memory limit > **90%** | 5m | Working set is what the OOM killer compares with the limit. 90% for 5m warns before a kill but ignores short allocation bursts. Containers without a limit are excluded. |

Demonstration ([`p2-alerts-demo.txt`](docs/evidence/p2-alerts-demo.txt)): with fault
injection enabled locally, 20% of requests to `/` failed for about 22 minutes while `/health`
answered 200 on all 1,260 checks. `HighErrorRate` went Pending at 07:54:11Z and Firing five
minutes later ([`p2-alert-firing.png`](docs/screenshots/p2-alert-firing.png)). Stopping the
app made `AppDown` Pending after one failed scrape and Firing after 1 minute; it resolved
within 30 seconds of the restart.

![HighErrorRate firing](docs/screenshots/p2-alert-firing.png)

### Walkthrough: "An error spike appears on the Application dashboard. How do you find the cause?"

1. **Confirm and size it.** On *Application*, the *Error rate (5xx %)* panel shows when the
   spike started and how big it is. *Responses by status code* tells whether it is all 500s
   or mixed, and *Request rate by route* whether traffic itself jumped.
2. **Read the failing requests next to the graph.** In the same view, set **Level = error**.
   The logs panel beside the graph now shows only failing requests for the same time range.
   Expand a line: `route`, `path`, `status` and `latency_ms` show which endpoint fails. Use
   **Route** to narrow further. *Log lines per minute by level* confirms the timing from the
   log side.
3. **Check whether latency moved too.** If p95/p99 rose with the errors, suspect a slow
   dependency or resource pressure. If errors are instant (low latency), suspect a code path
   or bad input.
4. **Correlate with resources.** On *Containers*, look at the app's *Memory % of limit*
   (near 100% means OOM kills and restarts) and CPU against its limit. On *Host*, check CPU,
   memory and disk for the same window.
5. **Check what changed.** Compare the spike start with the latest deploy (the `Version`
   stat and CI history). A new version at the same moment points to the release, and the
   fix is a rollback (section 14).
6. **Confirm the fix.** After the fix or rollback, the error panel should fall back to 0 and
   `HighErrorRate` should resolve.

![Investigating with Level = error](docs/screenshots/p2-investigation.png)

Applied to the demo: the expanded line read `"message": "fault injected"`, `route="/"`,
`status=500`, `latency_ms: 0.12`. The failure was instant rather than slow, the app's memory
peaked at 21.7% of its limit, host resources were flat and nothing had been deployed. That
points straight at a code path, in this case the fault-injection branch.

### Rebuilding from nothing

Everything in Grafana comes from files in the repository. The stack was removed together
with all of its volumes (`docker compose --profile monitoring down -v`) and started again.
With no manual steps, both datasources, the three dashboards, the three scrape targets and
the four alert rules came back, and every dashboard panel returned data
([`p2-reprovision.txt`](docs/evidence/p2-reprovision.txt)).

## 6. Running the tests

```bash
# Python 3.11 virtualenv (uv shown; python3.11 -m venv .venv works too)
uv venv --python 3.11 .venv
uv pip install --python .venv/bin/python -r requirements-dev.txt
source .venv/bin/activate

ruff check . && ruff format --check .                       # lint and formatting
pytest --cov=app --cov-report=term-missing --cov-report=xml  # tests and coverage
```

Current result: **54 tests passed, 98% coverage** ([`p1-pytest-coverage.txt`](docs/evidence/p1-pytest-coverage.txt)).
The only uncovered lines are the `uvicorn.run` entry point, which is exercised by the
container run and the SIGTERM test instead.

| File | Covers |
|---|---|
| `tests/test_root.py` | Exact JSON shape of `GET /`, 404 for unknown paths, docs endpoints disabled |
| `tests/test_health.py` | `/health` and the container probe (`app/healthcheck.py`): 200, non-200, connection refused, bad config |
| `tests/test_config.py` | Defaults, parsing, invalid `PORT` and `LOG_LEVEL`, strict `true` flag parsing |
| `tests/test_metrics.py` | Counters, histogram, route-template labels, `unmatched` and `OTHER` grouping, 5xx-only errors, JSON log fields |
| `tests/test_fault_injection.py` | Fault-injection matrix F1-F13 |

Fault-injection matrix (`pytest tests/test_fault_injection.py -v`):

| # | ENVIRONMENT | FAULT_INJECTION_ENABLED | Request | Expected |
|---|---|---|---|---|
| F1 | `local` | `true` | `GET /` + `X-Test-Fault: 500` | 500, error counter +1, error log line |
| F2 | `local` | `true` | `GET /` without header | 200 |
| F3 | `local` | `true` | `GET /` + `X-Test-Fault: 404` | 200 |
| F4 | `local` | `false` | `GET /` + header | 200 |
| F5 | unset | `true` | `GET /` + header | 200 |
| F6 / F7 | `staging` / `production` | `true` | `GET /` + header | 200, one warning logged |
| F8 | `Local` | `true` | `GET /` + header | 200 (case-sensitive) |
| F9 | `local` | `TRUE` / `True` / `1` / `yes` | `GET /` + header | 200 (only exact `true`) |
| F10 / F11 | `local` | `true` | `GET /health`, `GET /metrics` + header | 200 |
| F12 | `local` | `true` | `GET /unknown` + header | 404 |
| F13 | `local` | `true` | `/metrics` after F1 | request, error and histogram updated, `route="/"` |

## 7. System health script

<!-- TODO(Phase 3): usage, flags, exit codes, output prefixes, log rotation, systemd timer install. -->

## 8. CI/CD pipeline

<!-- TODO(Phase 3 and 5): PR gates, main pipeline, tagging, immutable-tag rerun rules. -->

## 9. Required secrets and variables

<!-- TODO(Phase 5): GitHub repository and environment variables; why no AWS secrets are needed. -->

## 10. Kubernetes deployment

<!-- TODO(Phase 6): kind cluster, add-ons, Secret approach, apply, rolling update and rollback
     commands with output, EKS production differences. -->

## 11. Design decisions

<!-- TODO(Phase 7): distroless vs Alpine, EC2 vs ECS vs EKS, ECR vs GHCR, SSM vs SSH, tagging,
     secrets, Loki labels, kind vs minikube, how deploy.sh reaches the server. -->

## 12. Security considerations

<!-- TODO(Phase 7): secrets, image scanning, IAM least privilege, network exposure, public /metrics,
     HTTP only, inactive fault-injection code, SSM root risk. -->

## 13. Infrastructure as code (Terraform)

<!-- TODO(Phase 0B, 4 and 5): bootstrap stack, infra stack, staging/production, plan and apply. -->

## 14. Deployment and rollback strategy

<!-- TODO(Phase 5): how a release reaches production, automatic and manual rollback,
     first-deploy limitation, single-instance downtime note. -->

## 15. Monthly AWS cost estimate

<!-- TODO(Phase 7): itemised estimate with stated assumptions and pricing date. -->

## 16. What I would improve with more time

<!-- TODO(Phase 7): honest limitations and next steps. -->

## 17. AI usage note

<!-- TODO(Phase 7): what AI tools were used for and how the work was verified. -->

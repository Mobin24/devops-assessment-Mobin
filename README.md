# DevOps Assessment: Build, Ship, Deploy and Monitor a Web Service

A small FastAPI service taken from source code to a production-ready, secure and observable state:
Docker, GitHub Actions (OIDC to AWS), Terraform on AWS EC2, Kubernetes on kind, and a full
Prometheus / Grafana / Loki / Alloy / Node Exporter / cAdvisor stack.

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

| Area | What is here | Where |
|---|---|---|
| **Application** | FastAPI service with `/`, `/health` and Prometheus `/metrics`, JSON logs, strict config checks, graceful shutdown | [section 4](#4-prerequisites-and-running-locally) |
| **Container** | multi-stage build on distroless Python 3.11, non-root, read-only, base pinned by digest, `HEALTHCHECK` without a shell | [section 4](#docker-image) |
| **Observability** | Prometheus, Grafana (3 provisioned dashboards), Loki + Alloy for logs, Node Exporter, cAdvisor, 4 alert rules | [section 5](#5-observability-stack) |
| **Health script** | Bash check of CPU, memory and disk with thresholds, JSON output, log rotation, run every 5 minutes by a systemd timer | [section 7](#7-system-health-script) |
| **CI** | 4 required checks on every PR: lint and tests, Dockerfile and shell lint, build + Trivy scan + health check, version bump | [section 8](#pull-request-checks) |
| **CD** | multi-arch image to ECR through GitHub OIDC (no AWS keys anywhere), deploy over SSM with smoke test and automatic rollback, manual rollback, production behind a reviewer | [section 8](#main-pipeline-continuous-delivery), [section 14](#14-deployment-and-rollback-strategy) |
| **Infrastructure** | Terraform: bootstrap stack (state bucket, ECR, OIDC roles) and one infra stack for staging and production (EC2, security group without SSH, least-privilege roles, CloudWatch Logs) | [section 13](#13-infrastructure-as-code-terraform) |
| **Kubernetes** | kind cluster with Kustomize: 2+ replicas, probes, limits, non-root, Ingress, HPA; zero-downtime update and rollback shown | [section 10](#10-kubernetes-deployment) |

Everything claimed here was run, and the output is in [`docs/evidence/`](docs/evidence)
(one file per check, named by phase) and [`docs/screenshots/`](docs/screenshots). Staging
on AWS was applied, tested with seven deploy and rollback scenarios, and destroyed;
production was planned but not applied. After testing, all AWS resources were removed
(section 13), so the AWS running cost is now zero.

## 2. Architecture

```mermaid
flowchart LR
    dev([Developer]) -->|pull request| prci

    subgraph gh["GitHub Actions"]
        prci["PR CI<br/>ruff + pytest<br/>hadolint + shellcheck<br/>build + Trivy + health<br/>VERSION check"]
        cd["CD on main<br/>build amd64 + arm64"]
        prci -->|"4 checks green,<br/>squash merge"| cd
    end

    subgraph aws["AWS ap-southeast-1"]
        oidc{{"OIDC roles<br/>ecr-push / deploy-staging /<br/>deploy-production"}}
        ecr[("ECR<br/>immutable tags<br/>sha-… and x.y.z")]
        ssm["SSM Run Command<br/>deploy.sh"]
        subgraph ec2s["EC2 per environment (Terraform)"]
            ec2["Docker: app container<br/>port 80, no SSH"]
        end
        cw[("CloudWatch Logs")]
    end

    cd -->|"short-lived credentials"| oidc
    cd -->|push| ecr
    cd -->|"staging, then production<br/>after reviewer approval"| ssm
    ssm -->|"pull, swap, smoke test,<br/>rollback on failure"| ec2
    ecr -->|pull| ec2
    ec2 -->|awslogs driver| cw

    subgraph local["Local machine"]
        subgraph compose["Docker Compose"]
            app["app :8080"]
            prom["Prometheus"]
            alloy["Alloy"]
            loki[("Loki")]
            graf["Grafana :3000"]
            node["Node Exporter"]
            cadv["cAdvisor"]
        end
        subgraph kind["kind cluster"]
            ing["ingress-nginx :8081"] --> svc["Service"] --> pods["Deployment<br/>2-5 pods (HPA)"]
        end
    end

    prom -->|"scrape /metrics"| app
    prom -->|scrape| node
    prom -->|scrape| cadv
    alloy -->|"container logs"| loki
    graf --> prom
    graf --> loki
    dev -->|"docker build + kind load"| pods
```

- **Delivery** (top): a pull request must pass four checks; the merge to `main` builds one
  multi-arch image, tags it with the commit SHA and the version, pushes it to ECR and
  deploys it over SSM to the EC2 instance of each environment. Every AWS call uses
  short-lived OIDC credentials limited to one job's purpose.
- **Kubernetes** (bottom right): the same image is loaded into kind and served by a
  Deployment behind ingress-nginx, scaled by the HPA.
- **Observability** (bottom left): Prometheus scrapes the app, the host and the containers;
  Alloy ships container logs to Loki; Grafana shows both and Prometheus evaluates the
  alert rules. On EC2 the container logs go to CloudWatch Logs.

## 3. Repository layout

How the folders work together, from a code change to a running, monitored service:

```mermaid
flowchart LR
    subgraph code["Source"]
        app["app/<br/>FastAPI service"]
        tests["tests/<br/>pytest"]
        docker["Dockerfile<br/>VERSION"]
    end
    subgraph ci[".github/workflows"]
        prci["pr-ci.yml<br/>lint, test, scan"]
        cd["cd-main.yml<br/>build, push, deploy"]
    end
    subgraph aws["AWS"]
        boot["terraform/bootstrap<br/>state bucket, ECR, OIDC roles"]
        infra["terraform/infra<br/>EC2, security group, logs"]
    end
    scripts["scripts/<br/>ssm-run.sh, deploy.sh,<br/>rollback.sh"]
    mon["monitoring/ +<br/>docker-compose.yml<br/>Prometheus, Grafana, Loki"]
    k8s["k8s/<br/>kind: Deployment, HPA,<br/>Ingress (Kustomize)"]
    health["scripts/system_health.sh<br/>+ systemd timer"]

    app --> prci
    tests --> prci
    docker --> prci
    prci -->|merge to main| cd
    boot -.->|roles, registry| cd
    cd -->|uses| scripts
    scripts -->|SSM Run Command| infra
    app -.->|metrics, logs| mon
    docker -->|kind load| k8s
```

Every file, with what it is for:

```text
.
├── app/                              FastAPI service
│   ├── main.py                       app factory, startup, uvicorn entry point
│   ├── config.py                     settings from environment variables, checked at start
│   ├── logging_config.py             JSON logs to stdout
│   ├── metrics.py                    Prometheus metrics (requests, latency, errors)
│   ├── middleware.py                 per-request metrics, access log, fault injection hook
│   ├── healthcheck.py                Docker HEALTHCHECK (no curl in a distroless image)
│   └── routes/                       /  /health  /metrics
├── tests/                            pytest: endpoints, config, metrics, fault injection
│
├── Dockerfile                        multi-stage, distroless Python 3.11, non-root, pinned digest
├── .dockerignore
├── VERSION                           release version, must be bumped when the image changes
├── requirements.txt                  runtime dependencies (pinned)
├── requirements-dev.txt              test and lint tools
├── pyproject.toml                    ruff, pytest and coverage settings
├── .env.example                      template for the local .env (the real one is git-ignored)
├── .trivyignore.yaml                 accepted CVEs, each with a reason and an expiry date
│
├── docker-compose.yml                app + full monitoring stack on one machine
├── monitoring/
│   ├── prometheus/                   scrape config and alert rules
│   ├── alloy/                        log collector: Docker logs to Loki
│   ├── loki/                         log storage config
│   └── grafana/                      provisioned data sources and 3 dashboards
│                                     (application, containers, host)
│
├── scripts/
│   ├── system_health.sh              CPU, memory and disk check with thresholds, JSON, log rotation
│   ├── systemd/                      service + timer: run the health check every 5 minutes
│   ├── ssm-run.sh                    CI side: sends deploy.sh to the instance through SSM, waits
│   ├── deploy.sh                     instance side: pull, swap, smoke test, automatic rollback
│   └── rollback.sh                   manual rollback to the previous tag
│
├── k8s/                              Kubernetes on kind (kubectl apply -k k8s/)
│   ├── kustomization.yaml            resource list and the image tag
│   ├── namespace.yaml                namespace with Pod Security "restricted"
│   ├── configmap.yaml                non-secret settings
│   ├── deployment.yaml               2 replicas, rolling update, probes, limits, non-root
│   ├── service.yaml, ingress.yaml    ClusterIP Service, ingress-nginx Ingress
│   ├── hpa.yaml                      CPU autoscaling, 2 to 5 pods
│   ├── secret.example.yaml           shape of the Secret only (the value is never in git)
│   └── kind/kind-config.yaml         one-node cluster, Ingress on localhost:8081
│
├── .github/
│   ├── workflows/
│   │   ├── pr-ci.yml                 4 required checks on every pull request
│   │   └── cd-main.yml               build multi-arch image, push to ECR, deploy, rollback
│   ├── dependabot.yml                weekly updates for actions, base images, Python,
│   │                                 Compose images and Terraform providers
│   ├── CODEOWNERS                    review is requested on every change
│   └── pull_request_template.md
│
├── terraform/
│   ├── bootstrap/                    applied once: S3 state bucket, ECR, GitHub OIDC, 3 CI roles
│   └── infra/                        one code base, two environments
│       ├── envs/                     staging / production: backend config and variables
│       ├── ec2.tf, iam.tf,           instance, instance role, security group,
│       │   security_group.tf, ...    CloudWatch log group
│       └── user_data.sh.tftpl        first boot: Docker, ECR credential helper, app settings
│
└── docs/
    ├── evidence/                     command output behind every claim in this README
    │                                 (p0b-…, p1-…, … p5-…: one prefix per phase)
    ├── screenshots/                  dashboards, alerts, CI runs, deploys, CloudWatch
    └── iam/operator-policy.json      permissions of the human operator who runs Terraform

CHANGELOG.md                          what changed in each release (1.0.0 to 1.0.3)
SECURITY.md                           how to report a vulnerability
LICENSE                               MIT
```

Files that are never committed: `.env`, `.env.k8s`, `*.tfstate`, `*.tfplan`, `.terraform/`
(see [`.gitignore`](.gitignore)).

## 4. Prerequisites and running locally

### Prerequisites

| Tool | Version used | Needed for |
|---|---|---|
| Docker Engine with Compose v2 | 29.x / Compose v5 | Running the app and the observability stack |
| Python | 3.11 (same minor version as the image) | Running tests outside Docker |
| [uv](https://docs.astral.sh/uv/) (optional) | 0.13 | Creating a Python 3.11 virtualenv when the system Python is different |
| git, curl, jq | any recent | Cloning, calling endpoints, reading JSON |

Only for the cloud and Kubernetes parts:

| Tool | Version used | Needed for |
|---|---|---|
| Terraform | 1.17 (1.10 or newer: S3 native state locking) | `terraform/` (section 13) |
| AWS CLI | v2 (2.35) with credentials of an operator user ([policy](docs/iam/operator-policy.json)) | Terraform, manual rollback |
| GitHub CLI `gh` | any recent | setting repository variables |
| kind | 0.33 | local Kubernetes cluster (section 10) |
| kubectl | 1.37 | Kubernetes (section 10) |
| shellcheck | 0.11 (or its Docker image, as in CI) | checking the shell scripts locally |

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
{"message":"Hello from DevOps Task!","status":"running","version":"1.0.3"}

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

[`scripts/system_health.sh`](scripts/system_health.sh) takes a quick health snapshot of a
Linux server: CPU usage, memory usage, disk usage of every real mounted filesystem, load
average and the top 5 processes by memory. It prints a report, appends it to a log file and
exits with a code that monitoring tools can use. It needs only Bash, coreutils, `procps` and
`util-linux` (`flock`), and passes `shellcheck` with no findings
([`p3-shellcheck.txt`](docs/evidence/p3-shellcheck.txt)).

```bash
./scripts/system_health.sh                          # defaults, text report
./scripts/system_health.sh --disk 80 --cpu 90 --mem 85
./scripts/system_health.sh --json | jq .            # one JSON object
./scripts/system_health.sh --help
```

| Flag | Default | Meaning |
|---|---|---|
| `--cpu N` | 90 | CPU warning threshold, percent |
| `--mem N` | 85 | memory warning threshold, percent |
| `--disk N` | 80 | disk warning threshold, percent, checked per filesystem |
| `--critical N` | 95 | critical level for all three checks |
| `--json` | off | print one JSON object; the log entry is the same JSON line |
| `--log FILE` | `./health_log.txt` | log file |
| `--max-size N` | 1048576 (1 MiB) | rotate the log at this size in bytes |
| `--keep N` | 5 | rotated copies to keep (`health_log.txt.1` … `.5`) |

**Exit codes and output**

| Exit | Meaning | Output |
|---|---|---|
| 0 | healthy | report only |
| 1 | a value is above its warning threshold | `[WARNING] ...` line per problem |
| 2 | a value is at or above the critical level | `[CRITICAL] ...` line per problem |
| 2 | bad argument or runtime error | `[ERROR] ...` on stderr, **nothing is written to the log** |

In JSON mode stdout is only the JSON object (the messages are inside it, under `messages`),
and the `[WARNING]`/`[CRITICAL]` lines also go to stderr. Process names and mount points are
escaped, so odd names cannot break the JSON.

**How the values are measured**

- **CPU**: two samples of `/proc/stat` one second apart (busy time / total time).
- **Memory**: `(MemTotal - MemAvailable) / MemTotal`. `MemAvailable` counts cache the kernel
  can free, so a full page cache does not look like a memory problem.
- **Disk**: `df -P` on every mounted filesystem except in-memory and virtual ones (`tmpfs`,
  `devtmpfs`, `overlay`, `squashfs`, …) and the `vfat` EFI boot partition. The EFI partition
  is small on purpose and only kernel or firmware updates fill it, so it would keep warning
  without anything being wrong. The Prometheus disk alert uses the same rule.
- **Load**: `/proc/loadavg`, shown with the number of cores (load is informational, not a
  threshold, because the task asks for CPU, memory and disk thresholds).

**Log rotation and locking.** Before each write the script checks the log size. At
`--max-size` it shifts `health_log.txt` → `.1` → `.2` …, and the oldest copy past `--keep`
is deleted, so disk use stays bounded at about `(keep + 1) × max-size`. Writes take an
exclusive `flock` on `health_log.txt.lock`, so two runs at the same moment (cron and a
manual run, for example) never mix their lines. The report is built in memory first and
written only after everything succeeded, which is why a failed run leaves no half entry.

Tests for every outcome are in [`p3-script-tests.txt`](docs/evidence/p3-script-tests.txt),
rotation and parallel runs in [`p3-rotation.txt`](docs/evidence/p3-rotation.txt).

### Running it every 5 minutes (systemd)

[`system-health.service`](scripts/systemd/system-health.service) runs the script once;
[`system-health.timer`](scripts/systemd/system-health.timer) starts it 2 minutes after boot
and then every 5 minutes.

```bash
sudo install -m 0755 scripts/system_health.sh /usr/local/bin/system_health.sh
sudo cp scripts/systemd/system-health.service scripts/systemd/system-health.timer /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now system-health.timer

systemctl list-timers system-health.timer           # next and last run
journalctl -u system-health.service -n 30           # output of recent runs
sudo tail /var/log/system-health/health_log.txt     # the log file
```

The service runs as a temporary unprivileged user (`DynamicUser=yes`) with no capabilities,
a read-only view of the system and no network. systemd creates
`/var/log/system-health/` for it. A run that ends with exit 1 or 2 shows as a failed unit.
That is intended: the problem is then visible in `systemctl --failed` and the journal, and
the timer keeps running. Install evidence: [`p3-timer.txt`](docs/evidence/p3-timer.txt).

A systemd timer was chosen over cron because each run is logged in the journal with its
exit code, overlapping runs are impossible (a oneshot unit is not started twice), and the
sandboxing options above are not available to a cron job.

## 8. CI/CD pipeline

### Pull request checks

[`.github/workflows/pr-ci.yml`](.github/workflows/pr-ci.yml) runs on every pull request to
`main`. The four jobs run in parallel, and branch protection requires all of them before a
merge.

| Job | What it checks | Fails when |
|---|---|---|
| **Lint and test (Python)** | `ruff check`, `ruff format --check`, `pytest` with coverage. The coverage table is added to the run summary and `coverage.xml` is uploaded as an artifact | a lint or format finding, or a failing test |
| **Lint Dockerfile and shell scripts** | `hadolint` on the `Dockerfile`, `shellcheck` on `scripts/*.sh` | any finding |
| **Build, scan and health check image** | builds the amd64 image (layer cache in GitHub Actions cache), scans it with Trivy, then starts it like production (read-only, no capabilities) and waits for Docker's own `HEALTHCHECK` to say `healthy` | a CRITICAL vulnerability, or the container does not become healthy within 90 s |
| **VERSION bumped when the app changes** | if `app/`, `requirements.txt` or the `Dockerfile` changed, `VERSION` must be a higher `MAJOR.MINOR.PATCH` than on `main` | app changed but `VERSION` did not go up |

The health-check step catches a broken `HEALTHCHECK` (wrong path, missing module) in the PR
instead of after a deploy, where it would make the rollback logic fire for no reason.

**Trivy.** The scan runs twice against the same cached database: one report of HIGH and
CRITICAL findings that never fails (for visibility) and one gate with `--exit-code 1` on
CRITICAL. Accepted findings live in [`.trivyignore.yaml`](.trivyignore.yaml), each with a
reason and an expiry date, after which it fails the pipeline again. Today two CRITICAL
findings are accepted: both are in the distroless Debian 12 base, Debian has no fixed
package, and neither code path is used by the app (SQLite and zlib's minizip). The Python
packages have no known vulnerabilities. Several HIGH findings already have a Debian fix but
Google has not rebuilt the `python3-debian12` distroless image yet; the pinned digest is the
newest one. Moving to a Debian 13 base would clear most of them; see section 16.

**Security of the PR workflow**

- `permissions: contents: read` only and no secrets, so nothing in a PR, including one from a
  fork, can reach AWS or push an image. Deployment credentials exist only in the `main`
  pipeline (section 8, Phase 5).
- Actions are pinned to full commit SHAs and tool images (hadolint, shellcheck, Trivy) to
  digests. A tag that is moved later, as happened to `aquasecurity/trivy-action` in March
  2026, cannot change what runs here.
- `persist-credentials: false` on checkout, so the job token is not left in `.git/config`.
- A newer push to the same PR cancels the older run (`concurrency`).

Evidence: a green run ([`p3-pr-ci-green.png`](docs/screenshots/p3-pr-ci-green.png)) and a
run where the gates fail on purpose ([`p3-pr-ci-red.png`](docs/screenshots/p3-pr-ci-red.png)).

### Main pipeline (continuous delivery)

> The CD workflow is **disabled** now, because the AWS resources were removed after testing
> (section 13). Its runs and logs are kept in the Actions tab and in `docs/evidence/`.

[`.github/workflows/cd-main.yml`](.github/workflows/cd-main.yml) runs on every push to
`main` that changes the image (`app/**`, `Dockerfile`, `requirements.txt`, `VERSION`; the
same files the PR version check watches). It can also be started by hand:
`action=build` (build and push only) or `action=rollback` (section 14).

```
build-push ──► deploy-staging ──► deploy-production
 (main role)    (staging role,      (production role, waits for a
                 gate variable)      required reviewer, gate variable)
```

| Job | What it does |
|---|---|
| **build-push** | Assumes the `ecr-push` role through OIDC, checks which tags already exist (below), builds **linux/amd64 and linux/arm64** with Buildx (QEMU for arm64) and the GitHub Actions layer cache, and pushes one multi-arch manifest list with two tags. |
| **deploy-staging** | Runs only when `STAGING_DEPLOY_ENABLED` is `true`. Assumes the staging deploy role and runs `scripts/ssm-run.sh staging deploy sha-…`, which sends `scripts/deploy.sh` to the staging instance through SSM. Then an **external smoke test** from the runner: `/health` must answer and `GET /` must report the new version. |
| **deploy-production** | Runs after staging succeeded, only when `PRODUCTION_DEPLOY_ENABLED` is `true`, and only after a **required reviewer approves** the `production` environment. The smoke test runs on the instance (production only accepts traffic from its allowed CIDRs). |

**Tags.** Every image gets `sha-<full 40-character commit SHA>` (exact, never reused) and
the semantic version from [`VERSION`](VERSION) (for people). There is no `latest`. Deploys
always use the `sha-` tag. The ECR lifecycle policy keeps the last 10 `sha-` images; when
one expires, its version tag goes with it, because both are tags of the same image.

**Immutable tags and reruns.** ECR refuses to overwrite a tag, so build-push looks before
it builds:

| `sha-…` in ECR | version in ECR | Action |
|---|---|---|
| yes | yes, same image | rerun of the same commit: skip the build, go straight to deploy |
| yes | no | an earlier run stopped after the first tag: add the version tag to the existing image (`put-image` with its manifest), then deploy |
| no | yes | `VERSION` was not bumped: fail before building, with a message |
| yes | yes, other image | the version already belongs to another release: fail |
| no | no | normal: build and push both tags |

**Deploy concurrency.** Each environment has its own concurrency group with
`cancel-in-progress: false`, so a second deploy waits for the first instead of cancelling
it half-way. On the instance, `deploy.sh` also takes a `flock`, so even a manual SSM command
cannot overlap a pipeline deploy.

**Script injection.** Values from the GitHub context (tags, inputs, outputs) reach shell
code only through `env:` variables, never pasted into the script text.

## 9. Required secrets and variables

**No secrets are needed.** GitHub Actions gets short-lived AWS credentials through OIDC,
and the role ARNs, region and repository name are identifiers, not secrets, so they are
plain variables. Values come from `terraform -chdir=terraform/bootstrap output`.

| Name | Where | Example | Used by |
|---|---|---|---|
| `AWS_REGION` | repository variable | `ap-southeast-1` | all CD jobs |
| `ECR_REPOSITORY` | repository variable | `devops-assessment` | build-push |
| `ECR_PUSH_ROLE_ARN` | repository variable | `arn:aws:iam::<account>:role/devops-assessment-ecr-push` | build-push |
| `STAGING_DEPLOY_ENABLED` | repository variable | `true` / `false` | gate for deploy-staging and staging rollback |
| `PRODUCTION_DEPLOY_ENABLED` | repository variable | `false` | gate for deploy-production and production rollback |
| `AWS_DEPLOY_ROLE_ARN` | **environment** variable on `staging` | `…:role/devops-assessment-deploy-staging` | deploy-staging |
| `AWS_DEPLOY_ROLE_ARN` | **environment** variable on `production` | `…:role/devops-assessment-deploy-production` | deploy-production |

```bash
gh variable set AWS_REGION --body ap-southeast-1
gh variable set ECR_REPOSITORY --body devops-assessment
gh variable set ECR_PUSH_ROLE_ARN --body "$(terraform -chdir=terraform/bootstrap output -raw ecr_push_role_arn)"
gh variable set STAGING_DEPLOY_ENABLED --body false
gh variable set PRODUCTION_DEPLOY_ENABLED --body false
gh variable set AWS_DEPLOY_ROLE_ARN --env staging    --body "<staging role ARN>"
gh variable set AWS_DEPLOY_ROLE_ARN --env production --body "<production role ARN>"
```

GitHub Environments: `staging` and `production` accept deployments only from protected
branches (`main`); `production` also has a required reviewer. The deploy roles trust only
their own environment, so a job without `environment: production` cannot assume the
production role, whatever its code says.

## 10. Kubernetes deployment

The same image runs on a local [kind](https://kind.sigs.k8s.io/) cluster, defined with plain
YAML and Kustomize in [`k8s/`](k8s). Tested with kind v0.33.0 (Kubernetes v1.37.0),
kubectl v1.37.3, ingress-nginx controller-v1.15.1 and metrics-server v0.9.1.

```
curl localhost:8081 ──► kind port mapping ──► ingress-nginx ──► Service app (ClusterIP)
                                                                      │
                          HPA (CPU, 2-5 pods) ──scales──► Deployment app: 2+ pods, non-root
                                  ▲                                   ▲
                           metrics-server                ConfigMap app-config + Secret app-secret
```

| File | What it defines |
|---|---|
| [`kind/kind-config.yaml`](k8s/kind/kind-config.yaml) | one node labelled for ingress, host port **8081** → node port 80 (80 is often taken on a laptop) |
| [`namespace.yaml`](k8s/namespace.yaml) | namespace with Pod Security **restricted** enforced: a pod that could run as root is rejected |
| [`configmap.yaml`](k8s/configmap.yaml) | `ENVIRONMENT=kind`, `LOG_LEVEL`, `PORT`. Fault injection is never set |
| [`deployment.yaml`](k8s/deployment.yaml) | 2 replicas, rolling update, probes, requests and limits, security context, Secret reference |
| [`service.yaml`](k8s/service.yaml), [`ingress.yaml`](k8s/ingress.yaml) | ClusterIP Service on port 80, Ingress for every host and `/` |
| [`hpa.yaml`](k8s/hpa.yaml) | CPU autoscaling, 2 to 5 pods at 70 % of the CPU request |
| [`kustomization.yaml`](k8s/kustomization.yaml) | the resource list and the **image tag** (`1.0.3`); the only place a release changes |
| [`secret.example.yaml`](k8s/secret.example.yaml) | the Secret's shape only, not applied, no value |

**Deployment details**

- **Rolling update without lost requests**: `maxSurge: 1`, `maxUnavailable: 0` (a new pod
  must be ready before an old one goes), `minReadySeconds: 5`.
- **Probes on `/health`**: a startup probe (up to 30 s to start), readiness (not ready =
  no traffic) and liveness (stuck = restart).
- **Clean shutdown**: a `preStop` sleep of 5 s lets ingress-nginx and the Service drop the
  pod before it gets SIGTERM; the app then finishes open requests within 8 s, well inside
  `terminationGracePeriodSeconds: 30`. The kubelet does the sleep itself, because the
  distroless image has no shell and no `sleep` binary.
- **Resources**: requests `100m` CPU / `96Mi`, limits `500m` / `256Mi`. One pod uses about
  5m CPU and 38Mi when idle.
- **Security context**: `runAsNonRoot`, user and group 65532, read-only root filesystem
  (only `/tmp` is a small `emptyDir`), no privilege escalation, all capabilities dropped,
  seccomp `RuntimeDefault`, no service account token (the app never calls the API).

**Secret approach.** The app has no real secret, so the Deployment shows the pattern with a
harmless `DEMO_SECRET_VALUE`, which the app neither reads nor logs. The value is generated
at deploy time into the git-ignored `.env.k8s` and loaded with `kubectl create secret`;
**no Secret value is in git**, and `kustomization.yaml` does not list a Secret. If the Secret
is missing, the pod stops with `CreateContainerConfigError`, so the mistake is visible
at once. Kubernetes Secrets are only base64 in etcd; in production the value would come
from AWS Secrets Manager (see "On EKS" below).

### Run it

```bash
# 1. Cluster and add-ons (pinned versions)
kind create cluster --name devops --config k8s/kind/kind-config.yaml
kubectl apply -f https://raw.githubusercontent.com/kubernetes/ingress-nginx/controller-v1.15.1/deploy/static/provider/kind/deploy.yaml
kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/download/v0.9.1/components.yaml
# kind kubelets use self-signed certificates
kubectl -n kube-system patch deployment metrics-server --type=json \
  -p '[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]'

# 2. Image: built locally and copied into the node, no registry needed
docker build --build-arg APP_VERSION=1.0.3 -t devops-assessment:1.0.3 .
kind load docker-image devops-assessment:1.0.3 --name devops

# 3. Secret (value never written to git), then everything else
kubectl apply -f k8s/namespace.yaml
echo "DEMO_SECRET_VALUE=$(openssl rand -hex 16)" > .env.k8s
kubectl -n devops-assessment create secret generic app-secret --from-env-file=.env.k8s
kubectl apply -k k8s/
kubectl -n devops-assessment rollout status deployment/app
curl -s http://localhost:8081/
# {"message":"Hello from DevOps Task!","status":"running","version":"1.0.3"}

# Clean up
kind delete cluster --name devops
```

Output: [cluster](docs/evidence/p6-cluster.txt), [add-ons](docs/evidence/p6-addons.txt),
[Secret](docs/evidence/p6-secret-created.txt) (value not printed),
[apply and checks](docs/evidence/p6-apply-verify.txt) (2 pods ready, the pod's security
context, Secret reference and probes, HPA reading `cpu: 5%/70%`).
The app through the Ingress in a browser: [screenshot](docs/screenshots/p6-k8s-browser.png).

### Autoscaling

A pod in the `default` namespace ran six parallel `curl` loops against the Service
([`p6-hpa-scale.txt`](docs/evidence/p6-hpa-scale.txt)):

```
15:31:53  cpu: 5%/70%    replicas=2
15:32:08  cpu: 162%/70%  replicas=2
15:32:23  cpu: 378%/70%  replicas=5     <- scaled up within 30 s
...       load stopped at 15:35
15:38:13  cpu: 5%/70%    replicas=5     <- waits for the 120 s scale-down window
15:38:33  cpu: 5%/70%    replicas=2
```

### Zero-downtime rolling update

While a loop sent a request through the Ingress every 0.1 s, the Deployment moved from
1.0.3 to 1.0.4 (an image built from the same code with `APP_VERSION=1.0.4`, only loaded into
kind; [`p6-rolling-update.txt`](docs/evidence/p6-rolling-update.txt)):

```console
$ kubectl -n devops-assessment set image deployment/app app=devops-assessment:1.0.4
deployment.apps/app image updated
$ kubectl -n devops-assessment rollout status deployment/app
Waiting for deployment "app" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "app" rollout to finish: 1 old replicas are pending termination...
deployment "app" successfully rolled out

# request loop: 520 requests, every one HTTP 200
    122   HTTP 200  version 1.0.3
    398   HTTP 200  version 1.0.4
```

For a real release the tag is changed in `kustomization.yaml` and applied with
`kubectl apply -k k8s/`; `set image` keeps the committed file at the released version.

### Rollback with `kubectl rollout undo`

Same request loop ([`p6-rollback.txt`](docs/evidence/p6-rollback.txt)):

```console
$ kubectl -n devops-assessment rollout history deployment/app
REVISION  CHANGE-CAUSE
1         <none>
2         update to 1.0.4
$ kubectl -n devops-assessment rollout undo deployment/app
deployment.apps/app rolled back
$ kubectl -n devops-assessment rollout status deployment/app
deployment "app" successfully rolled out
$ curl -s http://localhost:8081/
{"message":"Hello from DevOps Task!","status":"running","version":"1.0.3"}

# request loop: 482 requests, every one HTTP 200
    359   HTTP 200  version 1.0.3
    123   HTTP 200  version 1.0.4
```

`rollout undo` warns that it does not update the `last-applied-configuration` annotation.
That is fine here because the undo returns to exactly what `kustomization.yaml` says. In a
team, the lasting fix is a commit that sets the tag back, so the repository and the cluster
agree again.

### On EKS (production)

| Here (kind) | On EKS |
|---|---|
| ingress-nginx on a host port | **AWS Load Balancer Controller**: the Ingress becomes an ALB with an ACM certificate (HTTPS). ingress-nginx is being retired upstream, so the Gateway API is the longer-term choice |
| Secret from `.env.k8s` with `kubectl` | **AWS Secrets Manager + External Secrets Operator**, envelope encryption of Secrets with KMS |
| fixed single node | managed node groups with **Karpenter** (or Cluster Autoscaler), so pods added by the HPA get nodes |
| no cloud permissions | **IRSA / EKS Pod Identity**: each service account gets its own IAM role, no node-wide credentials |
| `kind load` | images pulled from **ECR** by `sha-` tag (the same images the CD pipeline builds) |
| one replica set on one node | `topologySpreadConstraints` across availability zones and a **PodDisruptionBudget** (`minAvailable: 1`) so node upgrades never take all pods |
| open pod network | **NetworkPolicy**: only the ingress controller may reach the app, only Prometheus may scrape it |
| monitoring with Docker Compose | **kube-prometheus-stack** and Loki installed with Helm, alerts to Alertmanager |
| `kubectl apply` by hand | GitOps (Argo CD or Flux) or a CD job with a production approval, as in section 8 |

## 11. Design decisions

| Decision | Chosen | Instead of | Why |
|---|---|---|---|
| Base image | **distroless Python 3.11** (`nonroot`) | Alpine, `python:slim` | No shell, no package manager, far fewer packages to patch and scan. Alpine's musl libc often needs wheels to be compiled and behaves differently from glibc. The cost: no `curl` for health checks (solved with `python -m app.healthcheck`) and no shell for debugging |
| Compute | **one EC2 instance per environment, Docker** | ECS Fargate, EKS | The task asks for EC2. For one small service ECS would be the next step (rolling deploys and a load balancer built in); EKS costs about $73/month for the control plane alone before any node |
| Registry | **ECR** | GHCR, Docker Hub | Same account and region as the servers: the instance pulls with its IAM role (credential helper), no registry password on the server, immutable tags and scan on push |
| Server access | **SSM Run Command** | SSH from CI | No port 22, no SSH key to store in GitHub or rotate, every command is logged in SSM and CloudTrail, and IAM decides which role reaches which instance (by tag) |
| How `deploy.sh` reaches the server | **sent with every deploy** (base64 in the SSM command) | baked into the AMI or user data, copied by S3 | The version in the repository is always the one that runs; no drift between servers, no extra bucket. Limit: the size of an SSM command (section 14) |
| Image tags | **`sha-<40 hex>` + `x.y.z`**, immutable, no `latest` | `latest`, short SHA | A deploy names one exact build; the version is for people. Immutable tags make "which image is running" a question with one answer |
| CI vs CD | **two workflows**: `pr-ci.yml` (no credentials) and `cd-main.yml` (OIDC) | one workflow with conditions | Code from a pull request, including from a fork, never runs where AWS credentials exist |
| Secrets | **none stored**: OIDC for CI, instance role for EC2, Grafana password in a git-ignored `.env`, Kubernetes Secret created from a git-ignored file | GitHub secrets with AWS keys | Nothing long-lived can leak because nothing long-lived exists. Role ARNs are identifiers, so they are plain variables |
| IAM | **three roles** (push, deploy staging, deploy production), each trusting exactly one GitHub subject | one CI role | A compromised staging job cannot touch production or the registry (proven live, section 14) |
| Terraform state | **S3 with native locking**, one state per environment; bootstrap state local | DynamoDB lock table, one shared state | Terraform 1.10+ locks with a conditional write, so no extra table. Separate states mean a staging apply can never change production |
| Network | **default VPC**, public subnet, only port 80 in, only 443 out | custom VPC with private subnets and NAT | Allowed by the task and saves a NAT gateway (about $43/month plus data processing). With a load balancer, the instance would move to a private subnet |
| Loki labels | **`container`, `service`, `level` only**; `route` and `status` as structured metadata | path or status as labels | Bounded stream count (a few dozen) whatever the traffic; high-cardinality fields are parsed at query time |
| Local Kubernetes | **kind** | minikube, k3d | Runs as Docker containers (no VM), starts in under a minute, has an official ingress-nginx setup and is what Kubernetes itself uses for CI |
| Kubernetes config | **plain YAML + Kustomize** | Helm | Fewer moving parts for one service; the image tag lives in one place. Helm would pay off with several environments or packages to share |

## 12. Security considerations

**Secrets management**

- No AWS access keys exist in GitHub or on servers. CI gets credentials for one job through
  OIDC; the instance uses its role through IMDSv2 (hop limit 1, so containers cannot read
  it).
- The only real secret is the Grafana admin password, in a git-ignored `.env`
  (`.env.example` holds placeholders). The Kubernetes demo Secret is generated at deploy
  time and never written to git (section 10).
- History was scanned for secrets, state files and keys before submission
  ([`p7-secret-scan.txt`](docs/evidence/p7-secret-scan.txt)). The AWS account ID is masked
  in all evidence and screenshots.

**Image and supply chain**

- Distroless base pinned by digest, non-root user 65532, no shell.
- Trivy in every PR: CRITICAL findings block the merge, HIGH findings are reported.
  Accepted findings have a written reason and an expiry date (section 8). ECR scans again
  on push.
- GitHub Actions pinned to commit SHAs, CI tool images pinned to digests, Python
  dependencies pinned to exact versions, Terraform providers locked with hashes.
- Dependabot ([`.github/dependabot.yml`](.github/dependabot.yml)) opens a weekly PR per
  ecosystem to move those pins forward, so pinning does not mean falling behind on fixes.
  Every such PR goes through the same four checks.

**IAM, least privilege** (details in section 13, live proof in section 14)

| Identity | Can | Cannot |
|---|---|---|
| `ecr-push` role | push and read one ECR repository | anything else; only `main` can assume it |
| `deploy-staging` role | `SendCommand` with `AWS-RunShellScript` to instances tagged for staging | other documents, other instances, ECR, changing tags; only the `staging` environment can assume it |
| `deploy-production` role | the same for production | only the `production` environment, which needs a reviewer |
| instance role | pull from one repository, write to its own log group, SSM agent | push images, read other logs |

**Network exposure**

| Port | Where | Exposure |
|---|---|---|
| 80 (app) | EC2 | staging: open; production: only `allowed_ingress_cidrs` |
| 22 (SSH) | EC2 | **closed**, no key pair; access through SSM only |
| outbound | EC2 | TCP 443 only |
| 3000 (Grafana), 8080 (app) | local Compose | published on the developer machine; Prometheus, Loki, Alloy and cAdvisor publish no port (section 5) |

**Known risks, accepted and documented**

- **HTTP only.** There is no TLS between users and the instance. Production needs a
  domain and a certificate: an ALB with ACM, or a reverse proxy with Let's Encrypt
  (section 16).
- **Public `/metrics`.** On EC2, `/metrics` is reachable by anyone who can reach port 80.
  It shows request counts and latencies, no personal data. Production would block it at
  the proxy or load balancer, or serve it on a separate port only Prometheus can reach.
- **Fault-injection code is present but inactive.** The local alerting demo can make the
  app return errors. It needs two exact settings (`FAULT_INJECTION_ENABLED=true` and
  `ENVIRONMENT=local`) plus a request header. Terraform, `deploy.sh` and the Kubernetes
  ConfigMap never set the first and always set a different environment, and tests cover
  every combination ([`p1-pytest-coverage.txt`](docs/evidence/p1-pytest-coverage.txt)).
- **SSM runs as root.** Whoever can assume a deploy role can run any command on that
  environment's server; merging to `main` is therefore a production-grade action, which is
  why branch protection applies to admins too (section 14).
- **Account ID in CI logs.** It appears once per CD job inside a role ARN; an account ID is
  an identifier, not a credential (section 14).

## 13. Infrastructure as code (Terraform)

Two stacks, applied in order. Both use the AWS provider `~> 6.0` (locked to 6.75.0 in
`.terraform.lock.hcl`, with hashes for Linux, macOS and Windows) and Terraform 1.10 or newer.

| Stack | Folder | State | Creates |
|---|---|---|---|
| **bootstrap** | [`terraform/bootstrap`](terraform/bootstrap) | local file, backed up outside the repo | S3 state bucket, ECR repository, GitHub OIDC provider, 3 CI roles |
| **infra** | [`terraform/infra`](terraform/infra) | S3, one state file per environment | security group, instance role and profile, CloudWatch log group, EC2 instance |

The bootstrap stack keeps local state because it creates the bucket that would hold it
(chicken and egg). It changes rarely and its outputs go into the GitHub variables
(section 9) and into `terraform/infra/envs/*.backend.hcl`.

### Bootstrap stack

```bash
cd terraform/bootstrap
terraform init
terraform plan -out=bootstrap.tfplan \
  -var state_bucket_name=devops-assessment-mobin-tfstate-apse1 \
  -var github_repository=Mobin24/devops-assessment-Mobin \
  -var github_owner_id=195155084 -var github_repository_id=1488055627
terraform apply bootstrap.tfplan
```

The two IDs are needed because this repository uses GitHub's **immutable OIDC subject**
(`gh api repos/OWNER/REPO/actions/oidc/customization/sub` shows `use_immutable_subject`).
Its tokens say `repo:Mobin24@195155084/devops-assessment-Mobin@1488055627:…` instead of
`repo:Mobin24/devops-assessment-Mobin:…`. A deleted and re-created repository with the same
name gets new IDs and cannot use these roles. Leave both variables out for a repository
without it. (The first CD run failed on exactly this; see
[`p0b-oidc-subject-fix.txt`](docs/evidence/p0b-oidc-subject-fix.txt).)

- **State bucket**: versioned, AES-256 encrypted, all four public-access blocks on, bucket
  policy denies non-TLS requests.
- **ECR**: tags are **immutable** (a tag such as a commit SHA always means the same image),
  scan on push, a lifecycle policy that keeps the last 10 SHA-tagged images.
- **GitHub OIDC**: CI gets short-lived credentials; there are no AWS keys in GitHub.
  Each role trusts exactly one GitHub subject:

| Role | Trusted subject | Can do |
|---|---|---|
| `devops-assessment-ecr-push` | `repo:Mobin24/devops-assessment-Mobin:ref:refs/heads/main` | push and pull this one ECR repository |
| `devops-assessment-deploy-staging` | `…:environment:staging` | `ssm:SendCommand` with `AWS-RunShellScript`, only on instances tagged `Project=devops-assessment` **and** `Environment=staging` |
| `devops-assessment-deploy-production` | `…:environment:production` | the same for `Environment=production` |

The deploy roles have an explicit **Deny** on changing EC2 and SSM tags. Without it, a
role could retag a production instance as staging and then reach it.

Evidence: [`p0b-bootstrap-plan.txt`](docs/evidence/p0b-bootstrap-plan.txt),
[`p0b-bootstrap-apply.txt`](docs/evidence/p0b-bootstrap-apply.txt) and a check of the real
AWS state, not just Terraform's view of it ([`p0b-verify.txt`](docs/evidence/p0b-verify.txt)).

### Infra stack: one code base, two environments

The environment is picked by two files, never by editing code:

```bash
cd terraform/infra
terraform init -reconfigure -backend-config=envs/staging.backend.hcl
terraform plan -var-file=envs/staging.tfvars -out=staging.tfplan
terraform apply staging.tfplan

# production: same commands with envs/production.*
```

| | staging | production |
|---|---|---|
| State key | `infra/staging/terraform.tfstate` | `infra/production/terraform.tfstate` |
| Inbound port 80 from | `0.0.0.0/0` | `203.0.113.0/24` (example range, replace before use) |
| Log retention | 7 days | 30 days |
| Instance | `t3.micro` | `t3.micro` |

**State locking** uses S3 native locking (`use_lockfile = true`, Terraform 1.10+): a
`.tflock` object is written next to the state file with a conditional put, so two applies
cannot run at once. No DynamoDB table is needed.

**What the infra stack builds**

- **Network**: the default VPC (the task allows it; it has public subnets, so no NAT gateway
  is needed). The instance gets an ordinary public IP, no Elastic IP.
- **Security group**: one inbound rule, TCP 80 from `allowed_ingress_cidrs`. **No port
  22**: there is no SSH key at all; shell access and deployments use SSM. Outbound is only
  TCP 443, which covers ECR, SSM, CloudWatch Logs and the package repositories. DNS, the
  metadata service and the time service are link-local and not affected.
- **EC2**: Amazon Linux 2023 (latest AMI from AWS's public SSM parameter), **IMDSv2
  required** with a hop limit of 1 (containers cannot reach the instance's credentials),
  encrypted gp3 root volume, CPU credits set to `standard` so a busy t3 throttles instead of
  billing extra. A newer AMI does not replace the server on the next plan
  (`ignore_changes = [ami]`); that is done on purpose with `-replace`.
- **Instance role** (least privilege):

| Permission | Resource |
|---|---|
| `ecr:GetAuthorizationToken` | `*` (AWS does not allow a narrower resource) |
| `ecr:BatchGetImage`, `GetDownloadUrlForLayer`, `BatchCheckLayerAvailability` (pull only) | this ECR repository |
| `logs:CreateLogStream`, `logs:PutLogEvents` | this environment's log group |
| AWS managed `AmazonSSMManagedInstanceCore` | needed by the SSM agent for Run Command and Session Manager |

  The task's example lists only ECR pull and CloudWatch Logs. SSM is added because
  deployments go through SSM Run Command instead of SSH (section 14).

- **CloudWatch Logs**: log group `/devops-assessment/<environment>` with the retention
  above. Docker's `awslogs` log driver is the default for every container on the instance,
  in `non-blocking` mode so a slow CloudWatch never stalls the app.
- **User data** (first boot): installs Docker and the ECR credential helper (so `docker
  pull` uses the instance role, no `docker login` with a 12-hour token), writes
  `/opt/app/app.env` (container name, ports, registry, read by `scripts/deploy.sh`) and
  creates `/opt/app/state` for the deployed and previous tags. No deploy code is installed
  on the instance: `deploy.sh` is sent with every deployment (section 14). User data starts
  the app only if `initial_image_tag` is set; by default the first CD run deploys it.
  Changing user data replaces the instance, because user data only runs on first boot.

Plans: [`p4-plan-staging.txt`](docs/evidence/p4-plan-staging.txt) and
[`p4-plan-production.txt`](docs/evidence/p4-plan-production.txt), 9 resources each.

### Staging: applied, tested, destroyed

Staging was applied for the Phase 5 tests
([`p5-apply-staging.txt`](docs/evidence/p5-apply-staging.txt): 9 added) and answered on
its public IP ([`p5-first-health.txt`](docs/evidence/p5-first-health.txt)). Production was
**planned but never applied**, to keep cost at zero; its deploy gate stays `false`.

A new `t3.micro` needs **about 5 minutes** before the app answers: user data starts after
about 8 s, `dnf install docker` takes until about 200 s, then the image is pulled and the app
answers at about 275 s. CD can only deploy once the SSM agent is online and Docker is
installed, so wait for that after an apply.

**Destroy** right after the tests, so nothing keeps running and costing money:

```bash
cd terraform/infra
terraform init -reconfigure -backend-config=envs/staging.backend.hcl
terraform destroy -var-file=envs/staging.tfvars
gh variable set STAGING_DEPLOY_ENABLED --body false   # so CD does not look for a missing instance
```

Staging was destroyed this way after the tests (9 destroyed, nothing left, gate back to
`false`): [`p5-destroy-staging.txt`](docs/evidence/p5-destroy-staging.txt).

The bootstrap stack (state bucket, ECR, roles) is removed last. A non-empty ECR repository
or versioned bucket cannot be deleted, so first apply the two force flags, then destroy
(same `-var` values as the bootstrap apply above):

```bash
cd terraform/bootstrap
terraform apply   <vars> -var state_bucket_force_destroy=true -var ecr_force_delete=true
terraform destroy <vars> -var state_bucket_force_destroy=true -var ecr_force_delete=true
gh workflow disable cd-main.yml        # its AWS roles are gone
```

**Current state: everything is removed.** After all tests the bootstrap stack was destroyed
too (15 resources); no instance, repository, bucket, log group, role or OIDC provider of this
project is left, and the CD workflow is disabled
([`p7-destroy.txt`](docs/evidence/p7-destroy.txt)). Running the commands in this section
again rebuilds it all.

## 14. Deployment and rollback strategy

Deployments use **SSM Run Command**, not SSH: there is no port 22 and no SSH key.

1. `scripts/ssm-run.sh <env> deploy sha-…` (in CI) finds the instance by its `Project` and
   `Environment` tags, base64-encodes [`scripts/deploy.sh`](scripts/deploy.sh) into one
   `AWS-RunShellScript` command, sends it and waits for the result. No deploy code is
   installed on the instance; the version in the repository is what runs.
2. [`scripts/deploy.sh`](scripts/deploy.sh) on the instance:
   - checks its input (`sha-` + 40 hex characters; every value read from
     `/opt/app/app.env` is checked against a pattern; no `eval`, no `source`),
   - takes a host lock (`flock`),
   - **pulls the new image first**, so an ECR or tag problem fails while the old version
     is still serving,
   - stops the running container and keeps it (renamed `app-previous`) for a fast way back,
   - starts the new container and **smoke-tests `/health`** for up to 60 s (it gives up at
     once if the container crashes or restarts),
   - on success records `current_tag` and `previous_tag` in `/opt/app/state` and removes
     old images (keeps current and previous),
   - on failure prints the new container's last log lines, **starts the previous container
     again**, checks it, and exits 1, so the pipeline turns red while the old version
     serves.
3. The pipeline then checks the public URL from outside (staging).

**Manual rollback**: *Actions → CD → Run workflow → action `rollback`, environment
`staging`*, or from a laptop with AWS credentials:
`AWS_REGION=ap-southeast-1 scripts/rollback.sh staging`. It sends the same `deploy.sh`
with `rollback`, which starts `previous_tag` with the same checks. Running it again goes
back to where you started.

**Limits, stated honestly**

- **Not zero downtime.** One instance and one port: between stopping the old container and
  the new one answering there are a few seconds without service. Zero downtime needs two
  instances behind a load balancer, or a blue/green port switch behind a local proxy.
- **First deployment.** With no previous tag there is nothing to restore; a failed first
  deploy leaves no app running and the pipeline fails loudly.
- **One previous version.** Automatic and manual rollback go back one step. Older
  versions are still in ECR and can be deployed by tag.

Tested before any AWS deploy with a local copy of the instance layout
([`p5-deploy-script-local-test.txt`](docs/evidence/p5-deploy-script-local-test.txt)):
normal deploy, broken release with automatic rollback, manual rollback and toggle back,
missing tag (nothing changed), bad input, failed first deploy, and two deploys at once
(the second waits for the lock).

### Tested on staging

Every case below ran through the real pipeline against the real staging instance.

| | Scenario | What happened | Evidence |
|---|---|---|---|
| **A** | Normal deploy of 1.0.1 (merge to main) | Image built for amd64 + arm64, pushed, deployed through SSM, smoke tests passed. About **3 s** without service between stopping the old container and the new one answering. | [log](docs/evidence/p5-scenario-A-deploy.txt), [build](docs/evidence/p5-build-push-log.txt), [screenshot](docs/screenshots/p5-deploy-success.png) |
| **B** | Rerun of the same commit | Build **skipped** (both tags already in ECR), deploy answered `unchanged`, nothing restarted. | [log](docs/evidence/p5-scenario-B-rerun.txt), [screenshot](docs/screenshots/p5-scenario-B-rerun.png) |
| **C** | Image change without a `VERSION` bump | Failed **before building**: "version 1.0.1 is already used by another image. Bump VERSION." Nothing pushed. | [log](docs/evidence/p5-scenario-C-no-version-bump.txt) |
| **D** | Broken release (failure drill) | 1.0.2 needed a new required setting, `FEATURE_FLAGS_URL`. It passed CI but crashed on start in staging after 3 s. `deploy.sh` printed the error, **started 1.0.1 again**, checked it and failed the run. Staging kept serving 1.0.1. The drill commit is [#15](https://github.com/Mobin24/devops-assessment-Mobin/pull/15) on purpose; it was reverted and released as 1.0.3 in [#16](https://github.com/Mobin24/devops-assessment-Mobin/pull/16). | [log](docs/evidence/p5-scenario-D-failure-drill.txt), [screenshot](docs/screenshots/p5-scenario-D-rollback.png) |
| **E** | Manual rollback | *Run workflow → rollback → staging*: 1.0.3 → 1.0.1 with the same checks. | [log](docs/evidence/p5-scenario-E-manual-rollback.txt), [screenshot](docs/screenshots/p5-scenario-E-manual-rollback.png) |
| **F** | Two rollbacks started 3 s apart | The second run stayed **pending** until the first finished, then toggled 1.0.1 → 1.0.3. No overlap. | [log](docs/evidence/p5-scenario-F-concurrency.txt) |
| **G** | Logs in CloudWatch | Every container start (first boot, deploys, rollbacks) and the 1.0.2 `ConfigError` are in `/devops-assessment/staging`. | [log](docs/evidence/p5-scenario-G-cloudwatch.txt), [screenshot](docs/screenshots/p5-scenario-G-cloudwatch.png) |

Final state before the destroy: staging served 1.0.3
([screenshot](docs/screenshots/p5-app-browser.png)).

Two rows of the tag table in section 8 were **not produced live**, because each needs a
broken state that a normal run never creates:

- *SHA tag exists, version tag missing* (alias case): happens only if a run stops between
  the two tag pushes. Creating it would mean deleting a tag from ECR by hand. The code adds
  the missing tag to the existing image (`put-image` with the image's own manifest), so no
  rebuild and no second image with the same version.
- *Version tag belongs to another image*: blocked by scenario C before it can happen in the
  normal flow; the same check covers a manually pushed tag.

### Live IAM tests

The three CI roles were tested with real GitHub OIDC tokens from a throw-away branch and
the `staging` environment
([`p5-iam-authz-tests.txt`](docs/evidence/p5-iam-authz-tests.txt), 14 cases, all as
expected):

- a feature branch cannot assume **any** role;
- the `staging` environment can assume only the staging deploy role, not production and
  not ecr-push;
- the staging role cannot send commands to an instance without the staging tags, cannot use
  another SSM document, cannot use ECR and cannot change EC2 or SSM tags.

The IAM policy simulator could not be used (the operator user has no `iam:Simulate*`
permission), so these live tests replace it.

### Security notes on SSM deploys

- **Commands run as root.** `AWS-RunShellScript` runs as root on the instance. Whoever can
  assume a deploy role can run anything on that environment's instance. The roles are
  limited to one document and to instances with the right tags, and only a job in the
  matching GitHub environment can assume them. Environments accept only protected branches
  (`main`), and production also needs a reviewer.
- **Merge to main = code on the server.** `deploy.sh` is sent from the repository on every
  deploy. Branch protection (required checks, PR only, no force push, also for admins) is
  therefore part of the server's security.
- **Command text is stored.** The full command, including the base64 `deploy.sh`, is kept
  in SSM command history and CloudTrail. It contains no secrets, and must never contain any.
- **Size limit.** Run Command limits the size of a command's parameters. `deploy.sh` is
  about 12 KB once base64-encoded; a much bigger script would have to be stored on S3 or
  as an SSM document instead.
- **No SSH fallback.** If the SSM agent stops, there is no other way in except replacing the
  instance. That is accepted: the instance holds no data, and Terraform can rebuild it.
- **Account ID in CI logs.** `mask-aws-account-id` hides the account ID in action output,
  but it still appears once per job, inside the role ARN in the environment echo, because
  the role ARN is a plain repository variable. An account ID is not a secret (AWS says
  so), and the roles can only be assumed with this repository's OIDC tokens.

## 15. Monthly AWS cost estimate

On-demand prices for **Asia Pacific (Singapore)** from the AWS public price list,
publication of **2026-12-07**, for a month of 730 hours. Taxes not included.

**Production as built here** (one environment):

| Item | Assumption | Price | Per month |
|---|---|---|---|
| EC2 `t3.micro`, Linux | 24/7, CPU credits `standard` (no surplus credit charges) | $0.0132 / hour | $9.64 |
| EBS gp3 root volume | 10 GB, baseline IOPS and throughput (included) | $0.096 / GB-month | $0.96 |
| Public IPv4 address | one, in use 24/7 | $0.005 / hour | $3.65 |
| CloudWatch Logs | 1 GB ingested, 30-day retention (about 1 GB stored) | $0.70 / GB in, $0.03 / GB-month | $0.73 |
| ECR storage | about 0.3 GB (lifecycle keeps 10 images, 2 architectures) | $0.10 / GB-month | $0.03 |
| S3 Terraform state | a few KB, versioned | $0.025 / GB-month | < $0.01 |
| Data transfer out | under 100 GB/month, inside the AWS free allowance | $0.12 / GB above it | $0.00 |
| SSM Run Command, OIDC, IAM | | free | $0.00 |
| GitHub Actions | public repository | free | $0.00 |
| **Total** | | | **about $15** |

- **Staging running all the time** adds almost the same again (about $14, with 7-day log
  retention), so about **$29 for both**. Run only during tests, as here, staging costs a few
  cents per day.
- **Savings**: a 1-year Savings Plan or reserved instance lowers the EC2 line by roughly a
  third; an Elastic IP does not save money (it costs the same $0.005 per hour).
- **What a production upgrade would cost**: two instances behind an Application Load
  Balancer (zero-downtime deploys, HTTPS with a free ACM certificate) adds about $18.40 for
  the load balancer ($0.0252 / hour) plus about $5.84 for one capacity unit
  ($0.008 / LCU-hour) plus the second instance (about $14), so roughly **$53 per month**.
  A NAT gateway for private subnets would add about $43 more ($0.059 / hour) plus its data processing charge.

Prices change; check the [AWS pricing calculator](https://calculator.aws/) before relying
on these numbers.

## 16. What I would improve with more time

**Limitations of what is here**

- **Not zero downtime on EC2.** One instance and one port: a deploy has about 3 seconds
  without service (scenario A). Fix: two instances behind an ALB with a rolling or
  blue/green deploy, or ECS, which does this out of the box. (On Kubernetes the update is
  already zero downtime, section 10.)
- **No HTTPS.** Needs a domain; then an ALB with an ACM certificate.
- **Public `/metrics`** on EC2 (section 12).
- **Default VPC with a public instance.** A custom VPC with private subnets for the
  instances and only the load balancer in public subnets would be the production layout.
- **One AWS account** for staging and production, separated by IAM tags and roles. Separate
  accounts (AWS Organizations) give a much harder boundary.
- **HIGH findings in the base image.** Several HIGH CVEs have Debian fixes that the
  `python3-debian12` distroless image does not include yet; moving to the Debian 13 based
  distroless image would clear most of them (section 8, Trivy).
- **IAM policy simulator not used.** The operator user had no `iam:Simulate*`; the roles
  were tested live instead (section 14). A simulator test in CI would catch a policy
  regression before apply.

**Next steps**

- Terraform in CI: `fmt`, `validate`, `tflint` and a plan comment on every PR that touches
  `terraform/`, applied from the pipeline instead of a laptop.
- Image signing and SBOM (cosign, Syft), verified before deploy.
- Alertmanager routing to Slack, and CloudWatch alarms for the EC2 instance (status check,
  CPU credits).
- Monitoring on Kubernetes with kube-prometheus-stack, and the manifests as a Helm chart
  with values per environment (the optional bonus items).
- Ship EC2 logs to the same Loki as local, so one Grafana covers every environment.
- Automatic production promotion after a staging soak time, still behind the reviewer.

## 17. AI usage note

Yes, I used AI tools during this task, mainly an AI coding agent working in my terminal and
editor.

**How I used it**

- **Planning.** I broke the task into phases with approval gates (nothing touches AWS
  without my explicit go-ahead) and worked through them in order, one pull request per
  step.
- **Writing.** The agent wrote most of the first drafts of the application code, tests,
  Dockerfile, Compose and monitoring config, shell scripts, workflows, Terraform,
  Kubernetes manifests and this README, following that plan. I asked questions about
  alternatives along the way (for example ECR or Docker Hub, one CI/CD workflow or two)
  and made the decisions recorded in section 11.
- **Running.** The agent ran the commands that produced the evidence in `docs/evidence/`.
  I approved every step with real-world effect myself: each `terraform apply` and
  `destroy`, opening the deploy gates, and the AWS account setup. I took and checked the
  screenshots.

**How the work was checked**

- Nothing is claimed without output: every statement in this README links to a command
  result or screenshot from a real run.
- The CI gates check every change, including changes written by the agent.
- Failure paths were run on purpose rather than assumed: a broken release (automatic
  rollback), a missing version bump, concurrent rollbacks, IAM roles used outside their
  scope, alert firing with injected faults.
- Mistakes found this way were fixed in the open, in the commit history: for example the
  OIDC trust policy that did not match GitHub's immutable subject (#12) and the account ID
  showing in CD logs (#14).

I can explain every part of this repository, including the trade-offs I accepted.

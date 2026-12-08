# DevOps Assessment: Build, Ship, Deploy and Monitor a Web Service

A small FastAPI service taken from source code to a production-ready, secure and observable state:
Docker, GitHub Actions (OIDC to AWS), Terraform on AWS EC2, Kubernetes on kind, and a full
Prometheus / Grafana / Loki / Alloy / Node Exporter / cAdvisor stack.

<!-- TODO(Phase 7): remove this status table before submission. -->
## Implementation status (temporary)

| Phase | Scope | Status |
|---|---|---|
| 0A | Repository foundation | In progress |
| 1 | Application, tests, Docker, Compose | Not started |
| 0B | Terraform bootstrap (state, ECR, OIDC, IAM) | Not started |
| 2 | Observability and monitoring | Not started |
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

<!-- TODO(Phase 1): tool versions, copy .env, docker compose up, curl endpoints, final image size. -->

## 5. Observability stack

<!-- TODO(Phase 2): start the stack, Grafana URL and login, retention, label/cardinality choices,
     alert reasoning, mounts and privileges, dashboard screenshots, error-spike walkthrough. -->

## 6. Running the tests

<!-- TODO(Phase 1): ruff, pytest with coverage, fault-injection matrix. -->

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

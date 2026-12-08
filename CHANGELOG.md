# Changelog

All notable changes to the service image. The version lives in [`VERSION`](VERSION) and
must go up whenever the image changes (checked on every pull request). Format based on
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), versions follow
[Semantic Versioning](https://semver.org/).

## [1.0.3] - 2026-12-08

### Removed

- The `FEATURE_FLAGS_URL` requirement added in 1.0.2 (revert, #16). Behaviour is the same
  as 1.0.1.

## [1.0.2] - 2026-12-08 - not deployed

Failure drill on purpose (#15): the release passed CI but crashed on start in staging.
`deploy.sh` rolled staging back to 1.0.1 automatically and the pipeline failed
(README section 14, scenario D).

### Added

- `FEATURE_FLAGS_URL` became a required setting in staging and production.

## [1.0.1] - 2026-12-08

### Changed

- No code change. First release through the CD pipeline: built for amd64 and arm64, pushed
  to ECR and deployed to staging (#13).

## [1.0.0] - 2026-12-08

### Added

- FastAPI service with `GET /`, `GET /health` and Prometheus `GET /metrics`.
- JSON logs, configuration checked at start, graceful shutdown on SIGTERM.
- Fault injection for the local alerting demo, active only with `ENVIRONMENT=local`.
- Distroless, non-root container image with a shell-free health check.

[1.0.3]: https://github.com/Mobin24/devops-assessment-Mobin/pull/16
[1.0.2]: https://github.com/Mobin24/devops-assessment-Mobin/pull/15
[1.0.1]: https://github.com/Mobin24/devops-assessment-Mobin/pull/13
